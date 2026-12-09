import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { batchReply, reasonOf } from "../tools/input-batch.js";
import { jpegOf, previewBatch } from "../export/preview-item.js";
import type { Input, PluginReply } from "../tools/tool-result.js";
import { decodedGrid } from "./image-codec.js";
import { MEASURE_EDGE, measures, type NamedRegion, regionMeasures, sharpness } from "./image-measures.js";

export async function photoStats(encoded: Buffer, regions: readonly NamedRegion[] = []) {
  const { width, height, grid: image } = await decodedGrid(encoded, { edge: MEASURE_EDGE });
  const { histogram, mean_luminance, shadow_fraction, highlight_fraction, channels, cast } = measures(image);
  return {
    width,
    height,
    histogram,
    mean_luminance,
    shadow_fraction,
    highlight_fraction,
    sharpness: sharpness(image),
    channels,
    cast,
    ...(regions.length ? { regions: regionMeasures(image, regions) } : {}),
  };
}

export async function getPhotoStats(
  { photo_ids: photoIds, regions }: { photo_ids: Input[]; regions?: NamedRegion[] },
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const results: ({ photo_id: string } & Awaited<ReturnType<typeof photoStats>>)[] = [];
  const batch = await previewBatch(
    dispatcher,
    photoIds,
    { action: "render_preview", size: MEASURE_EDGE, budgetMs },
    options,
    async (preview, fail) => {
      try {
        results.push({ photo_id: preview.photo_id, ...(await photoStats(jpegOf(preview), regions)) });
      } catch (error) {
        fail({ photo_id: preview.photo_id, reason: reasonOf(error) });
      }
    },
  );
  return batchReply(batch, results.length ? { results } : undefined);
}
