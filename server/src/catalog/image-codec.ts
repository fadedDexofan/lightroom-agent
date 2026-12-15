import { readFile } from "node:fs/promises";
import type { PixelBox, RgbaImage } from "../export/rendered-image.js";
import { logTiming } from "../bridge/timing-log.js";
import { runWasiCommand } from "./wasi-command.js";

const CODEC = new URL("../../dist/measure-image.wasm", import.meta.url);

export const MAX_DECODE_MEGAPIXELS = 200;
const MAX_DECODE_PIXELS = MAX_DECODE_MEGAPIXELS * 1e6;

export const JPEG_QUALITY = 95;

export interface ProfileReport {
  name: string | null;
  space: "sRGB" | "Display P3" | "Adobe RGB (1998)";
  assumed: boolean;
  conversion: string | null;
}

export type Remedy = "srgb" | "srgb_jpeg_or_png" | "eight_bit";

type Refused =
  | { kind: "too_many_pixels"; width: number; height: number }
  | { kind: "out_of_memory" }
  | { kind: "unmeasurable"; reason: string; remedy?: Remedy };

interface Measured {
  width: number;
  height: number;
  profile: ProfileReport;
  grid: RgbaImage;
}

export type DecodedReference = ({ kind: "measured" } & Measured) | Refused;

export type DecodedWithNative = ({ kind: "measured_with_native"; native: RgbaImage } & Measured) | Refused;

export type EncodedCrop =
  | { fitted: true; width: number; height: number; quality: number; jpeg: Buffer }
  | { fitted: false; width: number; height: number; quality: number; bytes: number };

interface Cells {
  width: number;
  height: number;
}

export type GridSize = { edge: number } | { cells: Cells };

interface Colour {
  colourfulness: number;
  log_average_lightness: number;
}

interface GridColour extends Colour {
  cast: { a: number | null; b: number | null; pixels: number };
}

interface FullResolution extends Colour {
  near_clip_any_channel: number;
  full_clip_all_channels: number;
  crushed: number;
  gamut_clip: number;
  lightness_percentiles: { p1: number; p50: number; p99: number };
}

type ColourRequest = {
  width: number;
  boxes: PixelBox[];
  log_offset: number;
  mode:
    | { grid: { min: number; max: number; chroma: number; min_fraction: number } }
    | { native: { near_clip: number; crushed: number; chroma: number; percentile_steps: number } };
};

type Request =
  | { colour: ColourRequest }
  | {
      compose: {
        max_pixels: number;
        columns: number;
        side: number;
        cells: (Cells | null)[];
        quality: number;
        max_bytes: number;
      };
    }
  | { measure: { max_pixels: number; size: GridSize } }
  | { measure_with_native: { max_pixels: number; edge: number } }
  | { sums: { max_pixels: number; cells: Cells } }
  | {
      encode: {
        max_pixels: number;
        crops: PixelBox[] | null;
        edge: number | null;
        quality: number;
        max_bytes: number;
      };
    };

interface CropReply {
  width: number;
  height: number;
  quality: number;
  bytes: number;
}

interface MeasuredReply {
  width: number;
  height: number;
  profile: ProfileReport;
  grid_width: number;
  grid_height: number;
}

type Reply =
  | { colour: (GridColour | FullResolution)[] }
  | { measured: MeasuredReply }
  | { measured_with_native: MeasuredReply }
  | { encoded: { width: number; height: number; crops: ({ fitted: CropReply } | { too_large: CropReply })[] } }
  | {
      summed: {
        width: number;
        height: number;
        cells_width: number;
        cells_height: number;
        area: number;
        totals: number[];
      };
    }
  | { too_many_pixels: { width: number; height: number } }
  | { unmeasurable: { reason: string; remedy?: Remedy } };

type Answer =
  | DecodedReference
  | DecodedWithNative
  | { kind: "colour"; values: (GridColour | FullResolution)[] }
  | { kind: "encoded"; width: number; height: number; crops: EncodedCrop[] }
  | { kind: "summed"; sums: CellSums };

