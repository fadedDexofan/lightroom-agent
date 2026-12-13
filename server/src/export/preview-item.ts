import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { batchItemOf, inputBatch, type Accept, type BatchItem, type InputBatch } from "../tools/input-batch.js";
import type { Input, ItemFailure, PluginReply } from "../tools/tool-result.js";

export interface RenderedPreview {
  photo_id: string;
  image?: { data?: unknown; mime_type?: unknown };
  [key: string]: unknown;
}

export type PreviewItem = BatchItem<RenderedPreview>;

const OPEN_IN_DEVELOP = "active_in_develop";

type PluginItemFailure = ItemFailure & { cause?: string };

export interface PreviewRequest {
  action: string;
  input: Input;
  size?: number;
}

const WAY_OUT =
  " Switch Lightroom to Library and ask again; to see the photo now, call render_photo, which tries a private render first." +
  " Its export fallback leaves one Export history step and the exported mark on the photo (not available in read-only mode)." +
  " For the photo open in Develop, take one look before editing and one after, not one per step.";

export function jpegOf(preview: RenderedPreview): Buffer {
  if (preview.image?.mime_type !== "image/jpeg" || typeof preview.image.data !== "string") {
    throw new Error("Plugin returned no JPEG preview");
  }
  return Buffer.from(preview.image.data, "base64");
}

export async function previewItem(
  dispatcher: Pick<Dispatcher, "call">,
  { action, input, size }: PreviewRequest,
  timeoutMs: number,
  options: CallOptions | undefined,
): Promise<PreviewItem> {
  const params = size === undefined ? { photo_ids: [input] } : { photo_ids: [input], size };
  return itemOf(input, await dispatcher.call(action, params, timeoutMs, options));
}

function itemOf(input: Input, response: PluginReply): PreviewItem {
  const item = batchItemOf(input, response, "preview", (data) => {
    const preview = data as RenderedPreview | undefined;
    return preview && { ...preview, photo_id: String(preview.photo_id) };
  });
  if (!("failed" in item)) return item;
  const { cause, ...failure } = item.failed as PluginItemFailure;
  return { failed: cause === OPEN_IN_DEVELOP ? { ...failure, reason: `${failure.reason}.${WAY_OUT}` } : failure };
}

export function previewBatch(
  dispatcher: Pick<Dispatcher, "call">,
  inputs: readonly Input[],
  request: { action: string; size?: number; budgetMs: number },
  options: CallOptions | undefined,
  accept: Accept<RenderedPreview>,
): Promise<InputBatch> {
  return inputBatch(
    inputs,
    request.budgetMs,
    options,
    (input, timeoutMs) =>
      previewItem(dispatcher, { action: request.action, input, size: request.size }, timeoutMs, options),
    accept,
  );
}
