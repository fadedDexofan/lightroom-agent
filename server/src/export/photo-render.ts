import { PluginNotSentError, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { jpegOf, type RenderedPreview } from "./preview-item.js";
import { withRenderedFile, type RenderSource } from "./photo-detail.js";
import {
  fittedJpeg,
  IMAGE_LIMIT,
  MAX_IMAGE_BYTES,
  PREVIEW_SIZES,
  previewEdge,
  type PreviewSize,
} from "./preview-sizes.js";
import { readJpegHeader, type RgbaImage } from "./rendered-image.js";
import { composeSheet, decodedGrid, decodedSize } from "../catalog/image-codec.js";
import {
  finishReply,
  inputFailure,
  inputIdentity,
  withWarnings,
  type Input,
  type OnePhoto,
  type PluginReply,
  type ReplyParts,
} from "../tools/tool-result.js";
import { reasonOf } from "../tools/input-batch.js";
import { fitsNextRender, renderDiagnostic } from "../tools/reply-limit.js";
import { profileCandidates, type ProfileSelector, type ProfileCandidates } from "../profiles/profile-tools.js";
import { roundToPrecision, rulesBrokenBy, ruleOnPhotoText } from "../develop/develop-keys.js";
import { roundingNote, unreadKeys } from "../develop/develop-write.js";

type Settings = Record<string, unknown>;

interface Development {
  profile?: string | ProfileSelector;
  preset?: Record<string, string>;
  settings?: Settings;
  auto_tone?: true;
}

export type RenderPhotoArgs = { size?: PreviewSize; sheet?: boolean } & (
  | { photo_ids: readonly Input[]; develop?: Development; variants?: never }
  | {
      photo_ids: OnePhoto;
      variants: (Development & { label: string })[];
      develop?: never;
    }
);

interface Selection {
  profile?: ProfileCandidates;
  preset?: Development["preset"];
  keys?: string[];
}

interface PreparedDevelopment {
  base?: Settings;
  companions?: { key: string; value?: unknown }[];
  copy?: true;
}

type Prepared =
  | ({ photo_id: string } & PreparedDevelopment)
  | { photo_id: string; failed: string }
  | { not_found: true };

interface RenderUnit {
  photo_id: Input;
  label?: string;
  develop?: PreparedDevelopment & { settings?: Settings; auto_tone?: true };
}

interface PlannedRender {
  request: RenderUnit;
  selection: Selection;
  warnings: string[];
  held?: PluginReply;
}

function renderUnits(args: RenderPhotoArgs): { units: PlannedRender[]; developments: Selection[] } | PluginReply {
  const inputs: (Development & { label?: string })[] = args.variants ?? [args.develop ?? {}];
  const units: PlannedRender[] = [];
  const developments: Selection[] = [];
  for (const { label, profile, preset, settings, auto_tone } of inputs) {
    const selection: Selection = {};
    if (profile !== undefined) {
      const choice = profileCandidates(typeof profile === "string" ? { profile } : profile);
      if (!("candidates" in choice)) return choice;
      selection.profile = choice;
    }
    if (preset) selection.preset = preset;
    const rounded = roundToPrecision(settings ?? {});
    const keys = unreadKeys(rounded.settings);
    const broken = rulesBrokenBy(rounded.settings).filter((rule) => rule.reads.every((key) => key in rounded.settings));
    if (broken.length) return { error: broken.map(ruleOnPhotoText).join("; "), effect: "none" };
    if (keys.length) selection.keys = keys;
    developments.push(selection);
    const develop = {
      ...(settings && { settings: rounded.settings }),
      ...(auto_tone && { auto_tone }),
    };
    for (const photo_id of args.photo_ids) {
      const request: RenderUnit = { photo_id };
      if (label !== undefined) request.label = label;
      if (settings || auto_tone || preset || profile) request.develop = develop;
      units.push({
        request,
        selection,
        warnings: roundingNote(rounded.rounded),
      });
    }
  }
  return { units, developments };
}

const failedUnit = (photo_id: string, reason: string): PluginReply => ({
  result: { failed: [{ photo_id, reason }] },
});

async function prepare(
  args: RenderPhotoArgs,
  units: PlannedRender[],
  developments: Selection[],
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply | undefined> {
  if (!developments.some((selection) => Object.keys(selection).length)) return;
  const reply = await dispatcher.call(
    "prepare_renders",
    { photo_ids: args.photo_ids, developments },
    budgetMs,
    options,
  );
  if (reply.error !== undefined) return { ...reply, effect: "none" };
  const { rows } = (reply.result as { data: { rows: Prepared[] } }).data;
  for (const [index, unit] of units.entries()) {
    const row = rows[index];
    if ("not_found" in row) {
      unit.held = { result: { not_found: [unit.request.photo_id] } };
      continue;
    }
    if ("failed" in row) {
      unit.held = failedUnit(row.photo_id, row.failed);
      continue;
    }
    const request = unit.request;
    const { photo_id, ...prepared } = row;
    request.photo_id = photo_id;
    if (!request.develop) continue;
    const companions = Object.fromEntries((prepared.companions ?? []).map(({ key, value }) => [key, value]));
    const broken = rulesBrokenBy(request.develop.settings ?? {}, companions);
    if (broken.length) {
      unit.held = failedUnit(photo_id, broken.map(ruleOnPhotoText).join("; "));
      continue;
    }
    request.develop = { ...request.develop, ...prepared };
  }
}

export const DEFAULT_FILL_WARNING = "Lightroom may fill in default settings on this photo shortly after the call.";
export const EXPORT_PHOTO_RESERVE_SECONDS = 60;
export const RENDITION_JPEG_QUALITY = 80;
export const INTERNAL_RENDITION_EDGE = PREVIEW_SIZES.cull;
const DEFAULT_SIZE = PREVIEW_SIZES.review;

interface PrivateRender extends RenderedPreview {
  route: "private";
  file_name?: string;
  width: number;
  height: number;
  left_on_photo: [];
}

async function rendition(file: Buffer, source: PrivateRender | RenderSource, sheetSide?: number) {
  const provenance = {
    photo_id: String(source.photo_id),
    route: source.route,
    left_on_photo: source.left_on_photo,
  };
  if (sheetSide) {
    const { width, height, grid } = await decodedGrid(file, {
      edge: sheetSide,
    });
    return {
      width,
      height,
      data: { grid, cell: { ...provenance, file_name: source.file_name } },
    };
  }
  const header = source.route !== "private" ? readJpegHeader(file) : undefined;
  const { width, height } = header?.whole && header.frame ? header.frame : await decodedSize(file);
  return {
    width,
    height,
    data: {
      ...provenance,
      ...jpegFields(file, width, height, RENDITION_JPEG_QUALITY),
    },
  };
}

function jpegFields(file: Buffer, width: number, height: number, jpeg_quality: number) {
  return {
    width,
    height,
    bytes: file.length,
    jpeg_quality,
    image: { mime_type: "image/jpeg", data: file.toString("base64") },
  };
}

async function checkedPrivateRender(data: PrivateRender, sheetSide?: number) {
  try {
    const file = jpegOf(data);
    if (file.length > MAX_IMAGE_BYTES || !readJpegHeader(file).whole) return;
    const checked = await rendition(file, data, sheetSide);
    if (checked.width !== data.width || checked.height !== data.height) return;
    return checked.data;
  } catch {
    return;
  }
}

async function renderUnit(
  { request: unit, selection }: PlannedRender,
  edge: number,
  sheetSide: number | undefined,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const request = {
    ...unit,
    long_edge: edge,
    ...(sheetSide && { sheet: true }),
    tool: "render_photo",
  };
  const readRender = withRenderedFile(async (file, source) => {
    if (file.length > MAX_IMAGE_BYTES) {
      throw new Error(
        `Lightroom's rendition is ${file.length} bytes, over the ${IMAGE_LIMIT} image limit; ask for a smaller size`,
      );
    }
    return (await rendition(file, source, sheetSide)).data;
  });
  const resolved = (reply: PluginReply) => {
    const source = reply.result?.data as { photo_id: Input } | undefined;
    if (source) unit.photo_id = source.photo_id;
  };
  const savedOptions: CallOptions = {
    ...options,
    consume: async (reply) => {
      resolved(reply);
      return { answer: reply };
    },
  };
  const copyOptions: CallOptions = {
    ...options,
    consume: (reply) => {
      resolved(reply);
      return readRender(reply);
    },
  };
  const copy = () =>
    dispatcher.call(
      "render_copy",
      {
        ...request,
        photo_id: unit.photo_id,
        develop: {
          profile: selection.profile,
          preset: selection.preset,
          settings: unit.develop?.settings,
          companions: unit.develop?.companions,
          auto_tone: unit.develop?.auto_tone,
        },
      },
      deadline - performance.now(),
      copyOptions,
    );
  let reply: PluginReply;
  let earlier: string[] = [];
  if (unit.develop?.auto_tone || unit.develop?.copy) {
    reply = await copy();
  } else {
    reply = await dispatcher.call("render_saved", request, budgetMs, savedOptions);
    const data = reply.result?.data as
      | PrivateRender
      | { route?: undefined; photo_id: string; needs_copy: true }
      | undefined;
    if (data?.route === "private") {
      const checked = await checkedPrivateRender(data, sheetSide);
      if (checked) return { result: { ...reply.result, data: checked } };
    }
    if (data) {
      earlier = [...(reply.result?.warnings ?? [])];
      if (data.route === "private") earlier.push(DEFAULT_FILL_WARNING);
      try {
        reply = await copy();
      } catch (error) {
        reply =
          error instanceof PluginNotSentError
            ? {
                result: {
                  failed: [{ photo_id: data.photo_id, reason: reasonOf(error) }],
                },
              }
            : { error: reasonOf(error), effect: "unknown" };
      }
    }
  }
  if (!earlier.length) return reply;
  const warnings = [...new Set([...earlier, ...(reply.result?.warnings ?? [])])];
  return { ...reply, result: { ...reply.result, warnings } };
}

export async function renderPhoto(
  args: RenderPhotoArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const plan = renderUnits(args);
  if (!("units" in plan)) return plan;
  const { units, developments } = plan;
  const edge = previewEdge(args.size ?? DEFAULT_SIZE);
  const columns = Math.ceil(Math.sqrt(units.length));
  const sheetSide = args.sheet ? Math.floor((edge + 1) / columns) - 1 : undefined;
  const grids: (RgbaImage | null)[] = [];
  const results: unknown[] = [];
  const parts: ReplyParts = {};
  const remaining = units.map(({ request }) => request.label ?? request.photo_id);
  try {
    const refusal = await prepare(args, units, developments, dispatcher, deadline - performance.now(), options);
    if (refusal) return refusal;
  } catch (error) {
    return {
      result: { remaining, problem: renderDiagnostic(reasonOf(error)) },
    };
  }
  for (const planned of units) {
    const { request: unit, warnings, held } = planned;
    if (options?.signal?.aborted || !fitsNextRender({ ...parts, remaining })) break;
    const left = deadline - performance.now();
    if (left < EXPORT_PHOTO_RESERVE_SECONDS * 1000) break;
    let reply: PluginReply;
    try {
      reply = held ?? withWarnings(await renderUnit(planned, edge, sheetSide, dispatcher, left, options), warnings);
    } catch (error) {
      if (error instanceof PluginNotSentError) {
        parts.problem = renderDiagnostic(reasonOf(error));
        break;
      }
      if (units.length === 1) throw error;
      reply = { error: reasonOf(error), effect: "unknown" };
    }
    const pending = reply.result?.remaining?.length;
    if (units.length === 1 && !sheetSide && !pending) return reply;
    const result = finishReply(false, reply);
    if (result.warnings?.length)
      (parts.warnings ??= []).push(
        ...result.warnings.map((message) =>
          units.length === 1 ? message : renderDiagnostic(`${unit.label ?? unit.photo_id}: ${message}`),
        ),
      );
    if (pending) break;
    remaining.shift();
    const label = unit.label === undefined ? {} : { label: unit.label };
    const data = "data" in result ? result.data : undefined;
    if (sheetSide) {
      const index = grids.length + 1;
      if (data && typeof data === "object" && "grid" in data) {
        const { grid, cell } = data as { grid: RgbaImage; cell: object };
        grids.push(grid);
        results.push({ index, ...cell, ...label });
      } else {
        const failure = reply.result?.failed?.[0] ?? reply.result?.unknown?.[0];
        const identity =
          failure && "photo_id" in failure ? { photo_id: failure.photo_id } : inputIdentity(unit.photo_id);
        grids.push(null);
        results.push({ index, ...identity, ...label });
      }
      if (data !== undefined) parts.data = { cells: results };
    } else if (data !== undefined) {
      results.push({ ...(data as object), ...label });
      parts.data = { results };
    }
    if (result.outcome === "done") continue;
    if (result.not_found?.length) {
      (parts.not_found ??= []).push(...result.not_found);
      if (unit.label !== undefined) {
        remaining.length = 0;
        break;
      }
    }
    for (const key of ["failed", "unknown"] as const) {
      for (const row of result[key] ?? [])
        (parts[key] ??= []).push({
          ...row,
          ...label,
          reason: renderDiagnostic(row.reason),
        });
    }
    if (!result.not_found?.length && !result.failed?.length && !result.unknown?.length) {
      const key = result.outcome === "unknown" ? "unknown" : "failed";
      (parts[key] ??= []).push({
        ...inputFailure(unit.photo_id, renderDiagnostic(result.error)),
        ...label,
      });
    } else if (reply.result?.written?.length) {
      (parts.written ??= []).push(...reply.result.written);
    }
    if (result.outcome === "unknown") break;
  }
  if (sheetSide && grids.some(Boolean)) {
    try {
      const sheet = await composeSheet(columns, sheetSide, grids, MAX_IMAGE_BYTES);
      parts.data = {
        cells: results,
        ...jpegFields(fittedJpeg(sheet, "Sheet"), sheet.width, sheet.height, sheet.quality),
      };
    } catch (error) {
      parts.problem = [parts.problem, `Could not compose the sheet: ${renderDiagnostic(reasonOf(error))}`]
        .filter(Boolean)
        .join("; ");
    }
  }
  return { result: { ...parts, remaining } };
}
