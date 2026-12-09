import { inflateSync } from "node:zlib";
import type { RgbaImage } from "../export/rendered-image.js";
import type { ToSrgb } from "./color-profile.js";

export const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const MAX_PROFILE_BYTES = 16 * 1024 * 1024;

const CHANNELS: Record<number, { channels: number; depths: readonly number[] }> = {
  0: { channels: 1, depths: [8, 16] },
  2: { channels: 3, depths: [8, 16] },
  3: { channels: 1, depths: [8] },
  4: { channels: 2, depths: [8, 16] },
  6: { channels: 4, depths: [8, 16] },
};

const CRC_TABLE = Uint32Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});

function crc32(bytes: Buffer): number {
  let c = 0xffffffff;
  for (const byte of bytes) c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

export class UnreadablePng extends Error {}

interface Header {
  width: number;
  height: number;
  depth: number;
  colorType: number;
}

export interface PngFile {
  width: number;
  height: number;
  icc?: Buffer;
  srgbChunk: boolean;
  exif?: Buffer;
  pixels: (converterFor: (maxLevel: number) => ToSrgb) => RgbaImage;
}

function headerOf(data: Buffer): Header {
  if (data.length < 13) throw new UnreadablePng("The PNG header is cut short.");
  const header = {
    width: data.readUInt32BE(0),
    height: data.readUInt32BE(4),
    depth: data[8],
    colorType: data[9],
  };
  if (data[12] !== 0) {
    throw new UnreadablePng("The PNG is interlaced, which this tool does not read; save it without interlacing.");
  }
  const kind = CHANNELS[header.colorType];
  if (!kind || !kind.depths.includes(header.depth) || data[10] !== 0 || data[11] !== 0) {
    throw new UnreadablePng(
      `The PNG has colour type ${header.colorType} at ${header.depth} bits; only 8- and 16-bit grey, grey with alpha, RGB and RGBA and 8-bit palette images are read.`,
    );
  }
  if (header.width === 0 || header.height === 0) throw new UnreadablePng("The PNG has no pixels.");
  return header;
}

function inflated(data: Buffer, limit: number, tooLarge: string): Buffer {
  try {
    return inflateSync(data, { maxOutputLength: limit });
  } catch (error) {
    if (error instanceof RangeError) throw new UnreadablePng(tooLarge);
    throw error;
  }
}

function unfilter(data: Buffer, rowBytes: number, rows: number, bpp: number): void {
  const stride = rowBytes + 1;
  for (let y = 0; y < rows; y++) {
    const filter = data[y * stride];
    const row = y * stride + 1,
      previous = row - stride;
    for (let i = 0; i < rowBytes; i++) {
      const left = i >= bpp ? data[row + i - bpp] : 0;
      const up = y > 0 ? data[previous + i] : 0;
      const upLeft = y > 0 && i >= bpp ? data[previous + i - bpp] : 0;
      let predictor: number;
      switch (filter) {
        case 0:
          predictor = 0;
          break;
        case 1:
          predictor = left;
          break;
        case 2:
          predictor = up;
          break;
        case 3:
          predictor = (left + up) >> 1;
          break;
        case 4: {
          const estimate = left + up - upLeft;
          const toLeft = Math.abs(estimate - left),
            toUp = Math.abs(estimate - up),
            toUpLeft = Math.abs(estimate - upLeft);
          predictor = toLeft <= toUp && toLeft <= toUpLeft ? left : toUp <= toUpLeft ? up : upLeft;
          break;
        }
        default:
          throw new UnreadablePng(`The PNG row ${y} has an unknown filter type ${filter}.`);
      }
      data[row + i] = (data[row + i] + predictor) & 0xff;
    }
  }
}

export function readPng(file: Buffer): PngFile {
  let header: Header | undefined;
  let palette: Buffer | undefined;
  let icc: Buffer | undefined;
  let exif: Buffer | undefined;
  let srgbChunk = false;
  const parts: Buffer[] = [];
  let ended = false;
  let at = PNG_SIGNATURE.length;
  while (at + 12 <= file.length) {
    const length = file.readUInt32BE(at);
    const type = file.toString("latin1", at + 4, at + 8);
    if (at + 12 + length > file.length) throw new UnreadablePng(`The PNG chunk ${type} is cut short.`);
    if (crc32(file.subarray(at + 4, at + 8 + length)) !== file.readUInt32BE(at + 8 + length)) {
      throw new UnreadablePng(`The PNG chunk ${type} fails its CRC check; the file is damaged.`);
    }
    const data = file.subarray(at + 8, at + 8 + length);
    at += 12 + length;
    if (type === "IHDR") header = headerOf(data);
    else if (type === "PLTE") palette = data;
    else if (type === "IDAT") parts.push(data);
    else if (type === "sRGB") srgbChunk = true;
    else if (type === "eXIf") exif = Buffer.from(data);
    else if (type === "iCCP") {
      const nameEnd = data.indexOf(0);
      if (nameEnd < 0 || data[nameEnd + 1] !== 0) throw new UnreadablePng("The PNG colour profile cannot be read.");
      icc = inflated(data.subarray(nameEnd + 2), MAX_PROFILE_BYTES, "The PNG colour profile inflates past 16 MiB.");
    } else if (type === "IEND") {
      ended = true;
      break;
    }
  }
  if (!ended) throw new UnreadablePng("The PNG ends before its IEND chunk; the file is cut short or damaged.");
  if (!header) throw new UnreadablePng("The PNG has no header chunk.");
  const { width, height, depth, colorType } = header;
  if (colorType === 3 && !palette) throw new UnreadablePng("The palette PNG has no palette.");
  const { channels } = CHANNELS[colorType];
  const bytes = depth / 8;
  const rowBytes = width * channels * bytes;
  const expected = height * (rowBytes + 1);
  const pixels = (converterFor: (maxLevel: number) => ToSrgb): RgbaImage => {
    const compressed = parts.length === 1 ? parts[0] : Buffer.concat(parts);
    parts.length = 0;
    const samples = inflated(
      compressed,
      expected,
      `The PNG image data is larger than its header's ${width}×${height} pixels allow.`,
    );
    if (samples.length < expected) throw new UnreadablePng("The PNG image data is cut short.");
    unfilter(samples, rowBytes, height, channels * bytes);
    const convert = converterFor(colorType === 3 ? 255 : (1 << depth) - 1);
    const level = bytes === 2 ? (i: number) => samples.readUInt16BE(i) : (i: number) => samples[i];
    const data = new Uint8Array(width * height * 4);
    for (let y = 0; y < height; y++) {
      const row = y * (rowBytes + 1) + 1;
      for (let x = 0; x < width; x++) {
        const first = row + x * channels * bytes,
          out = (y * width + x) * 4;
        if (colorType === 3) {
          const index = samples[first] * 3;
          if (index + 2 >= palette!.length) throw new UnreadablePng("The PNG uses a colour outside its palette.");
          convert(palette![index], palette![index + 1], palette![index + 2], data, out);
        } else if (channels <= 2) {
          const grey = level(first);
          convert(grey, grey, grey, data, out);
        } else {
          convert(level(first), level(first + bytes), level(first + 2 * bytes), data, out);
        }
        data[out + 3] = 255;
      }
    }
    return { width, height, data };
  };
  return { width, height, icc, srgbChunk, exif, pixels };
}
