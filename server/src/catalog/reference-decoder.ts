import { readFile } from "node:fs/promises";
import type { RgbaImage } from "../export/rendered-image.js";
import { runWasiCommand } from "./wasi-command.js";

const DECODER = new URL("../../dist/measure-image.wasm", import.meta.url);

export interface ProfileReport {
  name: string | null;
  space: "sRGB" | "Display P3" | "Adobe RGB (1998)";
  assumed: boolean;
  conversion: string | null;
}

export type DecodedReference =
  | { kind: "measured"; width: number; height: number; profile: ProfileReport; grid: RgbaImage }
  | { kind: "too_many_pixels"; width: number; height: number }
  | { kind: "out_of_memory" }
  | { kind: "unmeasurable"; reason: string };

type Reply =
  | {
      measured: { width: number; height: number; profile: ProfileReport; grid_width: number; grid_height: number };
    }
  | { too_many_pixels: { width: number; height: number } }
  | "out_of_memory"
  | { unmeasurable: { reason: string } };

const ALLOCATION_FAILED = /^memory allocation of \d+ bytes failed/;

let compiled: Promise<WebAssembly.Module> | undefined;

function decoder(): Promise<WebAssembly.Module> {
  compiled ??= readFile(DECODER)
    .then((bytes) => WebAssembly.compile(bytes))
    .catch((error: unknown) => {
      compiled = undefined;
      throw error;
    });
  return compiled;
}

export async function decodeReference(file: Uint8Array, maxPixels: number): Promise<DecodedReference> {
  const module = await decoder();
  let run;
  try {
    run = runWasiCommand(module, ["measure-image", String(maxPixels), String(file.length)], file);
  } catch (error) {
    if (error instanceof Error && ALLOCATION_FAILED.test(error.message)) return { kind: "out_of_memory" };
    throw error;
  }
  const { code, stdout, stderr } = run;
  const end = stdout.indexOf(0x0a);
  if (code !== 0 || end < 0) throw new Error(stderr.trim() || `The image decoder exited with status ${code}.`);
  const reply = JSON.parse(stdout.toString("utf8", 0, end)) as Reply;
  if (reply === "out_of_memory") return { kind: "out_of_memory" };
  if ("too_many_pixels" in reply) return { kind: "too_many_pixels", ...reply.too_many_pixels };
  if ("unmeasurable" in reply) return { kind: "unmeasurable", ...reply.unmeasurable };
  const { width, height, profile, grid_width: gridWidth, grid_height: gridHeight } = reply.measured;
  const data = new Uint8Array(stdout.buffer, stdout.byteOffset + end + 1, stdout.length - end - 1);
  if (data.length !== gridWidth * gridHeight * 4) {
    throw new Error(`The image decoder returned ${data.length} bytes for a ${gridWidth}×${gridHeight} grid.`);
  }
  return { kind: "measured", width, height, profile, grid: { width: gridWidth, height: gridHeight, data } };
}
