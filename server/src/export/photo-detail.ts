import { readFile, rm } from "node:fs/promises";
import { basename, dirname } from "node:path";
import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { beforeWrite } from "../develop/develop-write.js";
import { pixelBox, readJpegHeader, type NormalizedRegion, type PixelBox } from "./rendered-image.js";
import { decodedSize, encodedCrops } from "../catalog/image-codec.js";
import { fittedJpeg, MAX_IMAGE_BYTES } from "./preview-sizes.js";
import { reasonOf } from "../tools/input-batch.js";
import { withWarnings, type OnePhoto, type PluginReply } from "../tools/tool-result.js";

export interface DetailArgs {
  photo_ids: OnePhoto;
  regions: NormalizedRegion[];
  max_edge?: number;
  fit?: "clamp";
}

export interface RenderSource {
  file_name?: string;
  photo_id: string | number;
  path: string;
  route: "export" | "temporary_copy";
  left_on_photo: string[];
}

export const DEFAULT_DETAIL_EDGE = 1024;
export const MAX_DETAIL_EDGE = 2048;
export const MAX_DETAIL_REGIONS = 4;
export const DETAIL_RENDER_FOLDER = "lightroom-agent-detail";
export const DETAIL_RENDER = { jpeg_quality: 100, color_space: "sRGB", output_sharpening: "off" } as const;

const floor4 = (value: number) => Math.floor(value * 10_000) / 10_000;

function overLimit(regions: NormalizedRegion[], width: number, height: number, limit: number): string | undefined {
  const boxes = regions.map((region) => pixelBox(region, width, height));
  const over = boxes.findIndex((box) => Math.max(box.width, box.height) > limit);
  if (over < 0) return undefined;
  return (
    `region ${over + 1} is ${boxes[over].width}x${boxes[over].height} px, over max_edge ${limit}; ` +
    `this photo allows regions up to width ${floor4((limit - 1) / width)} and height ${floor4((limit - 1) / height)}`
  );
}

function clamped(region: NormalizedRegion, width: number, height: number, limit: number): NormalizedRegion {
  const box = pixelBox(region, width, height);
  const fitWidth = box.width > limit ? (limit - 1) / width : region.width;
  const fitHeight = box.height > limit ? (limit - 1) / height : region.height;
  if (fitWidth === region.width && fitHeight === region.height) return region;
  return {
    x: region.x + (region.width - fitWidth) / 2,
    y: region.y + (region.height - fitHeight) / 2,
    width: fitWidth,
    height: fitHeight,
  };
}

async function regionJpegs(file: Buffer, boxes: PixelBox[]): Promise<{ quality: number; jpeg: Buffer }[]> {
  const { crops } = await encodedCrops(file, { crops: boxes, maxBytes: MAX_IMAGE_BYTES });
  return crops.map((crop, index) => ({ quality: crop.quality, jpeg: fittedJpeg(crop, `Region ${index + 1}`) }));
}

export async function getPhotoDetail(
  args: DetailArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const limit = args.max_edge ?? DEFAULT_DETAIL_EDGE;
  const crop = await beforeWrite(dispatcher.call("get_crop", { photo_ids: args.photo_ids }, budgetMs, options));
  const frame = (crop.result?.data as { size?: { width: number; height: number } } | undefined)?.size;
  if (crop.error !== undefined || !frame) return crop;
  const fitted = (width: number, height: number) =>
    args.fit === "clamp" ? args.regions.map((region) => clamped(region, width, height, limit)) : args.regions;
  const predicted = overLimit(fitted(frame.width, frame.height), frame.width, frame.height, limit);
  if (predicted) {
    return {
      error: `${predicted} (cropped frame ${frame.width}x${frame.height}); nothing was rendered`,
      effect: "none",
    };
  }
  const reply = await dispatcher.call(
    "render_source",
    { photo_id: args.photo_ids[0], tool: "get_photo_detail" },
    deadline - performance.now(),
    options,
  );
  return withRenderedFile(reply, async (file, source) => {
    const { width, height } = readJpegHeader(file).frame ?? (await decodedSize(file));
    const cut = fitted(width, height);
    const rendered = overLimit(cut, width, height, limit);
    if (rendered) throw new Error(`${rendered} (render ${width}x${height})`);
    const boxes = cut.map((region) => pixelBox(region, width, height));
    const jpegs = await regionJpegs(file, boxes);
    const regions = boxes.map((box, index) => ({
      box,
      ...(cut[index] === args.regions[index] ? {} : { clamped_region: cut[index] }),
      jpeg_quality: jpegs[index].quality,
      image: { mime_type: "image/jpeg", data: jpegs[index].jpeg.toString("base64") },
    }));
    return {
      photo_id: String(source.photo_id),
      render: {
        width,
        height,
        ...DETAIL_RENDER,
        source: source.route,
        left_on_photo: source.left_on_photo,
      },
      regions,
    };
  });
}

export async function withRenderedFile(
  reply: PluginReply,
  use: (file: Buffer, source: RenderSource) => unknown,
): Promise<PluginReply> {
  const source = reply.result?.data as RenderSource | undefined;
  if (reply.error !== undefined || !source?.path) return reply;
  const { warnings: reported, ...parts } = reply.result ?? {};
  const warnings = [...(reported ?? [])];
  let used: PluginReply;
  try {
    used = { result: { ...parts, data: await use(await readFile(source.path), source) } };
  } catch (error) {
    if (source.route === "temporary_copy") {
      const key = parts.unknown?.length ? "unknown" : "failed";
      const cleanup = parts[key]?.[0];
      const reason = reasonOf(error);
      const issue = cleanup
        ? { ...cleanup, reason: `${cleanup.reason}; render failed: ${reason}` }
        : { photo_id: String(source.photo_id), reason };
      used = {
        result: {
          ...parts,
          data: parts.failed?.length
            ? { photo_id: source.photo_id, route: source.route, left_on_photo: source.left_on_photo }
            : undefined,
          [key]: [issue],
        },
      };
    } else used = { error: `${reasonOf(error)}; the render left ${source.left_on_photo.join(" and ")} on the photo` };
  }
  const folder = dirname(source.path);
  if (basename(dirname(folder)) === DETAIL_RENDER_FOLDER) {
    try {
      await rm(folder, { recursive: true, force: true });
    } catch (error) {
      warnings.push(`Could not remove the render folder ${folder}: ${reasonOf(error)}`);
    }
  }
  return used.error !== undefined ? { error: [used.error, ...warnings].join("; ") } : withWarnings(used, warnings);
}
