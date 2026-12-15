#!/usr/bin/env node
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { GENERATED_DIR } from "./lib/paths.mjs";
import { injectExifOrientation, readJpegOrientation } from "./lib/exif.mjs";
import { encodeJpegWithSips } from "./lib/jpeg.mjs";
import { encodePng } from "./lib/png.mjs";
import {
  ORIENTATIONS,
  SMALL_CHECKER,
  buildChart80,
  buildCheckerboard,
  buildMarkers,
  buildOrientationPattern,
  buildPano,
  buildRamp256,
  buildWidePlain,
  MARKER_ORIENTATIONS,
  FLAT_FIELD,
  STACK_CARDS,
  createCanvas,
} from "./lib/patterns.mjs";

fs.mkdirSync(GENERATED_DIR, { recursive: true });
const index = {};

function write(key, fileName, buffer, details) {
  const filePath = path.join(GENERATED_DIR, fileName);
  fs.writeFileSync(filePath, buffer);
  index[key] = {
    file: fileName,
    bytes: buffer.length,
    sha256: createHash("sha256").update(buffer).digest("hex"),
    ...details,
  };
  console.log(`${key}: ${filePath}`);
}

const chart80 = buildChart80();
write("chart80", "chart80.png", encodePng(chart80), { width: chart80.width, height: chart80.height });
const ramp256 = buildRamp256();
write("ramp256", "ramp256.png", encodePng(ramp256), { width: ramp256.width, height: ramp256.height });
const checkerboard = buildCheckerboard();
write("checkerboard", "checkerboard.png", encodePng(checkerboard), {
  width: checkerboard.width,
  height: checkerboard.height,
});
const smallChecker = buildCheckerboard(SMALL_CHECKER.width, SMALL_CHECKER.height);
write(SMALL_CHECKER.key, `${SMALL_CHECKER.key}.png`, encodePng(smallChecker), {
  width: smallChecker.width,
  height: smallChecker.height,
});
for (const card of [...STACK_CARDS, FLAT_FIELD]) {
  write(card.key, `${card.key}.png`, encodePng(createCanvas(card.width, card.height, card.color)), {
    width: card.width,
    height: card.height,
  });
}

const widePlain = buildWidePlain();
write("wide_plain", "wide_plain.jpg", encodeJpegWithSips(widePlain), {
  width: widePlain.width,
  height: widePlain.height,
});
const pano = buildPano();
write("pano", "pano.jpg", encodeJpegWithSips(pano), { width: pano.width, height: pano.height });

const orientationPattern = buildOrientationPattern();
const orientationJpeg = encodeJpegWithSips(orientationPattern);
for (const orientation of ORIENTATIONS) {
  write(`orient_${orientation}`, `orient_${orientation}.jpg`, injectExifOrientation(orientationJpeg, orientation), {
    storedWidth: orientationPattern.width,
    storedHeight: orientationPattern.height,
    exifOrientation: orientation,
  });
}

const markers = buildMarkers();
const markersJpeg = encodeJpegWithSips(markers);
for (const orientation of MARKER_ORIENTATIONS) {
  write(`markers_${orientation}`, `markers_${orientation}.jpg`, injectExifOrientation(markersJpeg, orientation), {
    storedWidth: markers.width,
    storedHeight: markers.height,
    exifOrientation: orientation,
  });
}

fs.writeFileSync(path.join(GENERATED_DIR, "generated.json"), JSON.stringify(index, null, 2) + "\n");

const misoriented = fs
  .readdirSync(GENERATED_DIR)
  .map((name) => ({ name, expected: Number(name.match(/^(?:orient|markers)_(\d)\.jpg$/)?.[1]) }))
  .filter(({ expected }) => expected > 0)
  .map(({ name, expected }) => ({
    name,
    expected,
    actual: readJpegOrientation(fs.readFileSync(path.join(GENERATED_DIR, name))),
  }))
  .filter(({ expected, actual }) => actual !== expected);
if (misoriented.length > 0) {
  for (const { name, expected, actual } of misoriented)
    console.error(`${name}: EXIF orientation ${actual}, expected ${expected}`);
  process.exit(1);
}
