import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { batchReply, inputBatch, oncePerPhoto, reasonOf } from "../tools/input-batch.js";
import { jpegOf, previewItem, type RenderedPreview } from "../export/preview-item.js";
import type { Input, PluginReply } from "../tools/tool-result.js";
import { decodedCellSums } from "./image-codec.js";
import { luma } from "./image-measures.js";

export interface DuplicateGroupArgs {
  photo_ids: Input[];
  time_window_seconds?: number;
  max_hamming_distance?: number;
}
interface Sample {
  photo_id: string;
  capture_seconds: number;
  capture_time?: string;
  hash: boolean[];
}

const HASH_CELLS = { width: 9, height: 8 } as const;

export const HASH_BITS = (HASH_CELLS.width - 1) * HASH_CELLS.height;
export const DUPLICATE_PREVIEW_EDGE = 64;
export const MAX_DUPLICATE_PHOTO_IDS = 100;
export const DUPLICATE_DEFAULTS = { time_window_seconds: 5, max_hamming_distance: 10 } as const;

async function hashPreview(encoded: Buffer): Promise<boolean[]> {
  const { totals } = await decodedCellSums(encoded, HASH_CELLS);
  const cell = (offset: number) => luma(totals, offset * 3);
  return Array.from({ length: (HASH_CELLS.width - 1) * HASH_CELLS.height }, (_, i) => {
    const offset = Math.floor(i / (HASH_CELLS.width - 1)) * HASH_CELLS.width + (i % (HASH_CELLS.width - 1));
    return cell(offset) > cell(offset + 1);
  });
}

export async function findDuplicateGroups(
  args: DuplicateGroupArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const window = args.time_window_seconds ?? DUPLICATE_DEFAULTS.time_window_seconds;
  const distance = args.max_hamming_distance ?? DUPLICATE_DEFAULTS.max_hamming_distance;
  const samples: Sample[][] = [];
  const once = oncePerPhoto<RenderedPreview>(
    (input, timeoutMs) => previewItem(dispatcher, { action: "render_duplicate_preview", input }, timeoutMs, options),
    async (preview, fail) => {
      const { photo_id } = preview;
      const capture_seconds = preview.capture_seconds as number;
      const capture_time = preview.capture_time as string | undefined;
      let hash: boolean[];
      try {
        hash = await hashPreview(jpegOf(preview));
      } catch (error) {
        fail({ photo_id, reason: reasonOf(error) });
        return;
      }
      const sample: Sample = { photo_id, capture_seconds, capture_time, hash };
      const group = samples.find((group) =>
        group.every(
          (member) =>
            Math.abs(member.capture_seconds - sample.capture_seconds) <= window &&
            member.hash.reduce((sum, bit, i) => sum + Number(bit !== sample.hash[i]), 0) <= distance,
        ),
      );
      if (group) group.push(sample);
      else samples.push([sample]);
    },
  );
  const batch = await inputBatch(args.photo_ids, budgetMs, options, once.read, once.accept);
  const photos = samples.flat().map(({ photo_id, capture_time }) => ({ photo_id, capture_time }));
  return batchReply(
    batch,
    photos.length
      ? {
          groups: samples
            .filter((group) => group.length >= 2)
            .map((group) => ({ photo_ids: group.map((sample) => sample.photo_id) })),
          photos,
          time_window_seconds: window,
          max_hamming_distance: distance,
        }
      : undefined,
  );
}
