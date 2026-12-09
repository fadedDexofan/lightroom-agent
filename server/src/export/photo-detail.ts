import { readFile, rm } from "node:fs/promises";
import { basename, dirname } from "node:path";
import jpeg from "jpeg-js";
import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { beforeWrite } from "../develop/develop-write.js";
import { cutPixels, decodeJpeg, pixelBox, type NormalizedRegion } from "./rendered-image.js";
import { reasonOf } from "../tools/input-batch.js";
import { withWarnings, type OnePhoto, type PluginReply } from "../tools/tool-result.js";

export interface DetailArgs {
  photo_ids: OnePhoto;
  regions: NormalizedRegion[];
  max_edge?: number;
  fit?: "clamp";
}

interface RenderSource {
  photo_id: string | number;
  path: string;
  source: string;
  left_on_photo: string[];
}

export const DEFAULT_DETAIL_EDGE = 1024;
export const MAX_DETAIL_EDGE = 2048;
const CROP_JPEG_QUALITY = 95;
export const DETAIL_RENDER_FOLDER = "lightroom-agent-detail";
const RENDER = { jpeg_quality: 100, color_space: "sRGB", output_sharpening: "off" } as const;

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
  return withRenderedFile(reply, (file, source) => {
    const image = decodeJpeg(file);
    const cut = fitted(image.width, image.height);
    const rendered = overLimit(cut, image.width, image.height, limit);
    if (rendered) throw new Error(`${rendered} (render ${image.width}x${image.height})`);
    const boxes = cut.map((region) => pixelBox(region, image.width, image.height));
    const regions = boxes.map((box, index) => ({
      box,
      ...(cut[index] === args.regions[index] ? {} : { clamped_region: cut[index] }),
      image: {
        mime_type: "image/jpeg",
        data: jpeg
          .encode({ width: box.width, height: box.height, data: cutPixels(image, box) }, CROP_JPEG_QUALITY)
          .data.toString("base64"),
      },
    }));
    return {
      photo_id: String(source.photo_id),
      render: {
        width: image.width,
        height: image.height,
        ...RENDER,
        source: source.source,
        left_on_photo: source.left_on_photo,
      },
      crop_jpeg_quality: CROP_JPEG_QUALITY,
      regions,
    };
  });
}

export async function withRenderedFile(
  reply: PluginReply,
  use: (file: Buffer, source: RenderSource) => unknown,
): Promise<PluginReply> {
  const source = reply.result?.data as RenderSource | undefined;
  if (reply.error !== undefined || !source) return reply;
  const warnings = [...(reply.result?.warnings ?? [])];
  let used: PluginReply;
  try {
    used = { result: { data: use(await readFile(source.path), source) } };
  } catch (error) {
    used = { error: `${reasonOf(error)}; the render left ${source.left_on_photo.join(" and ")} on the photo` };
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
