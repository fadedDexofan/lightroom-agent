import jpeg from "jpeg-js";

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
const DOUBLE_ZERO = -0;
const FALLING_QUALITIES = [90, 80, 70, 60, 50, 40, 30];

export const JPEG_DECODE_BUDGET_MIB = 2048;

export interface JpegFrame {
  width: number;
  height: number;
  sampling: readonly { h: number; v: number }[];
}

export function jpegDecodeBytes({ width, height, sampling }: JpegFrame): number {
  const maxH = Math.max(1, ...sampling.map(({ h }) => h)),
    maxV = Math.max(1, ...sampling.map(({ v }) => v));
  const mcusPerLine = Math.ceil(width / 8 / maxH),
    mcusPerColumn = Math.ceil(height / 8 / maxV);
  const perComponent = sampling.reduce((total, { h, v }) => {
    const coefficients = mcusPerColumn * v * mcusPerLine * h * 256;
    const blocksPerLine = Math.ceil((Math.ceil(width / 8) * h) / maxH),
      blocksPerColumn = Math.ceil((Math.ceil(height / 8) * v) / maxV);
    return total + coefficients + blocksPerLine * 8 * blocksPerColumn * 8;
  }, 0);
  return perComponent + width * height * sampling.length + width * height * 4;
}

export function decodeJpeg(encoded: Buffer): RgbaImage {
  return jpeg.decode(encoded, {
    useTArray: true,
    formatAsRGBA: true,
    maxResolutionInMP: 200,
    maxMemoryUsageInMB: JPEG_DECODE_BUDGET_MIB,
  });
}

export function encodeWithin(image: RgbaImage, maxBytes: number): Buffer | undefined {
  for (const quality of FALLING_QUALITIES) {
    const encoded = jpeg.encode(image, quality).data;
    if (encoded.length <= maxBytes) return encoded;
  }
  return undefined;
}

interface CellSpans {
  first: Int32Array;
  offset: Int32Array;
  weight: Float64Array;
}

function cellSpans(size: number, cells: number): CellSpans {
  const first = new Int32Array(cells);
  const offset = new Int32Array(cells + 1);
  const weights: number[] = [];
  for (let cell = 0; cell < cells; cell++) {
    const low = cell * size,
      high = (cell + 1) * size;
    first[cell] = Math.floor(low / cells);
    offset[cell] = weights.length;
    for (let source = first[cell]; source < Math.ceil(high / cells); source++) {
      weights.push(Math.min((source + 1) * cells, high) - Math.max(source * cells, low));
    }
  }
  offset[cells] = weights.length;
  return { first, offset, weight: Float64Array.from(weights) };
}

function roundedHalfUp(total: number, divisor: number): number {
  const numerator = 2 * total + divisor,
    denominator = 2 * divisor;
  let quotient = Math.floor(numerator / denominator);
  if (quotient * denominator > numerator) quotient--;
  else if ((quotient + 1) * denominator <= numerator) quotient++;
  return quotient;
}

export function areaAverage(
  width: number,
  height: number,
  targetWidth: number,
  targetHeight: number,
  valueAt: (pixel: number) => number,
): Float64Array {
  const columns = cellSpans(width, targetWidth),
    rows = cellSpans(height, targetHeight);
  const area = width * height;
  const averages = new Float64Array(targetWidth * targetHeight);
  for (let y = 0; y < targetHeight; y++) {
    for (let x = 0; x < targetWidth; x++) {
      let total = 0;
      for (let row = rows.offset[y], sy = rows.first[y]; row < rows.offset[y + 1]; row++, sy++) {
        const base = sy * width,
          wy = rows.weight[row];
        for (let column = columns.offset[x], sx = columns.first[x]; column < columns.offset[x + 1]; column++, sx++) {
          total += valueAt(base + sx) * columns.weight[column] * wy;
        }
      }
      averages[y * targetWidth + x] = total / area;
    }
  }
  return averages;
}

function storedPixelOf(width: number, height: number, orientation: number): (x: number, y: number) => number {
  const lastX = width - 1,
    lastY = height - 1;
  const from: Record<number, (x: number, y: number) => number> = {
    2: (x, y) => y * width + lastX - x,
    3: (x, y) => (lastY - y) * width + lastX - x,
    4: (x, y) => (lastY - y) * width + x,
    5: (x, y) => x * width + y,
    6: (x, y) => (lastY - x) * width + y,
    7: (x, y) => (lastY - x) * width + lastX - y,
    8: (x, y) => x * width + lastX - y,
  };
  return from[orientation] ?? ((x, y) => y * width + x);
}

export function scaleToEdge(image: RgbaImage, edge: number, orientation = 1): RgbaImage {
  const turned = orientation >= 5;
  const sourceWidth = turned ? image.height : image.width,
    sourceHeight = turned ? image.width : image.height;
  const scale = edge / Math.max(sourceWidth, sourceHeight);
  const width = Math.max(1, Math.round(sourceWidth * scale));
  const height = Math.max(1, Math.round(sourceHeight * scale));
  const stored = storedPixelOf(image.width, image.height, orientation);
  const columns = cellSpans(sourceWidth, width),
    rows = cellSpans(sourceHeight, height);
  const area = sourceWidth * sourceHeight;
  const source = image.data;
  const data = new Uint8Array(width * height * 4);
  const totals = new Float64Array(width * 3);
  for (let y = 0; y < height; y++) {
    totals.fill(0);
    for (let row = rows.offset[y], sy = rows.first[y]; row < rows.offset[y + 1]; row++, sy++) {
      const wy = rows.weight[row];
      for (let x = 0; x < width; x++) {
        let red = DOUBLE_ZERO,
          green = DOUBLE_ZERO,
          blue = DOUBLE_ZERO;
        for (let column = columns.offset[x], sx = columns.first[x]; column < columns.offset[x + 1]; column++, sx++) {
          const at = stored(sx, sy) * 4,
            wx = columns.weight[column];
          red += source[at] * wx;
          green += source[at + 1] * wx;
          blue += source[at + 2] * wx;
        }
        totals[x * 3] += red * wy;
        totals[x * 3 + 1] += green * wy;
        totals[x * 3 + 2] += blue * wy;
      }
    }
    for (let x = 0; x < width; x++) {
      const out = (y * width + x) * 4;
      data[out] = roundedHalfUp(totals[x * 3], area);
      data[out + 1] = roundedHalfUp(totals[x * 3 + 1], area);
      data[out + 2] = roundedHalfUp(totals[x * 3 + 2], area);
      data[out + 3] = 255;
    }
  }
  return { width, height, data };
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

export function cutPixels(image: RgbaImage, box: PixelBox): Buffer {
  const data = Buffer.alloc(box.width * box.height * 4);
  for (let y = 0; y < box.height; y++) {
    const start = ((box.y + y) * image.width + box.x) * 4;
    data.set(image.data.subarray(start, start + box.width * 4), y * box.width * 4);
  }
  return data;
}
