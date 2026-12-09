import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { batchReply, reasonOf } from "../tools/input-batch.js";
import { jpegOf, previewBatch } from "../export/preview-item.js";
import { decodeJpeg, type NormalizedRegion, pixelBox } from "../export/rendered-image.js";
import type { Input, PluginReply } from "../tools/tool-result.js";
import { measuredImage, measures, sharpness } from "./image-measures.js";

const STATS_PREVIEW_SIZE = 512;
export const MAX_STATS_REGIONS = 8;

export interface NamedRegion extends NormalizedRegion {
  name: string;
}

export function photoStats(encoded: Buffer, regions: readonly NamedRegion[] = []) {
  const preview = decodeJpeg(encoded);
  const image = measuredImage(preview);
  const { histogram, mean_luminance, shadow_fraction, highlight_fraction, channels, cast } = measures(image);
  return {
    width: preview.width,
    height: preview.height,
    histogram,
    mean_luminance,
    shadow_fraction,
    highlight_fraction,
    sharpness: sharpness(image),
    channels,
    cast,
    ...(regions.length
      ? {
          regions: regions.map(({ name, ...region }) => ({
            name,
            ...measures(image, pixelBox(region, image.width, image.height)),
          })),
        }
      : {}),
  };
}

export async function getPhotoStats(
  { photo_ids: photoIds, regions }: { photo_ids: Input[]; regions?: NamedRegion[] },
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const results: ({ photo_id: string } & ReturnType<typeof photoStats>)[] = [];
  const batch = await previewBatch(
    dispatcher,
    photoIds,
    { action: "render_preview", size: STATS_PREVIEW_SIZE, budgetMs },
    options,
    (preview, fail) => {
      try {
        results.push({ photo_id: preview.photo_id, ...photoStats(jpegOf(preview), regions) });
      } catch (error) {
        fail({ photo_id: preview.photo_id, reason: reasonOf(error) });
      }
    },
  );
  return batchReply(batch, results.length ? { results } : undefined);
}