export interface CellSums {
  width: number;
  height: number;
  area: number;
  totals: readonly number[];
}

const ALLOCATION_FAILED = /^memory allocation of \d+ bytes failed/;

let compiled: Promise<WebAssembly.Module> | undefined;

function codec(): Promise<WebAssembly.Module> {
  const startedAt = Date.now();
  compiled ??= readFile(CODEC)
    .then((bytes) => WebAssembly.compile(bytes))
    .then((module) => {
      logTiming("phase=codec_compile", startedAt);
      return module;
    })
    .catch((error: unknown) => {
      compiled = undefined;
      throw error;
    });
  return compiled;
}

function answerOf(reply: Reply, body: Buffer): Answer {
  if ("too_many_pixels" in reply) return { kind: "too_many_pixels", ...reply.too_many_pixels };
  if ("unmeasurable" in reply) return { kind: "unmeasurable", ...reply.unmeasurable };
  if ("colour" in reply) return { kind: "colour", values: reply.colour };
  if ("summed" in reply) {
    const { cells_width: width, cells_height: height, area, totals } = reply.summed;
    if (totals.length !== width * height * 3) {
      throw new Error(`The image codec returned ${totals.length} sums for ${width}×${height} cells.`);
    }
    return { kind: "summed", sums: { width, height, area, totals } };
  }
  if ("encoded" in reply) {
    let at = 0;
    const crops = reply.encoded.crops.map((crop): EncodedCrop => {
      if ("too_large" in crop) return { fitted: false, ...crop.too_large };
      const { bytes, ...size } = crop.fitted;
      const jpeg = body.subarray(at, at + bytes);
      at += bytes;
      return { fitted: true, ...size, jpeg };
    });
    if (at !== body.length) throw new Error(`The image codec returned ${body.length} bytes for ${at} bytes of JPEG.`);
    return { kind: "encoded", width: reply.encoded.width, height: reply.encoded.height, crops };
  }
  const withNative = "measured_with_native" in reply;
  const {
    width,
    height,
    profile,
    grid_width: gridWidth,
    grid_height: gridHeight,
  } = withNative ? reply.measured_with_native : reply.measured;
  const gridBytes = gridWidth * gridHeight * 4;
  const nativeBytes = withNative ? width * height * 4 : 0;
  if (body.length !== gridBytes + nativeBytes) {
    const native = withNative ? ` and ${width}×${height} pixels` : "";
    throw new Error(`The image codec returned ${body.length} bytes for a ${gridWidth}×${gridHeight} grid${native}.`);
  }
  const image = (from: number, imageWidth: number, imageHeight: number, bytes: number): RgbaImage => ({
    width: imageWidth,
    height: imageHeight,
    data: new Uint8Array(body.buffer, body.byteOffset + from, bytes),
  });
  const grid = image(0, gridWidth, gridHeight, gridBytes);
  return withNative
    ? {
        kind: "measured_with_native",
        width,
        height,
        profile,
        grid,
        native: image(gridBytes, width, height, nativeBytes),
      }
    : { kind: "measured", width, height, profile, grid };
}

async function run<K extends Exclude<Answer["kind"], Refused["kind"]>>(
  request: Request,
  file: Uint8Array,
  kind: K,
): Promise<Extract<Answer, { kind: K }> | Refused> {
  const module = await codec();
  let outcome;
  const startedAt = Date.now();
  try {
    outcome = runWasiCommand(module, ["measure-image", JSON.stringify(request), String(file.length)], file);
  } catch (error) {
    if (error instanceof Error && ALLOCATION_FAILED.test(error.message)) return { kind: "out_of_memory" };
    throw error;
  } finally {
    logTiming(`phase=codec_${Object.keys(request)[0]} bytes=${file.length}`, startedAt);
  }
  const { code, stdout, stderr } = outcome;
  const end = stdout.indexOf(0x0a);
  if (code !== 0 || end < 0) throw new Error(stderr.trim() || `The image codec exited with status ${code}.`);
  const answer = answerOf(JSON.parse(stdout.toString("utf8", 0, end)) as Reply, stdout.subarray(end + 1));
  if (answer.kind === "too_many_pixels" || answer.kind === "out_of_memory" || answer.kind === "unmeasurable")
    return answer;
  if (answer.kind !== kind) throw new Error(`The image codec returned ${answer.kind} instead of ${kind}.`);
  return answer as Extract<Answer, { kind: K }>;
}

