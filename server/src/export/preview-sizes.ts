import type { JSONObject } from "@modelcontextprotocol/server";

export const PREVIEW_SIZES = { cull: 864, review: 1728 } as const;

export const MAX_IMAGE_BYTES = 3.5 * 1024 * 1024;

export const IMAGE_LIMIT = `${MAX_IMAGE_BYTES / 1024 / 1024} MiB`;

const PREVIEW_EDGE_RANGE = { minimum: 64, maximum: 2048 } as const;

export const PREVIEW_EDGES = `${PREVIEW_EDGE_RANGE.minimum}-${PREVIEW_EDGE_RANGE.maximum}`;

export type PreviewSize = number | keyof typeof PREVIEW_SIZES;

export function previewEdge(size: PreviewSize): number {
  return Math.floor(typeof size === "string" ? PREVIEW_SIZES[size] : size);
}

export function previewSizeSchema(description: string): JSONObject {
  return {
    description,
    oneOf: [
      { type: "number", ...PREVIEW_EDGE_RANGE },
      { type: "string", enum: Object.keys(PREVIEW_SIZES) },
    ],
  };
}
