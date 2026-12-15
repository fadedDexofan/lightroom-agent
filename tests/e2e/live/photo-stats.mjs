#!/usr/bin/env node
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { SMALL_CHECKER, buildCheckerboard } from "./lib/patterns.mjs";
import { encodePng } from "./lib/png.mjs";
import { decodeJpegBase64 } from "./lib/preview.mjs";
import { createReport } from "./lib/proof.mjs";

export const MEASURE_EDGE = 512;
export const SHEET_SIZE = 1024;
const CLIPPED_SHARE = 0.25;
const EDGE_TOLERANCE = 2;
const NUMBER_BADGE = 40;
const CHANNELS = ["red", "green", "blue"];

export async function checkRampAndPlain(session, report, { rampId, plainId }) {
  const answer = await session.tool("get_photo_stats", { photo_ids: [rampId, plainId] });
  const [ramp, plain] = answer.data?.results ?? [];
  const quarters = Array.from({ length: 4 }, (_, quarter) =>
    (ramp?.histogram ?? []).slice(quarter * 16, (quarter + 1) * 16).reduce((sum, mass) => sum + mass, 0),
  );
  const problems = [];
  if (String(ramp?.photo_id) !== String(rampId) || String(plain?.photo_id) !== String(plainId))
    problems.push(`results name ${ramp?.photo_id} and ${plain?.photo_id}, not ${rampId} and ${plainId}`);
  if (quarters.some((mass) => Math.abs(mass - 0.25) > 0.05)) problems.push(`ramp quarters ${quarters.join(", ")}`);
  if (!(Math.abs(plain?.mean_luminance - 110) <= 4)) problems.push(`plain mean luminance ${plain?.mean_luminance}`);
  if (plain?.shadow_fraction !== 0 || plain?.highlight_fraction !== 0)
    problems.push(`plain clips: shadow ${plain?.shadow_fraction}, highlight ${plain?.highlight_fraction}`);
  report.check(
    "get_photo_stats spreads the ramp over four quarters and reads the plain grey at 110",
    !problems.length,
    {
      problems,
      quarters,
      plain,
      error: answer.envelope?.error,
    },
  );
}

export function clippedProblems(measures, share = CLIPPED_SHARE) {
  return CHANNELS.flatMap((channel) =>
    ["fraction_at_0", "fraction_at_255"]
      .filter((field) => !(measures?.channels?.[channel]?.[field] >= share))
      .map((field) => `${channel} ${field} ${measures?.channels?.[channel]?.[field]}, below ${share}`),
  );
}

export function exactCheckerProblems(measured, { width, height }) {
  const problems = [];
  if (measured?.width !== width || measured?.height !== height)
    problems.push(`measured ${measured?.width}x${measured?.height}, not ${width}x${height}`);
  for (const channel of CHANNELS) {
    for (const field of ["fraction_at_0", "fraction_at_255"]) {
      const share = measured?.channels?.[channel]?.[field];
      if (share !== 0.5) problems.push(`${channel} ${field} ${share}, not 0.5`);
    }
  }
  for (const field of ["full_clip_all_channels", "crushed"]) {
    const share = measured?.full_resolution?.[field];
    if (share !== 0.5) problems.push(`full_resolution ${field} ${share}, not 0.5`);
  }
  return problems;
}

export function frameBox({ w, h, L }, threshold = 0.5) {
  let left = w,
    top = h,
    right = -1,
    bottom = -1;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if ((x < NUMBER_BADGE && y < NUMBER_BADGE) || L[y * w + x] < threshold) continue;
      left = Math.min(left, x);
      right = Math.max(right, x);
      top = Math.min(top, y);
      bottom = Math.max(bottom, y);
    }
  }
  return right < 0 ? null : { left, top, width: right - left + 1, height: bottom - top + 1 };
}

export function centredProblems(box, render, side) {
  if (!box) return ["the sheet shows no frame"];
  const expected = {
    left: Math.floor((side - render.width) / 2),
    top: Math.floor((side - render.height) / 2),
    width: render.width,
    height: render.height,
  };
  return Object.entries(expected)
    .filter(([key, value]) => Math.abs(box[key] - value) > EDGE_TOLERANCE)
    .map(([key, value]) => `frame ${key} ${box[key]}, not ${value}`);
}

