import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { SHEET_SIZE, centredProblems, checkRampAndPlain, checkSmallImage, cliOf, frameBox } from "../photo-stats.mjs";
import { decodePng } from "../lib/png.mjs";

const channels = (at0, at255) =>
  Object.fromEntries(["red", "green", "blue"].map((name) => [name, { fraction_at_0: at0, fraction_at_255: at255 }]));
const halves = channels(0.5, 0.5);
const exact = {
  width: 400,
  height: 300,
  channels: halves,
  full_resolution: { full_clip_all_channels: 0.5, crushed: 0.5 },
};

function sheetPixels({ left, top, width, height }, side = SHEET_SIZE) {
  const L = new Float32Array(side * side);
  for (let y = top; y < top + height; y++) for (let x = left; x < left + width; x++) L[y * side + x] = (x + y) % 2;
  L[5 * side + 5] = 1;
  return { w: side, h: side, L };
}

async function checked({
  stats = { width: 400, height: 300, channels: channels(0.45, 0.48) },
  measured = exact,
  exported = { width: 400, height: 300, channels: channels(0.4, 0.42) },
  render = { width: 400, height: 300 },
  frame = { left: 312, top: 362, width: 400, height: 300 },
  sheetImage = true,
} = {}) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "photo-stats-unit-"));
  const calls = [];
  const exportedFile = path.join(folder, "export", "small_checker.jpg");
  const session = {
    async tool(name, args) {
      calls.push({ name, args });
      if (name === "get_photo_stats") return { data: { results: [{ photo_id: "41", ...stats }] }, envelope: {} };
      if (name === "measure_image") return { data: args.path === exportedFile ? exported : measured, envelope: {} };
      if (name === "export_photos") return { data: { files: [{ photo_id: "41", path: exportedFile }] }, envelope: {} };
      if (args.sheet) return { image: sheetImage ? { data: "sheet" } : null, data: { cells: [] }, envelope: {} };
      return { data: render, envelope: {} };
    },
  };
  const checks = [];
  try {
    await checkSmallImage(
      session,
      { check: (label, passed, detail) => checks.push({ label, passed, detail }) },
      { photoId: "41", folder, decode: () => sheetPixels(frame) },
    );
    const written = decodePng(fs.readFileSync(path.join(folder, "small_checker.png")));
    return { checks, calls, written };
  } finally {
    fs.rmSync(folder, { recursive: true, force: true });
  }
}

test("passes every row when the small photo, the file, the export and the sheet keep their own size", async () => {
  const { checks, calls, written } = await checked();
  assert.deepEqual(
    checks.map(({ passed, detail }) => [passed, detail.problems]),
    [
      [true, []],
      [true, []],
      [true, []],
      [true, []],
    ],
  );
  assert.deepEqual(
    calls.map(({ name, args }) => [name, args.photo_ids, args.size, args.sheet]),
    [
      ["get_photo_stats", ["41"], undefined, undefined],
      ["measure_image", undefined, undefined, undefined],
      ["export_photos", ["41"], undefined, undefined],
      ["measure_image", undefined, undefined, undefined],
      ["render_photo", ["41"], 1024, undefined],
      ["render_photo", ["41"], 1024, true],
    ],
  );
  assert.deepEqual([written.width, written.height], [400, 300]);
});

