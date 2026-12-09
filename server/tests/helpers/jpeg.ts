import { decodedGrid, encodedCrops } from '../../src/catalog/image-codec.js';
import { readJpegHeader, type RgbaImage } from '../../src/export/rendered-image.js';
import { png } from './reference-files.js';

function segment(marker: number, body: number[]): Buffer {
  const length = body.length + 2;
  return Buffer.from([0xff, marker, length >> 8, length & 0xff, ...body]);
}

export function midGreyJpeg(width: number, height: number): Buffer {
  const blocks = Math.ceil(width / 8) * Math.ceil(height / 8);
  const scan = Buffer.alloc(Math.ceil((blocks * 2) / 8));
  const used = (blocks * 2) % 8;
  if (used) scan[scan.length - 1] = 0xff >> used;
  const onlySymbolZero = (tableClass: number) => [tableClass << 4, 1, ...new Array<number>(15).fill(0), 0];
  return Buffer.concat([
    Buffer.from([0xff, 0xd8]),
    segment(0xdb, [0, ...new Array<number>(64).fill(1)]),
    segment(0xc0, [8, height >> 8, height & 0xff, width >> 8, width & 0xff, 1, 1, 0x11, 0]),
    segment(0xc4, [...onlySymbolZero(0), ...onlySymbolZero(1)]),
    segment(0xda, [1, 1, 0, 0, 63, 0]),
    scan,
    Buffer.from([0xff, 0xd9]),
  ]);
}

export function paddedJpeg(jpeg: Buffer, bytes: number): Buffer {
  const comments: Buffer[] = [];
  for (let missing = bytes - jpeg.length; missing > 0; missing -= 65537) {
    const text = Math.max(0, Math.min(65533, missing - 4));
    const header = Buffer.from([0xff, 0xfe, 0, 0]);
    header.writeUInt16BE(text + 2, 2);
    comments.push(header, Buffer.alloc(text, 0x20));
  }
  return Buffer.concat([jpeg.subarray(0, 2), ...comments, jpeg.subarray(2)]);
}

const UNLIMITED_BYTES = 2 ** 32 - 1;

export async function jpegOfPixels({ width, height, data }: RgbaImage): Promise<Buffer> {
  const source = png(width, height, (x, y) => {
    const at = (y * width + x) * 4;
    return [data[at], data[at + 1], data[at + 2]];
  });
  const [crop] = (await encodedCrops(source, { maxBytes: UNLIMITED_BYTES })).crops;
  if (!crop.fitted) throw new Error('The codec did not encode the test image');
  return crop.jpeg;
}

export async function pixelsOf(jpeg: Buffer): Promise<RgbaImage> {
  const { frame } = readJpegHeader(jpeg);
  if (!frame) throw new Error('The JPEG has no frame header');
  return (await decodedGrid(jpeg, { cells: { width: frame.width, height: frame.height } })).grid;
}

const ANNEX_K_LUMINANCE = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51,
  87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101,
  72, 92, 95, 98, 112, 100, 103, 99,
];
const ZIGZAG = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
  35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47,
  55, 62, 63,
];

function ijgLuminanceTable(quality: number): number[] {
  const scale = quality < 50 ? Math.floor(5000 / quality) : 200 - quality * 2;
  return ANNEX_K_LUMINANCE.map((value) => Math.min(255, Math.max(1, Math.floor((value * scale + 50) / 100))));
}

export function jpegEncodingOf(encoded: Buffer) {
  const header = readJpegHeader(encoded);
  const dqt = header.segments.find((segment) => segment.marker === 0xdb && (segment.body[0] & 0x0f) === 0);
  if (!dqt || dqt.body[0] >> 4 !== 0) throw new Error('No 8-bit luminance quantization table');
  const natural = Array<number>(64);
  ZIGZAG.forEach((at, i) => (natural[at] = dqt.body[1 + i]));
  const quality = [100, 95, 90, 85, 80, 75, 70, 65, 60, 55, 50, 45, 40, 35, 30].find((q) =>
    ijgLuminanceTable(q).every((value, i) => value === natural[i]),
  );
  return { sampling: header.frame?.sampling, quality };
}
