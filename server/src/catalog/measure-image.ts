import { constants } from "node:fs";
import { open, stat } from "node:fs/promises";
import {
  decodeJpeg,
  JPEG_DECODE_BUDGET_MIB,
  type JpegFrame,
  jpegDecodeBytes,
  pixelBox,
  type RgbaImage,
} from "../export/rendered-image.js";
import { reasonOf } from "../tools/input-batch.js";
import type { PluginReply } from "../tools/tool-result.js";
import { type ColourSource, readProfile, type ToSrgb, toSrgb, UnmeasurableProfile } from "./color-profile.js";
import { readExif } from "./exif.js";
import { measuredImage, measures, type NamedRegion, regionMeasures } from "./image-measures.js";
import { PNG_SIGNATURE, readPng } from "./png-decoder.js";

const BANDS = {
  top_third: { x: 0, y: 0, width: 1, height: 1 / 3 },
  bottom_third: { x: 0, y: 2 / 3, width: 1, height: 1 / 3 },
} as const;

export const MAX_MEGAPIXELS = 110;
const WIDEST_PNG_PIXEL_BYTES = 8;
const PNG_OVERHEAD = 1.01;
export const MAX_FILE_MIB = Math.ceil((MAX_MEGAPIXELS * 1e6 * WIDEST_PNG_PIXEL_BYTES * PNG_OVERHEAD) / 1024 / 1024);
const SMALLER = "export the reference smaller, since it is measured at 512 px";
const TIFF_SIGNATURES = [Buffer.from("II*\0", "latin1"), Buffer.from("MM\0*", "latin1")];
const EXIF_HEADER = "Exif\0\0";
const ICC_HEADER = "ICC_PROFILE\0";
const FRAME_MARKERS = new Set([0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf]);

interface Source extends ColourSource {
  width: number;
  height: number;
  exif?: Buffer;
  pixels: (converterFor: (maxLevel: number) => ToSrgb) => RgbaImage;
}

function jpegOf(file: Buffer): Source {
  const chunks: Buffer[] = [];
  let chunkCount = 0;
  let exif: Buffer | undefined;
  let frame: JpegFrame | undefined;
  let at = 2;
  while (at + 4 <= file.length && file[at] === 0xff) {
    const marker = file[at + 1];
    if (marker === 0xff) {
      at++;
      continue;
    }
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) {
      at += 2;
      continue;
    }
    if (marker === 0xda || marker === 0xd9) break;
    const length = file.readUInt16BE(at + 2);
    const body = file.subarray(at + 4, at + 2 + length);
    if (marker === 0xe1 && !exif && body.toString("latin1", 0, 6) === EXIF_HEADER) exif = body.subarray(6);
    if (marker === 0xe2 && body.toString("latin1", 0, 12) === ICC_HEADER && body[12] >= 1) {
      chunks[body[12] - 1] = body.subarray(14);
      chunkCount = body[13];
    }
    if (FRAME_MARKERS.has(marker) && !frame && body.length >= 6 && body.length >= 6 + body[5] * 3) {
      frame = {
        height: body.readUInt16BE(1),
        width: body.readUInt16BE(3),
        sampling: Array.from({ length: body[5] }, (_, i) => ({ h: body[7 + i * 3] >> 4, v: body[7 + i * 3] & 15 })),
      };
    }
    at += 2 + length;
  }
  if (!frame) throw new Error("The JPEG has no frame header before its image data.");
  const parts = Array.from({ length: chunkCount }, (_, index) => chunks[index]);
  if (parts.some((part) => part === undefined) || chunks.length > chunkCount) {
    throw new UnmeasurableProfile(
      "The JPEG's ICC profile is split into parts that do not join; export the reference as sRGB and measure that file.",
    );
  }
  const { width, height } = frame;
  const needed = jpegDecodeBytes(frame);
  return {
    width,
    height,
    exif,
    exifAdobeRgb: readExif(exif).adobeRgb,
    ...(chunkCount ? { icc: Buffer.concat(parts) } : {}),
    pixels: (converterFor) => {
      if (needed > JPEG_DECODE_BUDGET_MIB * 1024 * 1024) {
        throw new Error(
          `Decoding this ${width}×${height} JPEG with its colour sampling needs about ${Math.ceil(needed / 1024 / 1024)} MiB, more than the ${JPEG_DECODE_BUDGET_MIB} MiB its decoder may use: export it smaller (or with subsampled colour).`,
        );
      }
      const image = decodeJpeg(file);
      const convert = converterFor(255);
      const { data } = image;
      for (let offset = 0; offset < data.length; offset += 4) {
        convert(data[offset], data[offset + 1], data[offset + 2], data, offset);
      }
      return image;
    },
  };
}

