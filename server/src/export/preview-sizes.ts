import type { EncodedCrop } from "../catalog/image-codec.js";
import type { JSONObject } from "@modelcontextprotocol/server";

export const PREVIEW_SIZES = { cull: 864, review: 1728 } as const;

export const MAX_IMAGE_BYTES = 3.5 * 1024 * 1024;

export const IMAGE_LIMIT = `${MAX_IMAGE_BYTES / 1024 / 1024} MiB`;

export const MAX_SERVER_EDGE = 2000;

export function fittedJpeg(crop: EncodedCrop, what: string): Buffer {
  if (!crop.fitted)
    throw new Error(`${what} exceeds the ${IMAGE_LIMIT} byte limit even at JPEG quality ${crop.quality}`);
  return crop.jpeg;
}

export type PreviewSize = number | keyof typeof PREVIEW_SIZES;

export function previewEdge(size: PreviewSize): number {
  return Math.floor(typeof size === "string" ? PREVIEW_SIZES[size] : size);
}

export function previewSizeSchema(maximum: number, describe: (range: string) => string): JSONObject {
  const minimum = 64;
  return {
    description: describe(`${minimum}-${maximum}`),
    oneOf: [
      { type: "number", minimum, maximum },
      { type: "string", enum: Object.keys(PREVIEW_SIZES) },
    ],
  };
}
