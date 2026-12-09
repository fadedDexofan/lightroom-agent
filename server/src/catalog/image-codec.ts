import { readFile } from "node:fs/promises";
import type { PixelBox, RgbaImage } from "../export/rendered-image.js";
import { logTiming } from "../bridge/timing-log.js";
import { runWasiCommand } from "./wasi-command.js";

const CODEC = new URL("../../dist/measure-image.wasm", import.meta.url);

export const MAX_DECODE_MEGAPIXELS = 200;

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

export type DecodedReference =
  | { kind: "measured"; width: number; height: number; profile: ProfileReport; grid: RgbaImage }
  | Refused;

export type EncodedCrop =
  | { fitted: true; width: number; height: number; quality: number; jpeg: Buffer }
  | { fitted: false; width: number; height: number; quality: number; bytes: number };

interface Cells {
  width: number;
  height: number;
}

type GridSize = { edge: number } | { cells: Cells };

type Request =
  | { measure: { max_pixels: number; size: GridSize } }
  | { sums: { max_pixels: number; cells: Cells } }
  | {
      encode: {
        max_pixels: number;
        crops: PixelBox[] | null;
        edge: number | null;
        quality: number;
        max_bytes: number | null;
      };
    };

interface CropReply {
  width: number;
  height: number;
  quality: number;
  bytes: number;
}

type Reply =
  | { measured: { width: number; height: number; profile: ProfileReport; grid_width: number; grid_height: number } }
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
  | "out_of_memory"
  | { unmeasurable: { reason: string; remedy?: Remedy } };

type Answer =
  | { kind: "measured"; width: number; height: number; profile: ProfileReport; grid: RgbaImage }
  | { kind: "encoded"; width: number; height: number; crops: EncodedCrop[] }
  | { kind: "summed"; sums: CellSums }
  | Refused;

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
  if (reply === "out_of_memory") return { kind: "out_of_memory" };
  if ("too_many_pixels" in reply) return { kind: "too_many_pixels", ...reply.too_many_pixels };
  if ("unmeasurable" in reply) return { kind: "unmeasurable", ...reply.unmeasurable };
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
  const { width, height, profile, grid_width: gridWidth, grid_height: gridHeight } = reply.measured;
  const data = new Uint8Array(body.buffer, body.byteOffset, body.length);
  if (data.length !== gridWidth * gridHeight * 4) {
    throw new Error(`The image codec returned ${data.length} bytes for a ${gridWidth}×${gridHeight} grid.`);
  }
  return { kind: "measured", width, height, profile, grid: { width: gridWidth, height: gridHeight, data } };
}

async function run(request: Request, file: Uint8Array): Promise<Answer> {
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
  return answerOf(JSON.parse(stdout.toString("utf8", 0, end)) as Reply, stdout.subarray(end + 1));
}

export async function decodeReference(file: Uint8Array, maxPixels: number, edge: number): Promise<DecodedReference> {
  const answer = await run({ measure: { max_pixels: maxPixels, size: { edge } } }, file);
  if (answer.kind === "encoded" || answer.kind === "summed") throw unexpected("a measure", answer.kind);
  return answer;
}

function unexpected(request: string, kind: string): Error {
  return new Error(`The image codec answered ${request} with ${kind} data.`);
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
  const answer = await run({ measure: { max_pixels: MAX_DECODE_MEGAPIXELS * 1e6, size } }, file);
  if (answer.kind === "encoded" || answer.kind === "summed") throw unexpected("a measure", answer.kind);
  if (answer.kind !== "measured") throw refusalOf(answer);
  return answer;
}

export async function decodedCellSums(file: Uint8Array, cells: Cells): Promise<CellSums> {
  const answer = await run({ sums: { max_pixels: MAX_DECODE_MEGAPIXELS * 1e6, cells } }, file);
  if (answer.kind === "measured" || answer.kind === "encoded") throw unexpected("a sum", answer.kind);
  if (answer.kind !== "summed") throw refusalOf(answer);
  return answer.sums;
}

export async function decodedSize(file: Uint8Array): Promise<{ width: number; height: number }> {
  const { width, height } = await decodedGrid(file, { cells: { width: 1, height: 1 } });
  return { width, height };
}

export async function encodedCrops(
  file: Uint8Array,
  {
    crops,
    edge,
    maxBytes,
    quality = JPEG_QUALITY,
  }: { crops?: PixelBox[]; edge?: number; maxBytes?: number; quality?: number },
): Promise<{ width: number; height: number; crops: EncodedCrop[] }> {
  const answer = await run(
    {
      encode: {
        max_pixels: MAX_DECODE_MEGAPIXELS * 1e6,
        crops: crops ?? null,
        edge: edge ?? null,
        quality,
        max_bytes: maxBytes ?? null,
      },
    },
    file,
  );
  if (answer.kind === "measured" || answer.kind === "summed") throw unexpected("an encode", answer.kind);
  if (answer.kind !== "encoded") throw refusalOf(answer);
  return answer;
}