async function readReference(filePath: string): Promise<Buffer> {
  const notRegular = "The path is not a regular file; give the path of a JPEG or PNG.";
  if (!(await stat(filePath)).isFile()) throw new Error(notRegular);
  const handle = await open(filePath, constants.O_RDONLY | (constants.O_NONBLOCK ?? 0));
  try {
    const opened = await handle.stat();
    if (!opened.isFile()) throw new Error(notRegular);
    const { size } = opened;
    if (size > MAX_FILE_MIB * 1024 * 1024) {
      throw new Error(
        `The file holds ${(size / 1024 / 1024).toFixed(1)} MiB; measure_image reads files up to ${MAX_FILE_MIB} MiB: ${SMALLER}.`,
      );
    }
    const head = Buffer.alloc(8);
    await handle.read(head, 0, 8, 0);
    const isPng = head.equals(PNG_SIGNATURE),
      isJpeg = head[0] === 0xff && head[1] === 0xd8;
    if (!isPng && !isJpeg) {
      if (TIFF_SIGNATURES.some((signature) => head.subarray(0, 4).equals(signature)) || /\.tiff?$/i.test(filePath)) {
        throw new Error("TIFF files are not read; export the reference as a JPEG or PNG and measure that file.");
      }
      throw new Error(
        "The file is neither a JPEG nor a PNG; export the reference as a JPEG or PNG and measure that file.",
      );
    }
    return await handle.readFile();
  } finally {
    await handle.close();
  }
}

function sourceOf(file: Buffer): Source {
  const source = file.subarray(0, 8).equals(PNG_SIGNATURE) ? readPng(file) : jpegOf(file);
  if (source.width * source.height > MAX_MEGAPIXELS * 1e6) {
    throw new Error(
      `The image is ${source.width}×${source.height} (${((source.width * source.height) / 1e6).toFixed(1)} megapixels); measure_image reads images up to ${MAX_MEGAPIXELS} megapixels: ${SMALLER}.`,
    );
  }
  return source;
}

export async function measureImage({
  path: filePath,
  regions = [],
}: {
  path: string;
  regions?: NamedRegion[];
}): Promise<PluginReply> {
  try {
    const source = sourceOf(await readReference(filePath));
    const { space, report } = readProfile(source);
    const { orientation } = readExif(source.exif);
    const measured = measuredImage(
      source.pixels((maxLevel) => toSrgb(space, maxLevel)),
      orientation,
    );
    const turned = orientation >= 5;
    const band = (region: (typeof BANDS)[keyof typeof BANDS]) =>
      measures(measured, pixelBox(region, measured.width, measured.height));
    return {
      result: {
        data: {
          path: filePath,
          width: turned ? source.height : source.width,
          height: turned ? source.width : source.height,
          profile: report,
          ...measures(measured),
          bands: { top_third: band(BANDS.top_third), bottom_third: band(BANDS.bottom_third) },
          ...(regions.length ? { regions: regionMeasures(measured, regions) } : {}),
        },
      },
    };
  } catch (error) {
    return { error: `${filePath} was not measured: ${reasonOf(error)}` };
  }
}
