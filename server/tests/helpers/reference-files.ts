import { crc32, deflateSync } from 'node:zlib';

export type Rgb = readonly [number, number, number];

export const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

export function pngChunk(type: string, data: Buffer): Buffer {
  const header = Buffer.alloc(8);
  header.writeUInt32BE(data.length, 0);
  header.write(type, 4, 'latin1');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([header.subarray(4), data])), 0);
  return Buffer.concat([header, data, crc]);
}

export function pngHeader(width: number, height: number, depth = 8, colorType = 2, interlace = 0): Buffer {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = depth;
  header[9] = colorType;
  header[12] = interlace;
  return pngChunk('IHDR', header);
}

const paeth = (left: number, up: number, upLeft: number) => {
  const estimate = left + up - upLeft;
  const toLeft = Math.abs(estimate - left),
    toUp = Math.abs(estimate - up),
    toUpLeft = Math.abs(estimate - upLeft);
  return toLeft <= toUp && toLeft <= toUpLeft ? left : toUp <= toUpLeft ? up : upLeft;
};

function filtered(raw: Buffer, rowBytes: number, rows: number, bpp: number): Buffer {
  const out = Buffer.alloc(rows * (rowBytes + 1));
  for (let y = 0; y < rows; y++) {
    const type = y % 5;
    out[y * (rowBytes + 1)] = type;
    for (let i = 0; i < rowBytes; i++) {
      const value = raw[y * rowBytes + i];
      const left = i >= bpp ? raw[y * rowBytes + i - bpp] : 0;
      const up = y > 0 ? raw[(y - 1) * rowBytes + i] : 0;
      const upLeft = y > 0 && i >= bpp ? raw[(y - 1) * rowBytes + i - bpp] : 0;
      const predictor = [0, left, up, (left + up) >> 1, paeth(left, up, upLeft)][type];
      out[y * (rowBytes + 1) + 1 + i] = (value - predictor) & 0xff;
    }
  }
  return out;
}

export type PngKind = 'grey' | 'grey16' | 'grey-alpha' | 'rgb' | 'rgb16' | 'rgba' | 'palette';

const COLOR_TYPES: Record<PngKind, { type: number; depth: number; channels: number }> = {
  grey: { type: 0, depth: 8, channels: 1 },
  grey16: { type: 0, depth: 16, channels: 1 },
  'grey-alpha': { type: 4, depth: 8, channels: 2 },
  rgb: { type: 2, depth: 8, channels: 3 },
  rgb16: { type: 2, depth: 16, channels: 3 },
  rgba: { type: 6, depth: 8, channels: 4 },
  palette: { type: 3, depth: 8, channels: 1 },
};

export interface PngOptions {
  kind?: PngKind;
  interlaced?: boolean;
  icc?: Buffer;
  srgbChunk?: boolean;
  exif?: ExifSpec;
  wideLevels?: boolean;
}