export async function decodeReference(file: Uint8Array, maxPixels: number, size: GridSize): Promise<DecodedReference> {
  return run({ measure: { max_pixels: maxPixels, size } }, file, "measured");
}

export async function decodeWithNative(file: Uint8Array, maxPixels: number, edge: number): Promise<DecodedWithNative> {
  return run({ measure_with_native: { max_pixels: maxPixels, edge } }, file, "measured_with_native");
}

function refusalOf(answer: Refused): Error {
  if (answer.kind === "unmeasurable") return new Error(answer.reason);
  if (answer.kind === "out_of_memory")
    return new Error("Decoding this image needs more memory than the server's image codec may use.");
  const { width, height } = answer;
  return new Error(
    `The image is ${width}×${height} (${((width * height) / 1e6).toFixed(1)} megapixels); the server decodes images up to ${MAX_DECODE_MEGAPIXELS} megapixels.`,
  );
}

export async function decodedGrid(
  file: Uint8Array,
  size: GridSize,
): Promise<{ width: number; height: number; grid: RgbaImage }> {
  const answer = await decodeReference(file, MAX_DECODE_PIXELS, size);
  if (answer.kind !== "measured") throw refusalOf(answer);
  return answer;
}

export async function decodedCellSums(file: Uint8Array, cells: Cells): Promise<CellSums> {
  const answer = await run({ sums: { max_pixels: MAX_DECODE_PIXELS, cells } }, file, "summed");
  if (answer.kind !== "summed") throw refusalOf(answer);
  return answer.sums;
}

export async function colourMeasures(data: Uint8Array, colour: ColourRequest) {
  const answer = await run({ colour }, data, "colour");
  if (answer.kind !== "colour") throw refusalOf(answer);
  return answer.values;
}

export async function decodedSize(file: Uint8Array): Promise<{ width: number; height: number }> {
  const { width, height } = await decodedGrid(file, { cells: { width: 1, height: 1 } });
  return { width, height };
}

export async function encodedCrops(
  file: Uint8Array,
  { crops, edge, maxBytes }: { crops?: PixelBox[]; edge?: number; maxBytes: number },
): Promise<{ width: number; height: number; crops: EncodedCrop[] }> {
  const answer = await run(
    {
      encode: {
        max_pixels: MAX_DECODE_PIXELS,
        crops: crops ?? null,
        edge: edge ?? null,
        quality: JPEG_QUALITY,
        max_bytes: maxBytes,
      },
    },
    file,
    "encoded",
  );
  if (answer.kind !== "encoded") throw refusalOf(answer);
  return answer;
}

export async function composeSheet(
  columns: number,
  side: number,
  grids: readonly (RgbaImage | null)[],
  maxBytes: number,
): Promise<EncodedCrop> {
  const cells = grids.map((grid) => grid && { width: grid.width, height: grid.height });
  const answer = await run(
    { compose: { max_pixels: MAX_DECODE_PIXELS, columns, side, cells, quality: JPEG_QUALITY, max_bytes: maxBytes } },
    Buffer.concat(grids.flatMap((grid) => (grid ? [grid.data] : []))),
    "encoded",
  );
  if (answer.kind !== "encoded") throw refusalOf(answer);
  return answer.crops[0];
}
