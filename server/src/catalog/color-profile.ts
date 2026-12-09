import { createHash } from "node:crypto";

type Matrix = readonly [readonly number[], readonly number[], readonly number[]];
type Chromaticity = readonly [number, number];

interface RgbSpace {
  name: "sRGB" | "Display P3" | "Adobe RGB (1998)";
  primaries: readonly [Chromaticity, Chromaticity, Chromaticity];
  decode: (encoded: number) => number;
}

export interface ProfileReport {
  name: string | null;
  space: RgbSpace["name"];
  assumed: boolean;
  conversion: string | null;
}

export class UnmeasurableProfile extends Error {}

const D65: Chromaticity = [0.3127, 0.329];
const D50: Chromaticity = [0.3457, 0.3585];
const COLORANT_TOLERANCE = 0.003;
const CURVE_TOLERANCE = 0.004;
const CURVE_SAMPLES = [0.02, 0.05, 0.1, 0.25, 0.5, 0.75, 1];
const ENCODE_STEPS = 65535;
const PUBLISHED_SRGB_PROFILE_IDS = new Set(["34562abf994ccd066d2c5721d0d68c5d"]);
const EXIF_ADOBE_RGB = "Adobe RGB (1998) by EXIF (ColorSpace uncalibrated, InteropIndex R03)";

const srgbDecode = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
const srgbEncode = (v: number) => (v <= 0.0031308 ? v * 12.92 : 1.055 * v ** (1 / 2.4) - 0.055);

const SRGB: RgbSpace = {
  name: "sRGB",
  primaries: [
    [0.64, 0.33],
    [0.3, 0.6],
    [0.15, 0.06],
  ],
  decode: srgbDecode,
};
const RECOGNISED: readonly RgbSpace[] = [
  SRGB,
  {
    name: "Display P3",
    primaries: [
      [0.68, 0.32],
      [0.265, 0.69],
      [0.15, 0.06],
    ],
    decode: srgbDecode,
  },
  {
    name: "Adobe RGB (1998)",
    primaries: [
      [0.64, 0.33],
      [0.21, 0.71],
      [0.15, 0.06],
    ],
    decode: (v) => v ** (563 / 256),
  },
];

const BRADFORD: Matrix = [
  [0.8951, 0.2664, -0.1614],
  [-0.7502, 1.7135, 0.0367],
  [0.0389, -0.0685, 1.0296],
];

const xyzOf = ([x, y]: Chromaticity) => [x / y, 1, (1 - x - y) / y];

function multiply(a: Matrix, b: Matrix): Matrix {
  return a.map((row) =>
    b[0].map((_, j) => row.reduce((sum, value, k) => sum + value * b[k][j], 0)),
  ) as unknown as Matrix;
}

const applied = (m: Matrix, v: readonly number[]) => m.map((row) => row[0] * v[0] + row[1] * v[1] + row[2] * v[2]);

