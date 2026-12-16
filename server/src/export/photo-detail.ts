import { readFile } from "node:fs/promises";
import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { beforeWrite } from "../develop/develop-write.js";
import { cropFrame, pixelBox, readJpegHeader, type NormalizedRegion, type PixelBox } from "./rendered-image.js";
import { encodedCrops } from "../catalog/image-codec.js";
import { fittedJpeg, MAX_IMAGE_BYTES } from "./preview-sizes.js";
import { RENDER_COLOR_SPACE } from "./export-settings.js";
import { reasonOf } from "../tools/input-batch.js";
import type { Input, OnePhoto, PluginReply } from "../tools/tool-result.js";
import { renderUnmarked, type RenderSource } from "./unmarked-render.js";

export interface DetailArgs {
  photo_ids: OnePhoto;
  regions: NormalizedRegion[];
  max_edge?: number;
  fit?: "clamp";
}

export const DEFAULT_DETAIL_EDGE = 1024;
export const MAX_DETAIL_EDGE = 2048;
export const MAX_DETAIL_REGIONS = 4;
export const DETAIL_RENDER = { jpeg_quality: 100, color_space: RENDER_COLOR_SPACE, output_sharpening: "off" } as const;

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

function framed(file: Buffer, width: number, height: number): boolean {
  try {
    const header = readJpegHeader(file);
    return header.whole && header.frame?.width === width && header.frame.height === height;
  } catch {
    return false;
  }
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
  const read = await beforeWrite(
    dispatcher.call("read_render_frame", { photo_id: args.photo_ids[0] }, budgetMs, options),
  );
  const frame = read.result?.data as { width: number; height: number } | undefined;
  if (read.error !== undefined || !frame) return read;
  const fitted = (width: number, height: number) =>
    args.fit === "clamp" ? args.regions.map((region) => clamped(region, width, height, limit)) : args.regions;
  const predicted = overLimit(fitted(frame.width, frame.height), frame.width, frame.height, limit);
  if (predicted) {
    return {
      error: `${predicted} (full-resolution frame ${frame.width}x${frame.height}); nothing was rendered`,
      effect: "none",
    };
  }
  const cut = async (file: Buffer, source: RenderSource) => {
    const { width, height } = cropFrame(file);
    const regions = fitted(width, height);
    const rendered = overLimit(regions, width, height, limit);
    if (rendered) throw new Error(`${rendered} (render ${width}x${height})`);
    const boxes = regions.map((region) => pixelBox(region, width, height));
    const jpegs = await regionJpegs(file, boxes);
    return {
      photo_id: String(source.photo_id),
      render: {
        width,
        height,
        ...DETAIL_RENDER,
        source: source.route,
        left_on_photo: source.left_on_photo,
      },
      regions: boxes.map((box, index) => ({
        box,
        ...(regions[index] === args.regions[index] ? {} : { clamped_region: regions[index] }),
        jpeg_quality: jpegs[index].quality,
        image: { mime_type: "image/jpeg", data: jpegs[index].jpeg.toString("base64") },
      })),
    };
  };
  let photoId: Input = args.photo_ids[0];
  const request = { photo_id: photoId, tool: "get_photo_detail" };
  return renderUnmarked(
    {
      saved: request,
      copy: () => ({ photo_id: photoId, tool: "get_photo_detail" }),
      resolved: (reply) => {
        const source = reply.result?.data as { photo_id: Input } | undefined;
        if (source) photoId = source.photo_id;
      },
      acceptPrivate: async (reply) => {
        const source = reply.result?.data as RenderSource & { width: number; height: number };
        const file = await readFile(source.path).catch(() => undefined);
        if (!file || !framed(file, source.width, source.height)) return undefined;
        try {
          return { result: { ...reply.result, data: await cut(file, source) } };
        } catch (error) {
          return {
            result: {
              ...reply.result,
              data: undefined,
              failed: [{ photo_id: String(source.photo_id), reason: reasonOf(error) }],
            },
          };
        }
      },
      readCopy: cut,
    },
    dispatcher,
    deadline - performance.now(),
    options,
  );
}
