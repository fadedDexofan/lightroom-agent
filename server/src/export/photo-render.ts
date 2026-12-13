import { PluginNotSentError, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { jpegOf, type RenderedPreview } from "./preview-item.js";
import { withRenderedFile } from "./photo-detail.js";
import { IMAGE_LIMIT, MAX_IMAGE_BYTES, PREVIEW_SIZES, previewEdge, type PreviewSize } from "./preview-sizes.js";
import { readJpegHeader } from "./rendered-image.js";
import { decodedSize } from "../catalog/image-codec.js";
import {
  finishReply,
  inputFailure,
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

export type RenderPhotoArgs = { size?: PreviewSize } & (
  | { photo_ids: readonly Input[]; develop?: Development; variants?: never }
  | { photo_ids: OnePhoto; variants: (Development & { label: string })[]; develop?: never }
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

type Prepared = ({ photo_id: string } & PreparedDevelopment) | { not_found: true };

interface RenderUnit {
  photo_id: Input;
  label?: string;
  develop?: PreparedDevelopment & { settings?: Settings; auto_tone?: true };
}

interface PlannedRender {
  request: RenderUnit;
  warnings: string[];
  missing?: true;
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
    const develop = { ...(settings && { settings: rounded.settings }), ...(auto_tone && { auto_tone }) };
    for (const photo_id of args.photo_ids) {
      const request: RenderUnit = { photo_id };
      if (label !== undefined) request.label = label;
      if (settings || auto_tone || preset || profile) request.develop = develop;
      units.push({ request, warnings: roundingNote(rounded.rounded) });
    }
  }
  return { units, developments };
}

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
      unit.missing = true;
      continue;
    }
    const request = unit.request;
    const { photo_id, ...prepared } = row;
    request.photo_id = photo_id;
    if (!request.develop) continue;
    const companions = Object.fromEntries((prepared.companions ?? []).map(({ key, value }) => [key, value]));
    const broken = rulesBrokenBy(request.develop.settings ?? {}, companions);
    if (broken.length)
      return { error: `${request.label ?? photo_id}: ${broken.map(ruleOnPhotoText).join("; ")}`, effect: "none" };
    request.develop = { ...request.develop, ...prepared };
  }
}

export const EXPORT_PHOTO_RESERVE_SECONDS = 60;
export const RENDITION_JPEG_QUALITY = 80;
export const INTERNAL_RENDITION_EDGE = PREVIEW_SIZES.cull;
const DEFAULT_SIZE = PREVIEW_SIZES.review;

interface PrivateRender extends RenderedPreview {
  route: "private";
  width: number;
  height: number;
  left_on_photo: [];
}

async function checkedPrivateRender(data: PrivateRender) {
  try {
    const file = jpegOf(data);
    if (file.length > MAX_IMAGE_BYTES || !readJpegHeader(file).whole) return;
    const { width, height } = await decodedSize(file);
    if (width !== data.width || height !== data.height) return;
    return {
      photo_id: data.photo_id,
      width,
      height,
      route: data.route,
      left_on_photo: data.left_on_photo,
      image: { mime_type: "image/jpeg", data: file.toString("base64") },
      bytes: file.length,
      jpeg_quality: RENDITION_JPEG_QUALITY,
    };
  } catch {
    return;
  }
}

async function renderUnit(
  unit: RenderUnit,
  edge: number,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const request = {
    ...unit,
    long_edge: edge,
    tool: "render_photo",
  };
  let reply = await dispatcher.call("render_saved", request, budgetMs, options);
  const data = reply.result?.data as PrivateRender | { route: "export"; photo_id: string } | undefined;
  if (data) unit.photo_id = data.photo_id;
  if (data?.route === "private") {
    const checked = await checkedPrivateRender(data);
    if (checked) return { result: { ...reply.result, data: checked } };
    if (unit.develop)
      return {
        result: {
          failed: [
            {
              photo_id: data.photo_id,
              reason:
                "The private JPEG failed validation. This development requires the temporary copy route, which is unavailable.",
            },
          ],
        },
      };
    try {
      reply = await dispatcher.call(
        "render_source",
        { ...request, photo_id: data.photo_id },
        deadline - performance.now(),
        options,
      );
    } catch (error) {
      if (!(error instanceof PluginNotSentError)) throw error;
      return { result: { failed: [{ photo_id: data.photo_id, reason: reasonOf(error) }] } };
    }
  }
  return withRenderedFile(reply, async (file, source) => {
    if (file.length > MAX_IMAGE_BYTES) {
      throw new Error(
        `Lightroom's rendition is ${file.length} bytes, over the ${IMAGE_LIMIT} image limit; ask for a smaller size`,
      );
    }
    const header = readJpegHeader(file);
    const { width, height } = header.whole && header.frame ? header.frame : await decodedSize(file);
    return {
      photo_id: String(source.photo_id),
      width,
      height,
      bytes: file.length,
      jpeg_quality: RENDITION_JPEG_QUALITY,
      route: source.route,
      left_on_photo: source.left_on_photo,
      image: { mime_type: "image/jpeg", data: file.toString("base64") },
    };
  });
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
  const results: unknown[] = [];
  const parts: ReplyParts = {};
  const remaining = units.map(({ request }) => request.label ?? request.photo_id);
  try {
    const refusal = await prepare(args, units, developments, dispatcher, deadline - performance.now(), options);
    if (refusal) return refusal;
  } catch (error) {
    return { result: { remaining, problem: renderDiagnostic(reasonOf(error)) } };
  }
  for (const { request: unit, warnings, missing } of units) {
    if (options?.signal?.aborted || !fitsNextRender({ ...parts, remaining })) break;
    const left = deadline - performance.now();
    if (left < EXPORT_PHOTO_RESERVE_SECONDS * 1000) break;
    let reply: PluginReply;
    try {
      reply = missing
        ? { result: { not_found: [unit.photo_id] } }
        : withWarnings(await renderUnit(unit, edge, dispatcher, left, options), warnings);
    } catch (error) {
      if (error instanceof PluginNotSentError) {
        parts.problem = renderDiagnostic(reasonOf(error));
        break;
      }
      if (units.length === 1) throw error;
      reply = { error: reasonOf(error), effect: "unknown" };
    }
    if (reply.result?.remaining?.length) break;
    if (units.length === 1) return reply;
    const result = finishReply(false, reply);
    remaining.shift();
    const label = unit.label === undefined ? {} : { label: unit.label };
    if ("data" in result && result.data !== undefined) {
      results.push({ ...(result.data as object), ...label });
      parts.data = { results };
    }
    if (result.warnings?.length)
      (parts.warnings ??= []).push(
        ...result.warnings.map((message) => renderDiagnostic(`${unit.label ?? unit.photo_id}: ${message}`)),
      );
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
        (parts[key] ??= []).push({ ...row, ...label, reason: renderDiagnostic(row.reason) });
    }
    if (!result.not_found?.length && !result.failed?.length && !result.unknown?.length) {
      const key = result.outcome === "unknown" ? "unknown" : "failed";
      (parts[key] ??= []).push({ ...inputFailure(unit.photo_id, renderDiagnostic(result.error)), ...label });
    }
    if (result.outcome === "unknown") break;
  }
  return { result: { ...parts, remaining } };
}
