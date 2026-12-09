import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { withRenderedFile } from "./photo-detail.js";
import { IMAGE_LIMIT, MAX_IMAGE_BYTES, PREVIEW_SIZES, previewEdge, type PreviewSize } from "./preview-sizes.js";
import { readJpegHeader } from "./rendered-image.js";
import { decodedSize } from "../catalog/image-codec.js";
import type { OnePhoto, PluginReply } from "../tools/tool-result.js";

export interface RenderPhotoArgs {
  photo_ids: OnePhoto;
  size?: PreviewSize;
}

export const RENDITION_JPEG_QUALITY = 80;
export const INTERNAL_RENDITION_EDGE = PREVIEW_SIZES.cull;
const DEFAULT_SIZE = PREVIEW_SIZES.review;

export async function renderPhoto(
  args: RenderPhotoArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const reply = await dispatcher.call(
    "render_source",
    { photo_id: args.photo_ids[0], long_edge: previewEdge(args.size ?? DEFAULT_SIZE), tool: "render_photo" },
    budgetMs,
    options,
  );
  return withRenderedFile(reply, async (file, source) => {
    if (file.length > MAX_IMAGE_BYTES) {
      throw new Error(
        `Lightroom's rendition is ${file.length} bytes, over the ${IMAGE_LIMIT} image limit; ask for a smaller size`,
      );
    }
    const header = readJpegHeader(file);
    const { width, height } = header.whole && header.frame ? header.frame : await decodedSize(file);
    return {
      photo_id: String(source.photo_id),
      width,
      height,
      bytes: file.length,
      jpeg_quality: RENDITION_JPEG_QUALITY,
      left_on_photo: source.left_on_photo,
      image: { mime_type: "image/jpeg", data: file.toString("base64") },
    };
  });
}