for (const [name, options, row, problem] of [
  [
    "Lightroom's preview is at the measure edge",
    { stats: { width: 512, height: 384, channels: channels(0.45, 0.48) } },
    0,
    "Lightroom's preview is 512x384, not under 512 px",
  ],
  [
    "an enlarged grid averages the preview's clipping away",
    { stats: { width: 400, height: 300, channels: channels(0.03125, 0.03125) } },
    0,
    "red fraction_at_0 0.03125, below 0.25",
  ],
  [
    "the file is measured on an enlarged grid",
    { measured: { ...exact, channels: channels(0.03125, 0.5) } },
    1,
    "red fraction_at_0 0.03125, not 0.5",
  ],
  ["the file is reported at another size", { measured: { ...exact, width: 512 } }, 1, "measured 512x300, not 400x300"],
  [
    "the export is measured at another size",
    { exported: { width: 512, height: 384, channels: channels(0.4, 0.4) } },
    2,
    "the full-size export measures 512x384, not 400x300",
  ],
  [
    "the export's clipping is averaged away",
    { exported: { width: 400, height: 300, channels: channels(0.4, 0.1) } },
    2,
    "red fraction_at_255 0.1, below 0.25",
  ],
  [
    "Lightroom renders the photo as large as the cell",
    { render: { width: 1024, height: 768 } },
    3,
    "Lightroom rendered 1024x768, not smaller than the 1024 px cell",
  ],
  [
    "the sheet enlarges the render",
    { frame: { left: 0, top: 128, width: 1024, height: 768 } },
    3,
    "frame left 0, not 312",
  ],
  ["no sheet comes back", { sheetImage: false }, 3, "render_photo returned no sheet: undefined"],
]) {
  test(`fails the row when ${name}`, async () => {
    const { checks } = await checked(options);
    assert.equal(checks[row].passed, false);
    assert.ok(checks[row].detail.problems.includes(problem), checks[row].detail.problems.join("; "));
    assert.ok(
      checks.every((check, index) => index === row || check.passed),
      JSON.stringify(checks.map((check) => check.detail.problems)),
    );
  });
}

test("finds the frame outside the number badge and measures its centring against the render", () => {
  const box = frameBox(sheetPixels({ left: 312, top: 362, width: 400, height: 300 }));
  assert.deepEqual(box, { left: 312, top: 362, width: 400, height: 300 });
  assert.deepEqual(centredProblems(box, { width: 400, height: 300 }, 1024), []);
  assert.deepEqual(centredProblems({ ...box, left: 315 }, { width: 400, height: 300 }, 1024), [
    "frame left 315, not 312",
  ]);
  assert.deepEqual(centredProblems(null, { width: 400, height: 300 }, 1024), ["the sheet shows no frame"]);
});

async function rampRow(ramp, plain) {
  const checks = [];
  const session = { tool: async () => ({ data: { results: [ramp, plain] }, envelope: {} }) };
  await checkRampAndPlain(
    session,
    { check: (label, passed, detail) => checks.push({ passed, detail }) },
    {
      rampId: "3",
      plainId: "4",
    },
  );
  return checks[0];
}

test("reads the ramp in four even quarters and the plain grey at 110 without clipping", async () => {
  const histogram = Array.from({ length: 64 }, () => 1 / 64);
  const plain = { photo_id: "4", mean_luminance: 111, shadow_fraction: 0, highlight_fraction: 0 };
  assert.deepEqual((await rampRow({ photo_id: "3", histogram }, plain)).detail.problems, []);
  const skewed = [...Array.from({ length: 16 }, () => 0.5 / 16), ...Array.from({ length: 48 }, () => 0.5 / 48)];
  const row = await rampRow({ photo_id: "3", histogram: skewed }, { ...plain, highlight_fraction: 0.01 });
  assert.equal(row.passed, false);
  assert.deepEqual(row.detail.problems.length, 2);
  assert.match(row.detail.problems[0], /^ramp quarters 0.5, /);
  assert.equal(row.detail.problems[1], "plain clips: shadow 0, highlight 0.01");
});

test("builds its report without --evidence and writes no evidence file", () => {
  const { values, report } = cliOf(["node", "photo-stats.mjs", "--small", "41"]);
  assert.equal(values.small, "41");
  assert.equal(report.check("ran", true), true);
  assert.equal(report.preview("sheet", { jpeg: "AA==" }), null);
});

test("builds its report with --evidence and writes the checks to that file", () => {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "photo-stats-cli-"));
  try {
    const file = path.join(folder, "evidence.json");
    const { values, report } = cliOf(["node", "photo-stats.mjs", "--evidence", file]);
    report.check("ran", true);
    assert.equal(values.evidence, file);
    assert.deepEqual(
      JSON.parse(fs.readFileSync(file, "utf8")).checks.map(({ label }) => label),
      ["ran"],
    );
  } finally {
    fs.rmSync(folder, { recursive: true, force: true });
  }
});