function inverse(m: Matrix): Matrix {
  const [[a, b, c], [d, e, f], [g, h, i]] = m;
  const det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
  return [
    [(e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det],
    [(f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det],
    [(d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det],
  ];
}

const diagonal = (v: readonly number[]): Matrix => [
  [v[0], 0, 0],
  [0, v[1], 0],
  [0, 0, v[2]],
];

function toXyz({ primaries }: RgbSpace): Matrix {
  const columns = primaries.map(xyzOf);
  const m: Matrix = [0, 1, 2].map((row) => columns.map((column) => column[row])) as unknown as Matrix;
  return multiply(m, diagonal(applied(inverse(m), xyzOf(D65))));
}

function colorantsD50(space: RgbSpace): Matrix {
  const cone = (white: Chromaticity) => applied(BRADFORD, xyzOf(white));
  const [to, from] = [cone(D50), cone(D65)];
  const adapt = multiply(inverse(BRADFORD), multiply(diagonal(to.map((v, i) => v / from[i])), BRADFORD));
  return multiply(adapt, toXyz(space));
}

const ascii = (bytes: Buffer, start: number, length: number) => bytes.toString("latin1", start, start + length);
const s15Fixed16 = (bytes: Buffer, at: number) => bytes.readInt32BE(at) / 65536;

interface Tag {
  type: string;
  body: Buffer;
}

function tagsOf(profile: Buffer): Map<string, Tag> {
  const tags = new Map<string, Tag>();
  if (profile.length < 132) return tags;
  const count = profile.readUInt32BE(128);
  for (let i = 0; i < count && 144 + i * 12 <= profile.length; i++) {
    const at = 132 + i * 12;
    const offset = profile.readUInt32BE(at + 4),
      size = profile.readUInt32BE(at + 8);
    if (offset + size > profile.length || size < 8) continue;
    const body = profile.subarray(offset, offset + size);
    tags.set(ascii(profile, at, 4), { type: ascii(body, 0, 4), body });
  }
  return tags;
}

function descriptionOf(tag: Tag | undefined): string | null {
  if (!tag) return null;
  const { type, body } = tag;
  if (type === "desc" && body.length >= 12) {
    const length = Math.min(body.readUInt32BE(8), body.length - 12);
    return (
      body
        .toString("latin1", 12, 12 + length)
        .replace(/\0.*$/s, "")
        .trim() || null
    );
  }
  if (type === "mluc" && body.length >= 28 && body.readUInt32BE(8) > 0) {
    const length = body.readUInt32BE(20),
      offset = body.readUInt32BE(24);
    if (offset + length > body.length) return null;
    return (
      Buffer.from(body.subarray(offset, offset + length))
        .swap16()
        .toString("utf16le")
        .replace(/\0+$/, "")
        .trim() || null
    );
  }
  return null;
}

function curveOf(tag: Tag | undefined): ((x: number) => number) | undefined {
  if (!tag) return undefined;
  const { type, body } = tag;
  if (type === "curv" && body.length >= 12) {
    const count = body.readUInt32BE(8);
    if (body.length < 12 + count * 2) return undefined;
    if (count === 0) return (x) => x;
    if (count === 1) {
      const gamma = body.readUInt16BE(12) / 256;
      return (x) => x ** gamma;
    }
    const entry = (i: number) => body.readUInt16BE(12 + i * 2) / 65535;
    return (x) => {
      const position = x * (count - 1);
      const low = Math.floor(position),
        high = Math.min(count - 1, low + 1);
      return entry(low) + (entry(high) - entry(low)) * (position - low);
    };
  }
  if (type === "para" && body.length >= 16) {
    const kind = body.readUInt16BE(8);
    const parameterCount = [1, 3, 4, 5, 7][kind];
    if (parameterCount === undefined || body.length < 12 + parameterCount * 4) return undefined;
    const [g, a = 1, b = 0, c = 0, d = 0, e = 0, f = 0] = Array.from({ length: parameterCount }, (_, i) =>
      s15Fixed16(body, 12 + i * 4),
    );
    const power = (x: number) => (a * x + b > 0 ? (a * x + b) ** g : 0);
    switch (kind) {
      case 0:
        return (x) => x ** g;
      case 1:
        return (x) => (x >= -b / a ? power(x) : 0);
      case 2:
        return (x) => (x >= -b / a ? power(x) + c : c);
      case 3:
        return (x) => (x >= d ? power(x) : c * x);
      default:
        return (x) => (x >= d ? power(x) + e : c * x + f);
    }
  }
  return undefined;
}

function xyzTag(tag: Tag | undefined): number[] | undefined {
  if (!tag || tag.type !== "XYZ " || tag.body.length < 20) return undefined;
  return [8, 12, 16].map((at) => s15Fixed16(tag.body, at));
}

function profileId(profile: Buffer): string {
  const size = profile.readUInt32BE(0);
  const bytes = Buffer.from(profile.subarray(0, size >= 128 && size <= profile.length ? size : profile.length));
  bytes.fill(0, 44, 48);
  bytes.fill(0, 64, 68);
  bytes.fill(0, 84, 100);
  return createHash("md5").update(bytes).digest("hex");
}

function recognised(profile: Buffer, tags: Map<string, Tag>): RgbSpace | undefined {
  if (profile.length < 128) return undefined;
  if (PUBLISHED_SRGB_PROFILE_IDS.has(profileId(profile))) return SRGB;
  if (ascii(profile, 16, 4) !== "RGB " || ascii(profile, 20, 4) !== "XYZ ") return undefined;
  const colorants = ["rXYZ", "gXYZ", "bXYZ"].map((signature) => xyzTag(tags.get(signature)));
  const curves = ["rTRC", "gTRC", "bTRC"].map((signature) => curveOf(tags.get(signature)));
  if (colorants.some((c) => c === undefined) || curves.some((c) => c === undefined)) return undefined;
  return RECOGNISED.find((space) => {
    const expected = colorantsD50(space);
    const colorantsMatch = colorants.every((column, j) =>
      column!.every((value, i) => Math.abs(value - expected[i][j]) <= COLORANT_TOLERANCE),
    );
    return (
      colorantsMatch &&
      curves.every((curve) => CURVE_SAMPLES.every((x) => Math.abs(curve!(x) - space.decode(x)) <= CURVE_TOLERANCE))
    );
  });
}

export interface ColourSource {
  icc?: Buffer;
  srgbChunk?: boolean;
  exifAdobeRgb?: boolean;
}

export interface Reading {
  space: RgbSpace;
  report: ProfileReport;
}

const conversionOf = (space: RgbSpace) =>
  space === SRGB ? null : `${space.name} to sRGB by the standard primaries and curves; out-of-gamut values clipped`;

export function readProfile({ icc, srgbChunk, exifAdobeRgb }: ColourSource): Reading {
  if (icc) {
    const tags = tagsOf(icc);
    const name = descriptionOf(tags.get("desc"));
    const space = recognised(icc, tags);
    if (!space) {
      throw new UnmeasurableProfile(
        `The image carries the colour profile ${name ? `"${name}"` : "of an unnamed ICC profile"}, which is neither sRGB, Display P3 nor Adobe RGB (1998); export the reference as sRGB and measure that file.`,
      );
    }
    return {
      space,
      report: {
        name: name ?? space.name,
        space: space.name,
        assumed: false,
        conversion: conversionOf(space),
      },
    };
  }
  if (srgbChunk) return { space: SRGB, report: { name: "sRGB", space: "sRGB", assumed: false, conversion: null } };
  if (exifAdobeRgb) {
    const adobe = RECOGNISED.find((space) => space.name === "Adobe RGB (1998)")!;
    return {
      space: adobe,
      report: { name: EXIF_ADOBE_RGB, space: adobe.name, assumed: false, conversion: conversionOf(adobe) },
    };
  }
  return { space: SRGB, report: { name: null, space: "sRGB", assumed: true, conversion: null } };
}

export type ToSrgb = (red: number, green: number, blue: number, out: Uint8Array, at: number) => void;

export function toSrgb(space: RgbSpace, maxLevel: number): ToSrgb {
  if (space === SRGB) {
    const scale = 255 / maxLevel;
    return (red, green, blue, out, at) => {
      out[at] = Math.round(red * scale);
      out[at + 1] = Math.round(green * scale);
      out[at + 2] = Math.round(blue * scale);
    };
  }
  const [m0, m1, m2] = multiply(inverse(toXyz(SRGB)), toXyz(space));
  const linear = Float64Array.from({ length: maxLevel + 1 }, (_, level) => space.decode(level / maxLevel));
  const encoded = Uint8Array.from({ length: ENCODE_STEPS + 1 }, (_, step) =>
    Math.round(255 * srgbEncode(step / ENCODE_STEPS)),
  );
  const clip = (v: number) => encoded[Math.round(Math.min(1, Math.max(0, v)) * ENCODE_STEPS)];
  return (red, green, blue, out, at) => {
    const r = linear[red],
      g = linear[green],
      b = linear[blue];
    out[at] = clip(m0[0] * r + m0[1] * g + m0[2] * b);
    out[at + 1] = clip(m1[0] * r + m1[1] * g + m1[2] * b);
    out[at + 2] = clip(m2[0] * r + m2[1] * g + m2[2] * b);
  };
}
