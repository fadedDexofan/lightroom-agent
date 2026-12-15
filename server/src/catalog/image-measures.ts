import { type NormalizedRegion, type PixelBox, pixelBox, type RgbaImage } from "../export/rendered-image.js";
import { colourMeasures } from "./image-codec.js";

export const MEASURE_EDGE = 512;
export const CAST_LIGHTNESS = { min: 20, max: 90 } as const;
export const CAST_CHROMA_BOUND = 10;
export const CAST_MIN_FRACTION = 0.01;
export const MAX_REGIONS = 8;
export const LOG_AVERAGE_OFFSET = 0.0001;
export const LIGHTNESS_PERCENTILE_STEPS = 10;

export interface NamedRegion extends NormalizedRegion {
  name: string;
}

export const BINS = 64;
export const SHADOW_LUMA = 1;
export const HIGHLIGHT_LUMA = 254;
const CHANNELS = ["red", "green", "blue"] as const;
const LUMA = [0.2126, 0.7152, 0.0722] as const;
const rounded = (value: number) => Math.round(value * 1e6) / 1e6;

export const luma = (data: ArrayLike<number>, offset: number) =>
  LUMA[0] * data[offset] + LUMA[1] * data[offset + 1] + LUMA[2] * data[offset + 2];

function histograms(image: RgbaImage, box: PixelBox) {
  const { data } = image;
  const pixels = box.width * box.height;
  const histogram = Array<number>(BINS).fill(0);
  const channels = CHANNELS.map(() => ({ histogram: Array<number>(BINS).fill(0), at0: 0, at255: 0 }));
  let shadows = 0,
    highlights = 0,
    lumaSum = 0;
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
    }
  }
  const fraction = (count: number) => rounded(count / pixels);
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
  };
}

export const NEAR_CLIP_LEVEL = 250;
export const CRUSHED_LEVEL = 3;
export const GAMUT_CHROMA = 50;

function boxesOf({ width, height }: RgbaImage, regions: readonly NormalizedRegion[]) {
  return [{ x: 0, y: 0, width, height }, ...regions.map((region) => pixelBox(region, width, height))];
}

export async function measures(image: RgbaImage, regions: readonly NormalizedRegion[] = []) {
  const boxes = boxesOf(image, regions);
  const values = await colourMeasures(image.data, {
    width: image.width,
    boxes,
    log_offset: LOG_AVERAGE_OFFSET,
    mode: { grid: { ...CAST_LIGHTNESS, chroma: CAST_CHROMA_BOUND, min_fraction: CAST_MIN_FRACTION } },
  });
  return values.map((value, index) => {
    if (!("cast" in value)) throw new Error("The image codec omitted the grid cast.");
    return { ...histograms(image, boxes[index]), ...value };
  });
}

export async function fullResolutionMeasures(image: RgbaImage, regions: readonly NormalizedRegion[] = []) {
  const values = await colourMeasures(image.data, {
    width: image.width,
    boxes: boxesOf(image, regions),
    log_offset: LOG_AVERAGE_OFFSET,
    mode: {
      native: {
        near_clip: NEAR_CLIP_LEVEL,
        crushed: CRUSHED_LEVEL,
        chroma: GAMUT_CHROMA,
        percentile_steps: LIGHTNESS_PERCENTILE_STEPS,
      },
    },
  });
  return values.map((value) => {
    if (!("lightness_percentiles" in value))
      throw new Error("The image codec omitted the native lightness percentiles.");
    return value;
  });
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
