import { type NormalizedRegion, type PixelBox, pixelBox, type RgbaImage } from "../export/rendered-image.js";

export const MEASURE_EDGE = 512;
export const CAST_LIGHTNESS = { min: 20, max: 90 } as const;
export const CAST_CHROMA_BOUND = 10;
export const CAST_MIN_FRACTION = 0.01;
export const MAX_REGIONS = 8;

export interface NamedRegion extends NormalizedRegion {
  name: string;
}

const BINS = 64;
const SHADOW_LUMA = 1;
const HIGHLIGHT_LUMA = 254;
const CHANNELS = ["red", "green", "blue"] as const;
const D65 = { x: 0.95047, z: 1.08883 } as const;

const rounded = (value: number) => Math.round(value * 1e6) / 1e6;

const SRGB_TO_XYZ = [
  [0.4124, 0.3576, 0.1805],
  [0.2126, 0.7152, 0.0722],
  [0.0193, 0.1192, 0.9505],
] as const;
const [, LUMA] = SRGB_TO_XYZ;

const LINEAR = Float64Array.from({ length: 256 }, (_, level) => {
  const value = level / 255;
  return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
});

const labCurve = (t: number) => (t > (6 / 29) ** 3 ? Math.cbrt(t) : t / (3 * (6 / 29) ** 2) + 4 / 29);

const weighted = ([wr, wg, wb]: readonly number[], red: number, green: number, blue: number) =>
  wr * red + wg * green + wb * blue;

function lab(red: number, green: number, blue: number): [number, number, number] {
  const r = LINEAR[red],
    g = LINEAR[green],
    b = LINEAR[blue];
  const fx = labCurve(weighted(SRGB_TO_XYZ[0], r, g, b) / D65.x);
  const fy = labCurve(weighted(SRGB_TO_XYZ[1], r, g, b));
  const fz = labCurve(weighted(SRGB_TO_XYZ[2], r, g, b) / D65.z);
  return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)];
}

export const luma = (data: ArrayLike<number>, offset: number) =>
  weighted(LUMA, data[offset], data[offset + 1], data[offset + 2]);

export function measures(image: RgbaImage, box: PixelBox = { x: 0, y: 0, width: image.width, height: image.height }) {
  const { data } = image;
  const pixels = box.width * box.height;
  const histogram = Array<number>(BINS).fill(0);
  const channels = CHANNELS.map(() => ({ histogram: Array<number>(BINS).fill(0), at0: 0, at255: 0 }));
  let shadows = 0,
    highlights = 0,
    lumaSum = 0,
    neutral = 0,
    aSum = 0,
    bSum = 0;
  for (let y = box.y; y < box.y + box.height; y++) {
    for (let x = box.x; x < box.x + box.width; x++) {
      const offset = (y * image.width + x) * 4;
      const value = luma(data, offset);
      histogram[(value / 4) | 0]++;
      if (value <= SHADOW_LUMA) shadows++;
      if (value >= HIGHLIGHT_LUMA) highlights++;
      lumaSum += value;
      channels.forEach((channel, index) => {
        const level = data[offset + index];
        channel.histogram[level >> 2]++;
        if (level === 0) channel.at0++;
        if (level === 255) channel.at255++;
      });
      const [lightness, a, b] = lab(data[offset], data[offset + 1], data[offset + 2]);
      if (lightness >= CAST_LIGHTNESS.min && lightness <= CAST_LIGHTNESS.max && Math.hypot(a, b) < CAST_CHROMA_BOUND) {
        neutral++;
        aSum += a;
        bSum += b;
      }
    }
  }
  const fraction = (count: number) => rounded(count / pixels);
  const neutralShare = fraction(neutral);
  return {
    histogram: histogram.map(fraction),
    mean_luminance: rounded(lumaSum / pixels),
    shadow_fraction: fraction(shadows),
    highlight_fraction: fraction(highlights),
    channels: Object.fromEntries(
      CHANNELS.map((name, index) => [
        name,
        {
          histogram: channels[index].histogram.map(fraction),
          fraction_at_0: fraction(channels[index].at0),
          fraction_at_255: fraction(channels[index].at255),
        },
      ]),
    ) as Record<(typeof CHANNELS)[number], { histogram: number[]; fraction_at_0: number; fraction_at_255: number }>,
    cast:
      neutralShare >= CAST_MIN_FRACTION
        ? { a: rounded(aSum / neutral), b: rounded(bSum / neutral), pixels: neutralShare }
        : { a: null, b: null, pixels: neutralShare },
  };
}

export const NEAR_CLIP_LEVEL = 250;
export const CRUSHED_LEVEL = 3;
export const GAMUT_CHROMA = 50;
const LIGHTNESS_STEPS = 10;
const PERCENTILES = { p1: 1, p50: 50, p99: 99 } as const;

export function fullResolutionMeasures(
  image: RgbaImage,
  box: PixelBox = { x: 0, y: 0, width: image.width, height: image.height },
) {
  const { data } = image;
  const pixels = box.width * box.height;
  const lightness = new Uint32Array(100 * LIGHTNESS_STEPS + 1);
  let nearClip = 0,
    fullClip = 0,
    crushed = 0,
    gamutClip = 0;
  for (let y = box.y; y < box.y + box.height; y++) {
    for (let x = box.x; x < box.x + box.width; x++) {
      const offset = (y * image.width + x) * 4;
      const red = data[offset],
        green = data[offset + 1],
        blue = data[offset + 2];
      const high = Math.max(red, green, blue),
        low = Math.min(red, green, blue);
      const [l, a, b] = lab(red, green, blue);
      lightness[Math.round(l * LIGHTNESS_STEPS)]++;
      if (high >= NEAR_CLIP_LEVEL) nearClip++;
      if (low === 255) fullClip++;
      if (high <= CRUSHED_LEVEL) crushed++;
      if ((high === 255 || low === 0) && Math.hypot(a, b) > GAMUT_CHROMA) gamutClip++;
    }
  }
  const percentile = (percent: number) => {
    let count = 0;
    const bin = lightness.findIndex((inBin) => (count += inBin) * 100 >= percent * pixels);
    return bin / LIGHTNESS_STEPS;
  };
  const fraction = (count: number) => rounded(count / pixels);
  return {
    near_clip_any_channel: fraction(nearClip),
    full_clip_all_channels: fraction(fullClip),
    crushed: fraction(crushed),
    gamut_clip: fraction(gamutClip),
    lightness_percentiles: {
      p1: percentile(PERCENTILES.p1),
      p50: percentile(PERCENTILES.p50),
      p99: percentile(PERCENTILES.p99),
    },
  };
}

export function regionMeasures(image: RgbaImage, regions: readonly NamedRegion[]) {
  return regions.map(({ name, ...region }) => ({
    name,
    ...measures(image, pixelBox(region, image.width, image.height)),
  }));
}

export function sharpness({ width, height, data }: RgbaImage): number {
  let laplacianSum = 0,
    squares = 0,
    count = 0;
  const at = (x: number, y: number) => luma(data, (y * width + x) * 4);
  for (let y = 1; y < height - 1; y++) {
    for (let x = 1; x < width - 1; x++) {
      const value = at(x - 1, y) + at(x + 1, y) + at(x, y - 1) + at(x, y + 1) - 4 * at(x, y);
      laplacianSum += value;
      squares += value * value;
      count++;
    }
  }
  return count ? rounded(Math.max(0, squares / count - (laplacianSum / count) ** 2)) : 0;
}