export async function checkSmallImage(session, report, { photoId, folder, decode = decodeJpegBase64 }) {
  const small = { width: SMALL_CHECKER.width, height: SMALL_CHECKER.height };

  const stats = await session.tool("get_photo_stats", { photo_ids: [photoId] });
  const result = stats.data?.results?.[0];
  const statsProblems = clippedProblems(result);
  if (!(Math.max(result?.width, result?.height) < MEASURE_EDGE))
    statsProblems.unshift(`Lightroom's preview is ${result?.width}x${result?.height}, not under ${MEASURE_EDGE} px`);
  report.check(
    `get_photo_stats measures photo ${photoId}'s preview under ${MEASURE_EDGE} px at its own size`,
    !statsProblems.length,
    { problems: statsProblems, result, error: stats.envelope?.error },
  );

  const file = path.join(folder, "small_checker.png");
  fs.writeFileSync(file, encodePng(buildCheckerboard(small.width, small.height)));
  const measured = await session.tool("measure_image", { path: file });
  const fileProblems = exactCheckerProblems(measured.data, small);
  report.check(`measure_image measures a ${small.width}x${small.height} file at its own size`, !fileProblems.length, {
    problems: fileProblems,
    file,
    data: measured.data,
    error: measured.envelope?.error,
  });

  const destination = path.join(folder, "export");
  const exported = await session.tool("export_photos", { photo_ids: [photoId], destination });
  const exportedFile = exported.data?.files?.[0]?.path;
  const exportMeasured = exportedFile ? await session.tool("measure_image", { path: exportedFile }) : null;
  const exportProblems = exportedFile ? clippedProblems(exportMeasured.data) : ["export_photos wrote no file"];
  if (exportedFile && (exportMeasured.data?.width !== small.width || exportMeasured.data?.height !== small.height))
    exportProblems.unshift(
      `the full-size export measures ${exportMeasured.data?.width}x${exportMeasured.data?.height}, not ${small.width}x${small.height}`,
    );
  report.check(`measure_image measures photo ${photoId}'s full-size export at its own size`, !exportProblems.length, {
    problems: exportProblems,
    file: exportedFile,
    data: exportMeasured?.data,
    error: exported.envelope?.error ?? exportMeasured?.envelope?.error,
  });

  const single = await session.tool("render_photo", { photo_ids: [photoId], size: SHEET_SIZE });
  const render = { width: single.data?.width, height: single.data?.height };
  const sheet = await session.tool("render_photo", { photo_ids: [photoId], size: SHEET_SIZE, sheet: true });
  const sheetProblems = [];
  let box = null;
  if (!(Math.max(render.width, render.height) < SHEET_SIZE))
    sheetProblems.push(
      `Lightroom rendered ${render.width}x${render.height}, not smaller than the ${SHEET_SIZE} px cell`,
    );
  else if (!sheet.image)
    sheetProblems.push(`render_photo returned no sheet: ${sheet.envelope?.error ?? sheet.outcome}`);
  else {
    const pixels = decode(sheet.image.data);
    if (pixels.w !== SHEET_SIZE || pixels.h !== SHEET_SIZE)
      sheetProblems.push(`the sheet is ${pixels.w}x${pixels.h}, not ${SHEET_SIZE}x${SHEET_SIZE}`);
    box = frameBox(pixels);
    sheetProblems.push(...centredProblems(box, render, SHEET_SIZE));
  }
  report.check(
    `render_photo centres photo ${photoId}'s render smaller than its cell at its own size`,
    !sheetProblems.length,
    { problems: sheetProblems, render, box, cells: sheet.data?.cells, error: sheet.envelope?.error },
  );
}

export function cliOf(argv) {
  const { values } = parseArgs({
    args: argv.slice(2),
    options: {
      ramp: { type: "string" },
      plain: { type: "string" },
      small: { type: "string" },
      evidence: { type: "string" },
    },
  });
  return { values, report: createReport("get_photo_stats, measure_image and sheets at the image's own size", argv) };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values, report } = cliOf(process.argv);
  const { session, marker } = await openLiveSession();
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-photo-stats-"));
  try {
    const rampId = values.ramp ?? requireFixtureId(marker, "ramp256");
    const plainId = values.plain ?? requireFixtureId(marker, "wide_plain");
    const photoId = values.small ?? requireFixtureId(marker, SMALL_CHECKER.key);
    await checkRampAndPlain(session, report, { rampId, plainId });
    await checkSmallImage(session, report, { photoId, folder });
    const summary = report.finish({ values, folder });
    if (summary.passed) fs.rmSync(folder, { recursive: true, force: true });
    else console.log(`Kept the files the checks ran on in ${folder}`);
  } finally {
    await session.stop();
  }
}
