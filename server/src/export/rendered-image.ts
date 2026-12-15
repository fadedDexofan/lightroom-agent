export interface NormalizedRegion {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface PixelBox {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface RgbaImage {
  width: number;
  height: number;
  data: Uint8Array;
}

const INTEGER_TOLERANCE = 1e-9;

export interface JpegFrame {
  width: number;
  height: number;
  sampling: readonly { h: number; v: number }[];
}

const FRAME_MARKERS = new Set([0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf]);

export interface JpegSegment {
  marker: number;
  body: Buffer;
}

export interface JpegHeader {
  frame?: JpegFrame;
  segments: JpegSegment[];
  whole: boolean;
}

function endsWithEoi(encoded: Buffer): boolean {
  let end = encoded.length;
  while (end > 0 && encoded[end - 1] === 0) end--;
  return end >= 2 && encoded[end - 2] === 0xff && encoded[end - 1] === 0xd9;
}

export function readJpegHeader(encoded: Buffer): JpegHeader {
  const segments: JpegSegment[] = [];
  let frame: JpegFrame | undefined;
  let complete = true;
  let scan = false;
  let at = 2;
  while (at + 4 <= encoded.length && encoded[at] === 0xff) {
    const marker = encoded[at + 1];
    if (marker === 0xff) {
      at++;
      continue;
    }
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) {
      at += 2;
      continue;
    }
    if (marker === 0xd9) break;
    if (marker === 0xda) {
      scan = true;
      break;
    }
    const length = encoded.readUInt16BE(at + 2);
    if (length < 2 || at + 2 + length > encoded.length) complete = false;
    const body = encoded.subarray(at + 4, at + 2 + length);
    segments.push({ marker, body });
    if (FRAME_MARKERS.has(marker) && !frame && body.length >= 6 && body.length >= 6 + body[5] * 3) {
      frame = {
        height: body.readUInt16BE(1),
        width: body.readUInt16BE(3),
        sampling: Array.from({ length: body[5] }, (_, i) => ({ h: body[7 + i * 3] >> 4, v: body[7 + i * 3] & 15 })),
      };
    }
    at += 2 + length;
  }
  const whole =
    encoded[0] === 0xff &&
    encoded[1] === 0xd8 &&
    complete &&
    scan &&
    endsWithEoi(encoded) &&
    frame !== undefined &&
    frame.width > 0 &&
    frame.height > 0 &&
    frame.sampling.length > 0;
  return { ...(frame ? { frame } : {}), segments, whole };
}

export function cropFrame(encoded: Buffer): JpegFrame {
  const { frame } = readJpegHeader(encoded);
  if (!frame) throw new Error("The JPEG has no frame header before its image data.");
  return frame;
}

function snapped(value: number): number {
  const nearest = Math.round(value);
  return Math.abs(value - nearest) < INTEGER_TOLERANCE ? nearest : value;
}

export function pixelBox(region: NormalizedRegion, width: number, height: number): PixelBox {
  const left = Math.min(width - 1, Math.floor(snapped(region.x * width)));
  const top = Math.min(height - 1, Math.floor(snapped(region.y * height)));
  const right = Math.min(width, Math.max(left + 1, Math.ceil(snapped((region.x + region.width) * width))));
  const bottom = Math.min(height, Math.max(top + 1, Math.ceil(snapped((region.y + region.height) * height))));
  return { x: left, y: top, width: right - left, height: bottom - top };
}