export function png(width: number, height: number, colour: (x: number, y: number) => Rgb, options: PngOptions = {}) {
  const { type, depth, channels } = COLOR_TYPES[options.kind ?? 'rgb'];
  const bytes = depth / 8;
  const palette: Rgb[] = [];
  const raw = Buffer.alloc(width * height * channels * bytes);
  let offset = 0;
  const put = (level: number) => {
    if (bytes === 2) raw.writeUInt16BE(options.wideLevels ? level : level * 257, offset);
    else raw[offset] = level;
    offset += bytes;
  };
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const [r, g, b] = colour(x, y);
      if (type === 3) {
        let index = palette.findIndex((entry) => entry[0] === r && entry[1] === g && entry[2] === b);
        if (index < 0) index = palette.push([r, g, b]) - 1;
        put(index);
      } else if (type === 0 || type === 4) {
        put(r);
        if (type === 4) put(x % 7 === 0 ? 0 : 200);
      } else {
        put(r);
        put(g);
        put(b);
        if (type === 6) put(x % 5 === 0 ? 0 : 128);
      }
    }
  }
  const rowBytes = width * channels * bytes;
  return Buffer.concat([
    PNG_SIGNATURE,
    pngHeader(width, height, depth, type, options.interlaced ? 1 : 0),
    ...(options.icc
      ? [pngChunk('iCCP', Buffer.concat([Buffer.from('profile\0\0', 'latin1'), deflateSync(options.icc)]))]
      : []),
    ...(options.srgbChunk ? [pngChunk('sRGB', Buffer.from([0]))] : []),
    ...(options.exif ? [pngChunk('eXIf', exifTiff(options.exif))] : []),
    ...(type === 3 ? [pngChunk('PLTE', Buffer.from(palette.flat()))] : []),
    pngChunk('IDAT', deflateSync(filtered(raw, rowBytes, height, Math.max(1, channels * bytes)))),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

export interface ExifSpec {
  orientation?: number;
  colorSpace?: number;
  interopIndex?: string;
}

interface Entry {
  tag: number;
  type: number;
  value: (offsets: number[]) => Buffer;
}

const short = (value: number) => () => {
  const out = Buffer.alloc(4);
  out.writeUInt16BE(value, 0);
  return out;
};

const pointer = (ifd: number) => (offsets: number[]) => {
  const out = Buffer.alloc(4);
  out.writeUInt32BE(offsets[ifd], 0);
  return out;
};

export function exifTiff({ orientation, colorSpace, interopIndex }: ExifSpec): Buffer {
  const interop: Entry[] =
    interopIndex === undefined
      ? []
      : [{ tag: 0x0001, type: 2, value: () => Buffer.from(`${interopIndex}\0`.slice(0, 4), 'latin1') }];
  const exif: Entry[] = [
    ...(colorSpace === undefined ? [] : [{ tag: 0xa001, type: 3, value: short(colorSpace) }]),
    ...(interop.length ? [{ tag: 0xa005, type: 4, value: pointer(2) }] : []),
  ];
  const ifd0: Entry[] = [
    ...(orientation === undefined ? [] : [{ tag: 0x0112, type: 3, value: short(orientation) }]),
    ...(exif.length ? [{ tag: 0x8769, type: 4, value: pointer(1) }] : []),
  ];
  const ifds = [ifd0, exif, interop];
  const offsets: number[] = [];
  let at = 8;
  for (const ifd of ifds) {
    offsets.push(at);
    at += 2 + ifd.length * 12 + 4;
  }
  const tiff = Buffer.alloc(at);
  tiff.write('MM', 0, 'latin1');
  tiff.writeUInt16BE(42, 2);
  tiff.writeUInt32BE(8, 4);
  ifds.forEach((ifd, i) => {
    tiff.writeUInt16BE(ifd.length, offsets[i]);
    ifd.forEach((entry, j) => {
      const base = offsets[i] + 2 + j * 12;
      tiff.writeUInt16BE(entry.tag, base);
      tiff.writeUInt16BE(entry.type, base + 2);
      tiff.writeUInt32BE(entry.type === 2 ? 4 : 1, base + 4);
      entry.value(offsets).copy(tiff, base + 8);
    });
  });
  return tiff;
}

function appSegment(marker: number, body: Buffer): Buffer {
  const header = Buffer.from([0xff, marker, 0, 0]);
  header.writeUInt16BE(body.length + 2, 2);
  return Buffer.concat([header, body]);
}

export function withJpegSegments(jpeg: Buffer, options: { icc?: Buffer; exif?: ExifSpec; iccChunk?: number }) {
  const segments: Buffer[] = [];
  if (options.exif) {
    segments.push(appSegment(0xe1, Buffer.concat([Buffer.from('Exif\0\0', 'latin1'), exifTiff(options.exif)])));
  }
  if (options.icc) {
    const size = options.iccChunk ?? 65519;
    const count = Math.ceil(options.icc.length / size);
    for (let index = 0; index < count; index++) {
      segments.push(
        appSegment(
          0xe2,
          Buffer.concat([
            Buffer.from('ICC_PROFILE\0', 'latin1'),
            Buffer.from([index + 1, count]),
            options.icc.subarray(index * size, (index + 1) * size),
          ]),
        ),
      );
    }
  }
  return Buffer.concat([jpeg.subarray(0, 2), ...segments, jpeg.subarray(2)]);
}

type Xyz = readonly [number, number, number];
export type Curve = { gamma: number } | { table: (x: number) => number } | { parametric: readonly number[] };

const s15 = (value: number) => {
  const out = Buffer.alloc(4);
  out.writeInt32BE(Math.round(value * 65536), 0);
  return out;
};

function tagType(type: string, body: Buffer): Buffer {
  const padded = Buffer.concat([Buffer.from(type, 'latin1'), Buffer.alloc(4), body]);
  return Buffer.concat([padded, Buffer.alloc((4 - (padded.length % 4)) % 4)]);
}

function curveTag(curve: Curve): Buffer {
  if ('parametric' in curve) {
    const head = Buffer.alloc(4);
    head.writeUInt16BE(curve.parametric.length === 5 ? 3 : 0, 0);
    return tagType('para', Buffer.concat([head, ...curve.parametric.map(s15)]));
  }
  const entries =
    'gamma' in curve
      ? [Math.round(curve.gamma * 256)]
      : Array.from({ length: 1024 }, (_, i) => Math.round(curve.table(i / 1023) * 65535));
  const body = Buffer.alloc(4 + entries.length * 2);
  body.writeUInt32BE(entries.length, 0);
  entries.forEach((entry, i) => body.writeUInt16BE(entry, 4 + i * 2));
  return tagType('curv', body);
}

function descTag(name: string, version: 2 | 4): Buffer {
  if (version === 4) {
    const text = Buffer.from(name, 'utf16le').swap16();
    const head = Buffer.alloc(20);
    head.writeUInt32BE(1, 0);
    head.writeUInt32BE(12, 4);
    head.write('enUS', 8, 'latin1');
    head.writeUInt32BE(text.length, 12);
    head.writeUInt32BE(28, 16);
    return tagType('mluc', Buffer.concat([head, text]));
  }
  const ascii = Buffer.from(`${name}\0`, 'latin1');
  const length = Buffer.alloc(4);
  length.writeUInt32BE(ascii.length, 0);
  return tagType('desc', Buffer.concat([length, ascii, Buffer.alloc(8 + 3 + 67)]));
}

export interface ProfileSpec {
  name: string;
  version: 2 | 4;
  colorants: readonly [Xyz, Xyz, Xyz];
  curve: Curve;
  colorSpace?: string;
}

export function iccProfile({ name, version, colorants, curve, colorSpace = 'RGB ' }: ProfileSpec): Buffer {
  const tags: [string, Buffer][] = [
    ['desc', descTag(name, version)],
    ['wtpt', tagType('XYZ ', Buffer.concat([0.9642, 1, 0.8249].map(s15)))],
    ...(['r', 'g', 'b'] as const).map((channel, i): [string, Buffer] => [
      `${channel}XYZ`,
      tagType('XYZ ', Buffer.concat(colorants[i].map(s15))),
    ]),
  ];
  const trc = curveTag(curve);
  const table = Buffer.alloc(4 + (tags.length + 3) * 12);
  table.writeUInt32BE(tags.length + 3, 0);
  let offset = 128 + table.length;
  const bodies: Buffer[] = [];
  tags.forEach(([signature, body], i) => {
    table.write(signature, 4 + i * 12, 'latin1');
    table.writeUInt32BE(offset, 8 + i * 12);
    table.writeUInt32BE(body.length, 12 + i * 12);
    bodies.push(body);
    offset += body.length;
  });
  ['rTRC', 'gTRC', 'bTRC'].forEach((signature, i) => {
    const at = 4 + (tags.length + i) * 12;
    table.write(signature, at, 'latin1');
    table.writeUInt32BE(offset, at + 4);
    table.writeUInt32BE(trc.length, at + 8);
  });
  bodies.push(trc);
  const header = Buffer.alloc(128);
  header.writeUInt8(version, 8);
  header.write('mntr', 12, 'latin1');
  header.write(colorSpace, 16, 'latin1');
  header.write('XYZ ', 20, 'latin1');
  header.write('acsp', 36, 'latin1');
  const profile = Buffer.concat([header, table, ...bodies]);
  profile.writeUInt32BE(profile.length, 0);
  return profile;
}

const srgbDecode = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
const SRGB_PARAMETRIC = [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045] as const;

export const PROFILES = {
  srgb: {
    name: 'sRGB IEC61966-2.1',
    version: 2,
    colorants: [
      [0.4361, 0.2225, 0.0139],
      [0.3851, 0.7169, 0.0971],
      [0.1431, 0.0606, 0.7141],
    ],
    curve: { table: srgbDecode },
  },
  displayP3: {
    name: 'Display P3',
    version: 4,
    colorants: [
      [0.5151, 0.2412, -0.0011],
      [0.2919, 0.6922, 0.0419],
      [0.1571, 0.0666, 0.7841],
    ],
    curve: { parametric: SRGB_PARAMETRIC },
  },
  adobeRgb: {
    name: 'Adobe RGB (1998)',
    version: 2,
    colorants: [
      [0.6097, 0.3111, 0.0195],
      [0.2053, 0.6257, 0.0609],
      [0.1492, 0.0632, 0.7446],
    ],
    curve: { gamma: 563 / 256 },
  },
  proPhoto: {
    name: 'ProPhoto RGB',
    version: 2,
    colorants: [
      [0.7977, 0.288, 0],
      [0.1352, 0.7119, 0],
      [0.0313, 0.0001, 0.8249],
    ],
    curve: { gamma: 1.8 },
  },
} satisfies Record<string, ProfileSpec>;
