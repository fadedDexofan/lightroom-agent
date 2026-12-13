import { execFileSync, spawnSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const here = (name) => fileURLToPath(new URL(name, import.meta.url));
const { MEASURE_EDGE, fullResolutionMeasures, measures } = await import(
  new URL("../../server/dist/catalog/image-measures.js", import.meta.url)
);
const { resampledToEdge } = await import(new URL("../../server/tests/helpers/area-resample.ts", import.meta.url));
const FIXTURES = {
  "restart-rows-420.jpg": 1,
  "restart-rows-444.jpg": 1,
  "restart-blocks-unaligned.jpg": 1,
  "no-restart.jpg": 1,
  "progressive.jpg": 1,
  "rotated-6.jpg": 6,
  "saturated.jpg": 1,
  "saturated-444.jpg": 1,
  "saturated-no-restart.jpg": 1,
  "saturated-progressive.jpg": 1,
  "short-strip-2048x241.jpg": 1,
  "short-strip-1600x962.jpg": 1,
  "short-strip-3000x1921.jpg": 1,
  "two-rows.jpg": 1,
  "lines.jpg": 1,
  "lines-444.jpg": 1,
};

function ppm(bytes) {
  const header = /^P6\s+(\d+)\s+(\d+)\s+255\s/.exec(bytes.toString("latin1", 0, 64));
  if (!header) throw new Error("djpeg wrote no 8-bit PPM");
  const [width, height] = [Number(header[1]), Number(header[2])];
  const pixels = bytes.subarray(header[0].length);
  const data = new Uint8Array(width * height * 4);
  for (let i = 0; i < width * height; i++) data.set([pixels[i * 3], pixels[i * 3 + 1], pixels[i * 3 + 2], 255], i * 4);
  return { width, height, data };
}

function turnedBack6(image) {
  const [width, height] = [image.height, image.width];
  const data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const at = ((image.height - 1 - x) * image.width + y) * 4;
      data.set(image.data.subarray(at, at + 4), (y * width + x) * 4);
    }
  }
  return { width, height, data };
}

const decoder = spawnSync("djpeg", ["-version"], { encoding: "utf8" }).stderr.trim();
const fixtures = {};
function decoderMeasures({ colourfulness, log_average_lightness, ...rest }) {
  return rest;
}
for (const [name, orientation] of Object.entries(FIXTURES)) {
  const decoded = ppm(execFileSync("djpeg", ["-ppm", here(name)], { maxBuffer: 1 << 30 }));
  const upright = orientation === 6 ? turnedBack6(decoded) : decoded;
  const [grid] = await measures(resampledToEdge(upright, MEASURE_EDGE));
  const [native] = await fullResolutionMeasures(upright);
  fixtures[name] = { ...decoderMeasures(grid), full_resolution: decoderMeasures(native) };
}
writeFileSync(
  here("references.json"),
  `${JSON.stringify({ decoder, command: "djpeg -ppm <fixture>", fixtures }, null, 2)}\n`,
);
