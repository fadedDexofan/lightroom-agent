import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { jpegOf, type RenderedPreview } from "./preview-item.js";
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

interface PrivateRender extends RenderedPreview {
  route: "private";
  width: number;
  height: number;
  left_on_photo: [];
}

async function checkedPrivateRender(data: PrivateRender) {
  try {
    const file = jpegOf(data);
    if (!readJpegHeader(file).whole) return;
    const { width, height } = await decodedSize(file);
    if (width !== data.width || height !== data.height) return;
    return { ...data, bytes: file.length, jpeg_quality: RENDITION_JPEG_QUALITY };
  } catch {
    return;
  }
}

export async function renderPhoto(
  args: RenderPhotoArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const request = {
    photo_id: args.photo_ids[0],
    long_edge: previewEdge(args.size ?? DEFAULT_SIZE),
    tool: "render_photo",
  };
  let reply = await dispatcher.call("render_saved", request, budgetMs, options);
  const data = reply.result?.data as PrivateRender | { route: "export" } | undefined;
  if (data?.route === "private") {
    const checked = await checkedPrivateRender(data);
    if (checked) return { result: { ...reply.result, data: checked } };
    reply = await dispatcher.call(
      "render_source",
      { ...request, photo_id: data.photo_id },
      deadline - performance.now(),
      options,
    );
  }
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
      route: source.route,
      left_on_photo: source.left_on_photo,
      image: { mime_type: "image/jpeg", data: file.toString("base64") },
    };
  });
}
