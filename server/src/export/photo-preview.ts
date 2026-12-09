import { BulkFolder } from "../tools/bulk-files.js";
import { REQUEST_CANCELLED, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { IMAGE_LIMIT, MAX_IMAGE_BYTES, PREVIEW_SIZES, previewEdge, type PreviewSize } from "./preview-sizes.js";
import { batchReply, inputBatch, oncePerPhoto, reasonOf, type InputBatch } from "../tools/input-batch.js";
import { jpegOf, previewBatch, previewItem, type PreviewItem, type RenderedPreview } from "./preview-item.js";
import { pixelBox, readJpegHeader, type NormalizedRegion } from "./rendered-image.js";
import { decodedSize, encodedCrops, type EncodedCrop } from "../catalog/image-codec.js";
import type { Input, ItemFailure, OnePhoto, PluginReply } from "../tools/tool-result.js";

export interface PreviewArgs {
  photo_ids: OnePhoto;
  size?: PreviewSize;
  region?: NormalizedRegion;
}

export interface PreviewBatchArgs {
  photo_ids: Input[];
  size?: PreviewSize;
}

export interface PreviewFilesArgs extends PreviewBatchArgs {
  folder?: string;
}

interface FittedPreview {
  photo_id: string;
  requested_size: number;
  width: number;
  height: number;
  bytes: number;
  scaled_by_server: boolean;
  encoded: Buffer;
}

const DEFAULT_SIZE = PREVIEW_SIZES.cull;
export const DEFAULT_BATCH_SIZE = 256;
export const MAX_REGION_SOURCE = 2048;
export const MAX_SERVER_EDGE = 2000;
export const BATCH_BUDGET_BYTES = 8 * 1024 * 1024;

function regionSourceEdge(edge: number, region: NormalizedRegion): number {
  return Math.min(MAX_REGION_SOURCE, Math.ceil(edge / Math.max(region.width, region.height)));
}

function fitted(
  preview: RenderedPreview,
  requestedSize: number,
  image: { width: number; height: number },
  encoded: Buffer,
  scaled: boolean,
): FittedPreview {
  return {
    photo_id: preview.photo_id,
    requested_size: requestedSize,
    width: image.width,
    height: image.height,
    bytes: encoded.length,
    scaled_by_server: scaled,
    encoded,
  };
}

function inline({ encoded, ...preview }: FittedPreview) {
  return { ...preview, image: { mime_type: "image/jpeg", data: encoded.toString("base64") } };
}

function fittedJpeg(crop: EncodedCrop, what: string): Buffer {
  if (!crop.fitted)
    throw new Error(`${what} exceeds the ${IMAGE_LIMIT} byte limit even at JPEG quality ${crop.quality}`);
  return crop.jpeg;
}

async function fitPreview(preview: RenderedPreview, edge: number): Promise<FittedPreview> {
  const source = jpegOf(preview);
  const header = readJpegHeader(source);
  const target = Math.min(edge, MAX_SERVER_EDGE);
  const frame = header.whole ? header.frame : undefined;
  if (frame && Math.max(frame.width, frame.height) <= target && source.length <= MAX_IMAGE_BYTES) {
    return fitted(preview, edge, frame, source, false);
  }
  const encoded = await encodedCrops(source, { edge: target, maxBytes: MAX_IMAGE_BYTES });
  const [crop] = encoded.crops;
  const jpeg = fittedJpeg(crop, "Preview");
  return fitted(preview, edge, crop, jpeg, crop.width !== encoded.width || crop.height !== encoded.height);
}

async function fitOrFail(
  preview: RenderedPreview,
  edge: number,
  fail: (failure: ItemFailure) => void,
): Promise<FittedPreview | undefined> {
  try {
    return await fitPreview(preview, edge);
  } catch (error) {
    fail({ photo_id: preview.photo_id, reason: reasonOf(error) });
    return undefined;
  }
}

async function cropPreview(
  preview: RenderedPreview,
  region: NormalizedRegion,
  requestedSize: number,
): Promise<FittedPreview> {
  const source = jpegOf(preview);
  const { width, height } = readJpegHeader(source).frame ?? (await decodedSize(source));
  const box = pixelBox(region, width, height);
  const [crop] = (await encodedCrops(source, { crops: [box], edge: MAX_SERVER_EDGE, maxBytes: MAX_IMAGE_BYTES })).crops;
  const jpeg = fittedJpeg(crop, "Region preview");
  return fitted(preview, requestedSize, crop, jpeg, crop.width !== box.width || crop.height !== box.height);
}

async function partsOf(
  item: PreviewItem,
  fit: (preview: RenderedPreview) => Promise<FittedPreview>,
): Promise<PluginReply> {
  if ("notFound" in item) return { result: { not_found: [item.notFound] } };
  if ("failed" in item) return { result: { failed: [item.failed] } };
  try {
    return { result: { data: inline(await fit(item.value)) } };
  } catch (error) {
    return { result: { failed: [{ photo_id: item.value.photo_id, reason: reasonOf(error) }] } };
  }
}

export async function renderPreview(
  args: PreviewArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const edge = previewEdge(args.size ?? DEFAULT_SIZE);
  const { region } = args;
  const requested = region ? regionSourceEdge(edge, region) : edge;
  const item = await previewItem(
    dispatcher,
    { action: "render_preview", input: args.photo_ids[0], size: requested },
    budgetMs,
    options,
  );
  if (options?.signal?.aborted) throw new Error(REQUEST_CANCELLED);
  return partsOf(
    item,
    region ? (preview) => cropPreview(preview, region, requested) : (preview) => fitPreview(preview, edge),
  );
}

export async function getPhotoPreviews(
  args: PreviewBatchArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const edge = previewEdge(args.size ?? DEFAULT_BATCH_SIZE);
  const previews: ReturnType<typeof inline>[] = [];
  let bytes = 0;
  const batch = await previewBatch(
    dispatcher,
    args.photo_ids,
    { action: "render_preview", size: edge, budgetMs },
    options,
    async (rendered, fail) => {
      const preview = await fitOrFail(rendered, edge, fail);
      if (!preview) return;
      if (bytes + preview.bytes > BATCH_BUDGET_BYTES) return false;
      bytes += preview.bytes;
      previews.push(inline(preview));
    },
  );
  return batchReply(batch, previews.length ? { previews } : undefined);
}

export async function getPhotoPreviewFiles(
  args: PreviewFilesArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const started = performance.now();
  const edge = previewEdge(args.size ?? DEFAULT_BATCH_SIZE);
  let output: BulkFolder;
  try {
    output = await BulkFolder.open(args.folder);
  } catch (error) {
    return { error: reasonOf(error), effect: "none" };
  }
  const files: (Omit<FittedPreview, "encoded"> & { path: string })[] = [];
  const once = oncePerPhoto<RenderedPreview>(
    (input, timeoutMs) => previewItem(dispatcher, { action: "render_preview", input, size: edge }, timeoutMs, options),
    async (rendered, fail) => {
      const preview = await fitOrFail(rendered, edge, fail);
      if (!preview) return;
      const { encoded, ...described } = preview;
      const written = await output.write(preview.photo_id, "jpg", encoded);
      files.push({ ...described, ...written });
    },
  );
  let batch: InputBatch;
  try {
    batch = await inputBatch(args.photo_ids, budgetMs - (performance.now() - started), options, once.read, once.accept);
  } catch (error) {
    await output.dropIfUnused();
    throw error;
  }
  return output.reply(batch, files.length ? { folder: await output.folder(), files } : undefined);
}
