import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { pathToFileURL } from "node:url";
import { batchCropOffsets, batchFileName } from "../lib/batch.mjs";
import {
  activeModule,
  catalogWindowState,
  chooseModalButton,
  parseModalWindows,
  quitRefusal,
  showLightroomModule,
  takeScreenshot,
  watchModalsWhile,
} from "../lib/ax.mjs";
import { absentFixtureIds, fixturesToImport } from "../lib/live-catalog.mjs";
import {
  lastExportTimestamp,
  maskGroupsText,
  parseLuaTable,
  pollCatalog,
  storedMaskGroups,
  summarizeMaskGroups,
} from "../lib/catalog-db.mjs";
import {
  addedLuaFiles,
  assertOutsideTemporaryDirectory,
  installCandidateBundle,
  listLuaFiles,
  restoreBundle,
} from "../lib/plugin-bundle.mjs";
import { LIVE_DIR, REPO_ROOT } from "../lib/paths.mjs";
import { jpegQuantTables } from "../lib/jpeg.mjs";
import { createReport } from "../lib/proof.mjs";
import {
  alternationRate,
  bandDeltas,
  changeCentroid,
  changedShare,
  changedWhere,
  colorCentroid,
  compareRenderings,
  decodeBmp,
  detailLevel,
  ellipseInside,
  intersectionOverUnion,
  luminanceGap,
  measureChange,
  meanChroma,
  patchDeltas,
  previewAtEdge,
  regionAtEdge,
  rectangleInside,
  regionDeltas,
  regionMeanChanges,
  sampledMaxLuminanceDifference,
} from "../lib/preview.mjs";

function solidPixels(w, h, level) {
  const size = w * h;
  const fill = () => new Float32Array(size).fill(level);
  return { w, h, R: fill(), G: fill(), B: fill(), L: fill() };
}

function brightenWhere(pixels, inside, amount) {
  const copy = {
    ...pixels,
    L: Float32Array.from(pixels.L),
    R: Float32Array.from(pixels.R),
    G: Float32Array.from(pixels.G),
    B: Float32Array.from(pixels.B),
  };
  for (let y = 0; y < pixels.h; y++) {
    for (let x = 0; x < pixels.w; x++) {
      if (inside((x + 0.5) / pixels.w, (y + 0.5) / pixels.h, pixels.w, pixels.h)) {
        const i = y * pixels.w + x;
        copy.L[i] += amount;
        copy.R[i] += amount;
      }
    }
  }
  return copy;
}

test("modal windows are parsed and the safe button is chosen", () => {
  const raw = [
    ["", "OK", "No faces detected in this photo"],
    ["Enable address lookup?", "Enable|Not Now", "Lightroom can look up addresses"],
    ["Other", "Save", "Something else"],
  ]
    .map((fields) => fields.join("\u001f"))
    .join("\u001e");
  const windows = parseModalWindows(raw);
  assert.deepEqual(windows.map(chooseModalButton), ["OK", "Not Now", null]);
});

test("an open Lightroom dialog stops the quit and is named, since the kit presses nothing", () => {
  const raw = [["", "OK", "One Smart Preview was built.||"]].map((fields) => fields.join("\u001f")).join("\u001e");
  assert.equal(
    quitRefusal(parseModalWindows(raw)),
    'Lightroom shows a dialog, so the kit does not quit it: "One Smart Preview was built." [OK]. Answer it in Lightroom, then run again.',
  );
  const manager = parseModalWindows(["Lightroom Plug-in Manager", "Add|Done", "Status"].join("\u001f"));
  assert.match(quitRefusal(manager), /Lightroom Plug-in Manager: "Status" \[Add, Done\]/);
  assert.equal(quitRefusal([]), null);
});

test("the active module is the last part of Lightroom's main window title", () => {
  assert.equal(activeModule(["", "x.lrcat - Adobe Photoshop Lightroom Classic - Library"]), "Library");
  assert.equal(
    activeModule(["Lightroom Plug-in Manager", "x.lrcat - Adobe Photoshop Lightroom Classic - Develop"]),
    "Develop",
  );
  assert.equal(activeModule(["Lightroom Plug-in Manager"]), null);
});

function moduleSwitch(reads, { front = async () => {} } = {}) {
  const events = [];
  let clock = 0;
  const switched = showLightroomModule("Develop", {
    read: () => {
      const shown = reads.length > 1 ? reads.shift() : reads[0];
      events.push(`read ${shown}`);
      return shown;
    },
    ensureFront: async () => {
      events.push("front");
      await front();
    },
    press: async (item) => events.push(`press ${item}`),
    now: () => clock,
    wait: async (ms) => {
      clock += ms;
    },
  });
  return { switched, events };
}

test("the module switch presses Window > module only after Lightroom is confirmed in front, and reads it back", async () => {
  const { switched, events } = moduleSwitch(["Library", "Library", "Develop"]);
  assert.deepEqual(await switched, { switched: true });
  assert.deepEqual(events, ["read Library", "front", "press   Develop", "read Library", "read Develop"]);
  const already = moduleSwitch(["Develop"]);
  assert.deepEqual(await already.switched, { switched: false });
  assert.deepEqual(already.events, ["read Develop"]);
});

test("the module switch presses nothing when Lightroom cannot be brought to the front", async () => {
  const refusal = 'refusing to send input: frontmost process is "Terminal", not Adobe Lightroom Classic';
  const { switched, events } = moduleSwitch(["Library"], {
    front: async () => {
      throw new Error(refusal);
    },
  });
  await assert.rejects(switched, { message: refusal });
  assert.deepEqual(events, ["read Library", "front"]);
});

for (const [shown, named] of [
  ["Library", "the Library module"],
  [null, "no module"],
]) {
  test(`the module switch refuses when Lightroom reads back ${named}`, async () => {
    const { switched, events } = moduleSwitch([shown]);
    await assert.rejects(switched, {
      message: `refusing to go on: Lightroom shows ${named}, not Develop, 10 s after Window > Develop`,
    });
    assert.equal(events.filter((event) => event.startsWith("press")).length, 1);
  });
}

test("the open catalog is read from Lightroom's main window title", () => {
  const requested = "/Users/me/Pictures/Lightroom/Lightroom Catalog.lrcat";
  const main = (name) => ["", "", `${name} - Adobe Photoshop Lightroom Classic - Develop`];
  assert.equal(catalogWindowState(main("Lightroom Catalog.lrcat"), requested), "requested");
  assert.equal(catalogWindowState(main("lragent-live-20261112090706.lrcat"), requested), "other");
  assert.equal(catalogWindowState(["", ""], requested), "waiting");
  assert.equal(catalogWindowState(["Lightroom Plug-in Manager"], requested), "waiting");
});

test("the main window is never treated as a modal, and the Plug-in Manager is reported open", () => {
  const raw = ["Lightroom Catalog.lrcat - Adobe Photoshop Lightroom Classic - Library", "OK", "x"].join("\u001f");
  assert.deepEqual(parseModalWindows(raw), []);
  assert.deepEqual(parseModalWindows(["Lightroom Plug-in Manager", "Add|Done", "Status"].join("\u001f")), [
    { title: "Lightroom Plug-in Manager", buttons: ["Add", "Done"], text: "Status" },
  ]);
});

test("a screenshot whose label holds a slash is saved under a safe name in the folder asked", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-shot-"));
  try {
    const file = takeScreenshot(directory, "render 2/3 ../after", {
      capture: (target) => fs.writeFileSync(target, "png bytes"),
    });
    assert.equal(path.dirname(file), directory);
    assert.equal(path.basename(file), "render-2-3-after.png");
    assert.equal(fs.readFileSync(file, "utf8"), "png bytes");
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("address lookup is never enabled", () => {
  assert.equal(chooseModalButton({ title: "", text: "Enable address lookup?", buttons: ["Enable"] }), null);
});

test("region deltas measure the brightened area only", () => {
  const before = solidPixels(100, 100, 0.2);
  const after = brightenWhere(before, rectangleInside({ x0: 0, y0: 0, x1: 1, y1: 0.5 }), 0.3);
  const deltas = regionDeltas(before, after, [
    { name: "top", x0: 0, y0: 0, x1: 1, y1: 0.4 },
    { name: "bottom", x0: 0, y0: 0.6, x1: 1, y1: 1 },
  ]);
  assert.ok(Math.abs(deltas.top - 0.3) < 1e-6);
  assert.ok(Math.abs(deltas.bottom) < 1e-6);
  const bands = bandDeltas(before, after, 10);
  assert.ok(bands.rows[0] > 0.29 && bands.rows[9] === 0);
});

test("patch deltas report per channel changes", () => {
  const before = solidPixels(100, 100, 0.2);
  const after = brightenWhere(before, rectangleInside({ x0: 0, y0: 0, x1: 0.5, y1: 1 }), 0.1);
  const [left, right] = patchDeltas(before, after, [
    { x: 0.25, y: 0.5 },
    { x: 0.75, y: 0.5 },
  ]);
  assert.ok(Math.abs(left.deltaR - 0.1) < 1e-6);
  assert.equal(left.deltaG, 0);
  assert.equal(right.deltaL, 0);
});

test("IoU is 1 for a perfect ellipse, low for a shifted one", () => {
  const ellipse = { center: { x: 0.5, y: 0.5 }, width: 0.5, height: 0.3, rotationDegrees: 40 };
  const before = solidPixels(200, 120, 0.2);
  const after = brightenWhere(before, ellipseInside(ellipse), 0.3);
  assert.ok(intersectionOverUnion(before, after, ellipseInside(ellipse)) > 0.99);
  const shifted = { ...ellipse, center: { x: 0.85, y: 0.5 } };
  assert.ok(intersectionOverUnion(before, after, ellipseInside(shifted)) < 0.3);
  assert.ok(intersectionOverUnion(before, after, ellipseInside({ ...ellipse, rotationDegrees: -40 })) < 0.9);
});

test("the region one change moved bounds where a later change moves, by direction", () => {
  const left = rectangleInside({ x0: 0, y0: 0, x1: 0.5, y1: 1 });
  const base = solidPixels(200, 120, 0.5);
  const subject = changedWhere(base, brightenWhere(base, left, -0.1), { direction: "darker" });
  const restored = brightenWhere(base, left, 0.1);

  assert.deepEqual(changedShare(base, restored, subject, { direction: "brighter" }), { changed: 0.5, inside: 1 });
  assert.deepEqual(
    changedShare(base, restored, (fx, fy) => !subject(fx, fy), { direction: "brighter" }),
    { changed: 0.5, inside: 0 },
  );
  assert.deepEqual(changedShare(base, restored, subject, { direction: "darker" }), { changed: 0, inside: 0 });
  assert.equal(changedWhere(base, brightenWhere(base, left, 0.03))(0.25, 0.5), false);
});

test("the luminance gap between two renders gives the mean, the 99th percentile and the largest pixel gap, or both sizes", () => {
  const base = solidPixels(10, 10, 0.5);
  const gap = luminanceGap(base, brightenWhere(base, rectangleInside({ x0: 0, y0: 0, x1: 0.5, y1: 1 }), 0.2));

  assert.ok(Math.abs(gap.mean_abs - 0.1) < 1e-6 && Math.abs(gap.p99 - 0.2) < 1e-6 && Math.abs(gap.max - 0.2) < 1e-6);
  assert.deepEqual(luminanceGap(base, solidPixels(5, 10, 0.5)), { sizes: ["10x10", "5x10"] });
});

test("a BMP is decoded bottom-up with BGR order", () => {
  const bmp = Buffer.alloc(54 + 8);
  bmp.writeUInt32LE(54, 10);
  bmp.writeInt32LE(1, 18);
  bmp.writeInt32LE(2, 22);
  bmp.writeUInt16LE(24, 28);
  bmp.set([0, 0, 255], 54);
  bmp.set([255, 0, 0], 58);
  const pixels = decodeBmp(bmp);
  assert.equal(pixels.w, 1);
  assert.equal(pixels.h, 2);
  assert.equal(pixels.B[0], 1);
  assert.equal(pixels.R[1], 1);
});

test("stored mask groups are extracted from a develop settings row", () => {
  const settings = [
    "s = {",
    "  Exposure2012 = 0.5,",
    "  MaskGroupBasedCorrections = {",
    "    {",
    '      CorrectionID = "AB",',
    '      CorrectionName = "Mask 1",',
    "      LocalExposure2012 = 1.5,",
    "      CorrectionMasks = {",
    '        { What = "Mask/Gradient", MaskID = "M1", MaskInverted = false, MaskBlendMode = 0, },',
    "      },",
    "    },",
    "  },",
    "  Other = 1,",
    "}",
  ].join("\n");
  assert.ok(maskGroupsText(settings).startsWith("{"));
  const summary = summarizeMaskGroups(storedMaskGroups(settings));
  assert.deepEqual(summary, [
    {
      id: "AB",
      name: "Mask 1",
      exposure: 1.5,
      contrast: undefined,
      components: [{ id: "M1", what: "Mask/Gradient", inverted: false, blend: 0 }],
    },
  ]);
  assert.deepEqual(storedMaskGroups("s = { Exposure2012 = 0 }"), []);
});

test("lua table parser handles quoted keys, nil and nested arrays", () => {
  assert.deepEqual(parseLuaTable('{ ["a b"] = 1, c = nil, d = { 1, 2, 3 }, e = "x\\"y" }'), {
    "a b": 1,
    c: null,
    d: [1, 2, 3],
    e: 'x"y',
  });
});

test("added Lua files are the ones a reload would not see", () => {
  assert.deepEqual(addedLuaFiles(["A.lua", "B.lua"], ["A.lua", "B.lua", "C.lua", "D.lua"]), ["C.lua", "D.lua"]);
  assert.deepEqual(addedLuaFiles(["A.lua"], ["A.lua"]), []);
});

test("Lua files are listed recursively and sorted", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-bundle-"));
  try {
    fs.mkdirSync(path.join(directory, "sub"));
    fs.writeFileSync(path.join(directory, "b.lua"), "");
    fs.writeFileSync(path.join(directory, "a.lua"), "");
    fs.writeFileSync(path.join(directory, "notes.txt"), "");
    fs.writeFileSync(path.join(directory, "sub", "c.lua"), "");
    assert.deepEqual(
      listLuaFiles(directory).map((file) => file.split(path.sep).join("/")),
      ["a.lua", "b.lua", "sub/c.lua"],
    );
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

function bundleWithInstructions(directory, lua) {
  fs.mkdirSync(path.join(directory, "masks"), { recursive: true });
  fs.writeFileSync(path.join(directory, "Info.lua"), lua);
  fs.writeFileSync(path.join(directory, "CLAUDE.md"), "root notes");
  fs.writeFileSync(path.join(directory, "masks", "CLAUDE.md"), "mask notes");
  fs.symlinkSync("CLAUDE.md", path.join(directory, "masks", "AGENTS.md"));
}

const bundleEntries = (directory) => fs.readdirSync(directory, { recursive: true }).map(String).sort();

test("a restore puts the saved bundle back exactly, its instruction files included", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-bundle-"));
  try {
    const backup = path.join(root, "backup");
    const installed = path.join(root, "installed");
    bundleWithInstructions(backup, "-- saved");
    fs.mkdirSync(installed);
    fs.writeFileSync(path.join(installed, "Info.lua"), "-- candidate");

    restoreBundle({ backupDirectory: backup, installedDirectory: installed });

    assert.deepEqual(bundleEntries(installed), bundleEntries(backup));
    assert.equal(fs.readFileSync(path.join(installed, "masks", "CLAUDE.md"), "utf8"), "mask notes");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("a candidate install removes every instruction file from the installed bundle, and a restore puts the installed ones back", async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-bundle-"));
  fs.mkdirSync(path.join(REPO_ROOT, "build"), { recursive: true });
  const backups = fs.mkdtempSync(path.join(REPO_ROOT, "build", "live-backups-"));
  try {
    const candidate = path.join(root, "candidate");
    const installed = path.join(root, "installed");
    bundleWithInstructions(candidate, "-- candidate");
    bundleWithInstructions(installed, "-- the installed bundle");
    const before = bundleEntries(installed);

    const result = await installCandidateBundle({
      candidateDirectory: candidate,
      installedDirectory: installed,
      backupsDirectory: backups,
    });

    assert.deepEqual(bundleEntries(installed), ["Info.lua", "masks"]);
    assert.equal(fs.readFileSync(path.join(installed, "Info.lua"), "utf8"), "-- candidate");
    assert.deepEqual(bundleEntries(result.backupDirectory), before);

    restoreBundle({ backupDirectory: result.backupDirectory, installedDirectory: installed });

    assert.deepEqual(bundleEntries(installed), before);
    assert.equal(fs.readFileSync(path.join(installed, "Info.lua"), "utf8"), "-- the installed bundle");
    assert.equal(fs.readFileSync(path.join(installed, "masks", "CLAUDE.md"), "utf8"), "mask notes");
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
    fs.rmSync(backups, { recursive: true, force: true });
  }
});

test("a restore works in a checkout without a server build", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-bundle-"));
  try {
    const lib = path.join(root, "checkout", "tests", "e2e", "live", "lib");
    fs.mkdirSync(lib, { recursive: true });
    for (const file of ["plugin-bundle.mjs", "paths.mjs"]) {
      fs.copyFileSync(path.join(LIVE_DIR, "lib", file), path.join(lib, file));
    }
    const backup = path.join(root, "backup");
    const installed = path.join(root, "installed");
    bundleWithInstructions(backup, "-- saved");
    fs.mkdirSync(installed);
    const script = `const { restoreBundle } = await import(${JSON.stringify(pathToFileURL(path.join(lib, "plugin-bundle.mjs")).href)});
restoreBundle({ backupDirectory: ${JSON.stringify(backup)}, installedDirectory: ${JSON.stringify(installed)} });`;

    execFileSync(process.execPath, ["--input-type=module", "-e", script], { stdio: "pipe" });

    assert.deepEqual(bundleEntries(installed), bundleEntries(backup));
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test("bundle backups under the temporary directory are refused", () => {
  const temporary = os.tmpdir();
  assert.throws(
    () => assertOutsideTemporaryDirectory(path.join(temporary, "backups"), temporary),
    /outside the temporary directory/,
  );
  assert.throws(() => assertOutsideTemporaryDirectory(temporary, temporary), /outside the temporary directory/);
  assert.doesNotThrow(() => assertOutsideTemporaryDirectory(path.join(os.homedir(), ".cache", "x"), temporary));
});

test("deltas compare previews of different sizes by normalized position", () => {
  const before = solidPixels(100, 60, 0.2);
  const after = brightenWhere(solidPixels(200, 120, 0.2), rectangleInside({ x0: 0, y0: 0, x1: 0.5, y1: 1 }), 0.3);
  const deltas = regionDeltas(before, after, [
    { name: "left", x0: 0, y0: 0, x1: 0.4, y1: 1 },
    { name: "right", x0: 0.6, y0: 0, x1: 1, y1: 1 },
  ]);
  assert.ok(Math.abs(deltas.left - 0.3) < 1e-6);
  assert.ok(Math.abs(deltas.right) < 1e-6);
  assert.ok(intersectionOverUnion(before, after, rectangleInside({ x0: 0, y0: 0, x1: 0.5, y1: 1 })) > 0.99);
});

test("batch crops are all distinct and stay inside the base image", () => {
  const offsets = batchCropOffsets(200, 400, 267);
  assert.equal(offsets.length, 200);
  assert.equal(new Set(offsets.map(({ x, y }) => `${x},${y}`)).size, 200);
  for (const { x, y } of offsets) {
    assert.ok(x >= 0 && x <= 400 && y >= 0 && y <= 267);
  }
  assert.deepEqual(batchCropOffsets(1, 400, 267), [{ x: 0, y: 0 }]);
  assert.equal(batchFileName(0), "batch_001.jpg");
  assert.equal(batchFileName(199), "batch_200.jpg");
});

test("the change centroid is the centre of the brightened area", () => {
  const before = solidPixels(200, 100, 0.2);
  const after = brightenWhere(before, ellipseInside({ center: { x: 0.7, y: 0.3 }, width: 0.1, height: 0.2 }), 0.3);
  const centroid = changeCentroid(before, after);
  assert.ok(Math.abs(centroid.x - 0.7) < 0.003 && Math.abs(centroid.y - 0.3) < 0.003, JSON.stringify(centroid));
  assert.equal(changeCentroid(before, before), null);
});

test("a colour's centroid ignores pixels of other colours", () => {
  const pixels = solidPixels(100, 100, 0.5);
  for (const [x, y] of [
    [20, 30],
    [21, 30],
    [20, 31],
    [21, 31],
  ]) {
    const i = y * 100 + x;
    pixels.R[i] = 0.86;
    pixels.G[i] = 0.12;
    pixels.B[i] = 0.12;
  }
  const centroid = colorCentroid(pixels, [220, 30, 30]);
  assert.ok(Math.abs(centroid.x - 0.21) < 1e-6 && Math.abs(centroid.y - 0.31) < 1e-6, JSON.stringify(centroid));
  assert.equal(colorCentroid(pixels, [30, 60, 220]), null);
});

test("chroma is zero on grey and positive on colour", () => {
  const grey = solidPixels(10, 10, 0.4);
  assert.equal(meanChroma(grey), 0);
  grey.R.fill(0.8);
  assert.ok(Math.abs(meanChroma(grey) - 0.4) < 1e-6);
});

test("the alternation rate is 1 on a one-pixel checkerboard and 0 on a flat field", () => {
  const board = solidPixels(8, 6, 0);
  for (let y = 0; y < 6; y++) for (let x = 0; x < 8; x++) if ((x + y) % 2 === 0) board.L[y * 8 + x] = 1;
  assert.equal(alternationRate(board), 1);
  assert.equal(alternationRate(solidPixels(8, 6, 0.5)), 0);
});

test("a proof report passes only when every check passed and writes its evidence where asked", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-proof-"));
  const file = path.join(directory, "a.json");
  const log = console.log;
  const exitCode = process.exitCode;
  console.log = () => {};
  try {
    const report = createReport("detail crop", ["node", "x.mjs", "--evidence", file]);
    report.check("alternates", true, { rate: 1 });
    report.check("size", false, { width: 2 });
    const summary = report.finish({ photo: "1" });
    assert.equal(summary.passed, false);
    assert.deepEqual(
      JSON.parse(fs.readFileSync(file, "utf8")).checks.map((entry) => entry.passed),
      [true, false],
    );
    assert.equal(process.exitCode, 1);
  } finally {
    console.log = log;
    process.exitCode = exitCode;
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("a proof report keeps its evidence after every check and saves the previews a verdict rests on", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-proof-"));
  const file = path.join(directory, "c.json");
  const log = console.log;
  console.log = () => {};
  try {
    const report = createReport("stacks", ["node", "x.mjs", "--evidence", file]);
    const saved = report.preview("stack_2 by id", { jpeg: Buffer.from("jpeg bytes").toString("base64") });
    report.check("first", false, { preview: saved });
    const partial = JSON.parse(fs.readFileSync(file, "utf8"));
    assert.deepEqual([partial.finished_at, partial.checks.map((entry) => entry.label)], [undefined, ["first"]]);
    assert.equal(fs.readFileSync(path.join(directory, saved.file), "utf8"), "jpeg bytes");
    assert.equal(saved.sha256, createHash("sha256").update("jpeg bytes").digest("hex"));
    assert.equal(createReport("no evidence", ["node", "x.mjs"]).preview("x", { jpeg: "AA==" }), null);
  } finally {
    console.log = log;
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("the preview size check requires the rendered crop, its source request and matching JPEG dimensions", () => {
  const pixels = { w: 534, h: 800 };
  const crop = { width: 534, height: 800, requested_size: 2000, scaled_by_server: false };
  const expected = { edge: 800, requested_size: 2000, scaled_by_server: false };
  assert.ok(previewAtEdge(pixels, crop, expected));
  assert.ok(!previewAtEdge(pixels, { ...crop, scaled_by_server: true }, expected));
  assert.ok(!previewAtEdge(pixels, { ...crop, requested_size: 2048 }, expected));
  assert.ok(!previewAtEdge(pixels, { ...crop, width: 535 }, expected));
  assert.ok(!previewAtEdge({ w: 534, h: 801 }, { ...crop, height: 801 }, expected));
});

test("renders compare by their mean level difference, the same rendering within one level on any route", () => {
  const grid = (levels) => ({
    width: 2,
    height: 1,
    data: Uint8Array.from(levels.flatMap((level) => [level, level, level, 255])),
  });
  const exportRender = { route: "export", pixels: "a", grid: grid([100, 100]) };
  for (const [other, expected] of [
    [
      { route: "export", pixels: "b", grid: grid([101, 100]) },
      { mean_level_difference: 0.5, same: true },
    ],
    [
      { route: "export", pixels: "b", grid: grid([100, 103]) },
      { mean_level_difference: 1.5, same: false },
    ],
    [
      { route: "private", pixels: "b", grid: grid([101, 101]) },
      { mean_level_difference: 1, same: true },
    ],
    [
      { route: "private", pixels: "b", grid: grid([100, 103]) },
      { mean_level_difference: 1.5, same: false },
    ],
    [
      { route: "export", pixels: "a", grid: grid([100, 100]) },
      { mean_level_difference: 0, same: true },
    ],
    [
      { route: "export", pixels: "a", grid: { ...grid([100]), width: 1 } },
      { mean_level_difference: Infinity, same: false },
    ],
  ])
    assert.deepEqual(compareRenderings(exportRender, other), expected);
});

test("a region cut keeps Lightroom's pixels up to the requested edge or is resampled once to exactly that edge", () => {
  const expected = { edge: 864, minEdge: 800, requested_size: 2000 };
  const cut = { width: 820, height: 547, requested_size: 2000, scaled_by_server: false };
  const scaled = { width: 864, height: 576, requested_size: 2000, scaled_by_server: true };
  assert.ok(regionAtEdge({ w: 820, h: 547 }, cut, expected));
  assert.ok(regionAtEdge({ w: 800, h: 534 }, { ...cut, width: 800, height: 534 }, expected));
  assert.ok(regionAtEdge({ w: 864, h: 576 }, { ...cut, width: 864, height: 576 }, expected));
  assert.ok(!regionAtEdge({ w: 799, h: 533 }, { ...cut, width: 799, height: 533 }, expected));
  assert.ok(!regionAtEdge({ w: 865, h: 577 }, { ...cut, width: 865, height: 577 }, expected));
  assert.ok(regionAtEdge({ w: 864, h: 576 }, scaled, expected));
  assert.ok(!regionAtEdge({ w: 863, h: 575 }, { ...scaled, width: 863, height: 575 }, expected));
  assert.ok(!regionAtEdge({ w: 801, h: 534 }, { ...scaled, width: 801, height: 534 }, expected));
  assert.ok(!regionAtEdge({ w: 864, h: 576 }, { ...scaled, scaled_by_server: undefined }, expected));
  assert.ok(!regionAtEdge({ w: 864, h: 576 }, { ...scaled, requested_size: 1728 }, expected));
});

test("batch previews may scale a larger source but the 2048 px render must keep its own edge", () => {
  const batch = { width: 2000, height: 1333, requested_size: 2000, scaled_by_server: true };
  const expected = { maxEdge: 2000, requested_size: 2000 };
  assert.ok(previewAtEdge({ w: 2000, h: 1333 }, batch, expected));
  assert.ok(previewAtEdge({ w: 1999, h: 1333 }, { ...batch, width: 1999 }, expected));
  assert.ok(!previewAtEdge({ w: 2001, h: 1333 }, { ...batch, width: 2001 }, expected));
  assert.ok(!previewAtEdge({ w: 2000, h: 1333 }, { ...batch, requested_size: 1728 }, expected));
  assert.ok(previewAtEdge({ w: 2048, h: 1365 }, { width: 2048, height: 1365 }, { edge: 2048 }));
  assert.ok(!previewAtEdge({ w: 2000, h: 1333 }, { width: 2000, height: 1333 }, { edge: 2048 }));
});

test("JPEG quantisation tables are read from every DQT segment", () => {
  const table = (id, value) => [id, ...Array(64).fill(value)];
  const segment = (body) => [0xff, 0xdb, (body.length + 2) >> 8, (body.length + 2) & 0xff, ...body];
  const jpeg = Buffer.from([
    0xff,
    0xd8,
    ...segment(table(0, 1)),
    ...segment([...table(1, 2), ...table(2, 3)]),
    0xff,
    0xda,
    0,
    2,
    0xff,
    0xd9,
  ]);

  assert.deepEqual(
    jpegQuantTables(jpeg).map(({ id, precision, values }) => [id, precision, values.length, values[0]]),
    [
      [0, 8, 64, 1],
      [1, 8, 64, 2],
      [2, 8, 64, 3],
    ],
  );
});

test("the export mark is read from the photo's image attributes row", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-catalog-"));
  const catalog = path.join(directory, "t.lrcat");
  try {
    execFileSync("sqlite3", [
      catalog,
      "create table AgLibraryImageAttributes (id_local integer, image integer, lastExportTimestamp, lastPublishTimestamp); insert into AgLibraryImageAttributes values (1, 10, 0.0, 0.0), (2, 11, 816176651.5, 0.0);",
    ]);
    assert.equal(lastExportTimestamp(catalog, 10), 0);
    assert.equal(lastExportTimestamp(catalog, 11), 816176651.5);
    assert.equal(lastExportTimestamp(catalog, 12), null);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("a held modal records whether it was still listed when the call settled", async () => {
  const failure = { title: "Export", text: "could not be written", buttons: ["OK"] };
  const other = { title: "Note", text: "unrelated", buttons: ["OK"] };
  const isTarget = (window) => window.title === "Export";
  const timing = { holdMs: 200, pollMs: 5 };
  const cases = [
    { name: "settles alone while it is open", settlesAfterMs: 20, result: "alone", pressed: [], open: true },
    {
      name: "closes by itself before the call settles",
      closesAfterMs: 20,
      settlesAfterMs: 60,
      result: "alone",
      pressed: [],
      open: false,
    },
    {
      name: "a press closes it and the call settles",
      pressCloses: true,
      result: "after press",
      pressed: ["Export"],
      open: false,
    },
    {
      name: "a press leaves it listed and the call settles",
      pressCloses: false,
      result: "after press",
      pressed: ["Export"],
      open: true,
    },
  ];
  for (const scenario of cases) {
    let open = [failure, other];
    let release;
    const call = new Promise((resolve) => {
      release = resolve;
    });
    if (scenario.settlesAfterMs !== undefined) setTimeout(() => release("alone"), scenario.settlesAfterMs);
    if (scenario.closesAfterMs !== undefined)
      setTimeout(() => {
        open = open.filter((candidate) => candidate !== failure);
      }, scenario.closesAfterMs);
    const pressed = [];
    const press = async (window) => {
      pressed.push(window.title);
      if (scenario.pressCloses) open = open.filter((candidate) => candidate !== window);
      release("after press");
    };
    const watched = await watchModalsWhile(call, isTarget, { ...timing, list: () => open, press });
    assert.equal(watched.result, scenario.result, scenario.name);
    assert.deepEqual(pressed, scenario.pressed, scenario.name);
    const [held, unheld] = watched.modals;
    assert.deepEqual(
      { title: held.title, held: held.held, settled_while_open: held.settled_while_open },
      { title: "Export", held: true, settled_while_open: scenario.open },
      scenario.name,
    );
    assert.deepEqual(
      {
        title: unheld.title,
        held: unheld.held,
        pressed_at_seconds: unheld.pressed_at_seconds,
        settled_while_open: unheld.settled_while_open,
      },
      { title: "Note", held: false, pressed_at_seconds: null, settled_while_open: undefined },
      scenario.name,
    );
    if (scenario.pressed.length === 0) assert.equal(held.pressed_at_seconds, null, scenario.name);
    else assert.ok(held.pressed_at_seconds >= timing.holdMs / 1000, scenario.name);
  }
});

test("fixtures to import are those the marker does not list and those whose listed photo the catalog no longer holds", () => {
  const files = ["pano", "chart80", "people_photo"].map((key) => ({ key, source: `/fixtures/${key}` }));
  const marker = { fixtures: { pano: { id: 535 }, chart80: { id: 49 } } };
  assert.deepEqual(
    fixturesToImport(files, marker, []).map(({ key }) => key),
    ["people_photo"],
  );
  assert.deepEqual(
    fixturesToImport(files, marker, ["535"]).map(({ key }) => key),
    ["pano", "people_photo"],
  );
});

test("measureChange returns once the render after the change is stable, without waiting out the settle time", async () => {
  const flat = (level) => ({ w: 4, h: 4, L: new Float32Array(16).fill(level) });
  let changed = false;
  const fetch = async () => (changed ? flat(0.8) : flat(0.2));
  const started = Date.now();
  const { before, after } = await measureChange(
    {},
    "1",
    async () => {
      changed = true;
    },
    { settleMs: 1500, pauseMs: 20, fetch },
  );
  assert.ok(Math.abs(before.L[0] - 0.2) < 1e-6);
  assert.ok(Math.abs(after.L[0] - 0.8) < 1e-6);
  assert.ok(Date.now() - started < 1500, `took ${Date.now() - started} ms`);
});

test("measureChange still waits the settle time for a change that never shows", async () => {
  const flat = { w: 4, h: 4, L: new Float32Array(16).fill(0.2) };
  const started = Date.now();
  const { after } = await measureChange({}, "1", async () => {}, {
    settleMs: 300,
    pauseMs: 20,
    fetch: async () => flat,
  });
  assert.ok(Math.abs(after.L[0] - 0.2) < 1e-6);
  assert.ok(Date.now() - started >= 300);
});

test("measureChange polls until the change it is told to expect shows and reports when it landed", async () => {
  const flat = (level) => ({ w: 4, h: 4, L: new Float32Array(16).fill(level) });
  const started = Date.now();
  const fetch = async () => flat(Date.now() - started >= 200 ? 0.8 : Date.now() - started >= 60 ? 0.5 : 0.2);
  const shows = (before, current) => current.L[0] - before.L[0] > 0.5;
  const { after, landedMs } = await measureChange({}, "1", async () => {}, {
    settleMs: 1000,
    shows,
    pauseMs: 20,
    fetch,
  });
  assert.ok(Math.abs(after.L[0] - 0.8) < 1e-6);
  assert.ok(landedMs >= 150 && landedMs < 1000, `landed at ${landedMs}`);
});

test("measureChange reports no landing when the expected change never shows within the settle time", async () => {
  const flat = { w: 4, h: 4, L: new Float32Array(16).fill(0.2) };
  const { landedMs } = await measureChange({}, "1", async () => {}, {
    settleMs: 100,
    shows: () => false,
    pauseMs: 20,
    fetch: async () => flat,
  });
  assert.equal(landedMs, null);
});

test("measureChange with a detail floor passes over equal interim renders softer than the render before the change", async () => {
  const pattern = (amplitude) => ({
    w: 4,
    h: 4,
    L: Float32Array.from({ length: 16 }, (_, i) => 0.5 + ((i + Math.floor(i / 4)) % 2 ? amplitude : -amplitude)),
  });
  let fetches = 0;
  const fetch = async () => {
    fetches += 1;
    return fetches <= 2 ? pattern(0.2) : fetches <= 5 ? pattern(0.01) : pattern(0.15);
  };
  const { after } = await measureChange({}, "1", async () => {}, {
    settleMs: 0,
    shows: () => true,
    pauseMs: 5,
    minDetailRatio: 0.5,
    fetch,
  });
  assert.ok(detailLevel(after) > 0.5 * detailLevel(pattern(0.2)), `accepted detail ${detailLevel(after)}`);
  assert.ok(detailLevel(pattern(0.01)) < 0.1 * detailLevel(pattern(0.2)));
});

test("region mean changes take the region an earlier change moved and average a later change inside and outside it", () => {
  const frame = (values) => ({ w: 4, h: 1, L: Float32Array.from(values) });
  const reference = frame([0.5, 0.5, 0.5, 0.5]);
  const before = frame([0.3, 0.3, 0.5, 0.52]);
  const after = frame([0.32, 0.3, 0.45, 0.52]);
  const changes = regionMeanChanges(reference, before, after);
  assert.equal(changes.region_share, 0.5);
  assert.ok(Math.abs(changes.region_mean_change - 0.01) < 1e-6);
  assert.ok(Math.abs(changes.rest_mean_change + 0.025) < 1e-6);
});

test("the sampled maximum luminance difference reads every seventh pixel", () => {
  const a = { L: new Float32Array(14) };
  const b = { L: Float32Array.from({ length: 14 }, (_, i) => (i === 3 ? 0.9 : i === 7 ? 0.2 : 0)) };
  assert.ok(Math.abs(sampledMaxLuminanceDifference(a, b) - 0.2) < 1e-6);
});

test("pollCatalog returns the read as soon as the expected change shows, without waiting out the window", async () => {
  const started = Date.now();
  let reads = 0;
  const value = await pollCatalog(
    () => ++reads,
    (count) => count >= 3,
    { withinMs: 1500, pollMs: 20 },
  );
  assert.equal(value, 3);
  assert.ok(Date.now() - started < 1500, `took ${Date.now() - started} ms`);
});

test("pollCatalog waits the whole window for a change that never shows and returns the last read", async () => {
  const started = Date.now();
  let reads = 0;
  const value = await pollCatalog(
    () => ++reads,
    () => false,
    { withinMs: 300, pollMs: 20 },
  );
  assert.ok(Date.now() - started >= 300);
  assert.ok(value > 1, `read ${value} times`);
});

test("a proof's evidence records when it started and when it finished", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-proof-"));
  const file = path.join(directory, "a.json");
  const log = console.log;
  const exitCode = process.exitCode;
  const times = [new Date("2026-11-16T07:00:00.000Z"), new Date("2026-11-16T07:02:30.000Z")];
  console.log = () => {};
  try {
    const report = createReport("timed", ["node", "x.mjs", "--evidence", file], () => times.shift());
    report.check("one", true);
    report.finish();
    const evidence = JSON.parse(fs.readFileSync(file, "utf8"));
    assert.equal(evidence.started_at, "2026-11-16T07:00:00.000Z");
    assert.equal(evidence.finished_at, "2026-11-16T07:02:30.000Z");
    assert.equal(evidence.seconds, 150);
  } finally {
    console.log = log;
    process.exitCode = exitCode;
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("absent fixtures come from a metadata answer that settled, and a failed lookup is an error, not an empty list", () => {
  assert.deepEqual(absentFixtureIds({ outcome: "done", envelope: { outcome: "done" } }), []);
  assert.deepEqual(absentFixtureIds({ outcome: "partial", envelope: { outcome: "partial", not_found: ["535"] } }), [
    "535",
  ]);
  assert.deepEqual(
    absentFixtureIds({ outcome: "failed", envelope: { outcome: "failed", not_found: ["535", "536"] } }),
    ["535", "536"],
  );
  assert.throws(
    () => absentFixtureIds({ outcome: "failed", envelope: { outcome: "failed", error: "bridge timed out" } }),
    /bridge timed out/,
  );
  assert.throws(
    () => absentFixtureIds({ outcome: "unknown", envelope: { outcome: "unknown", error: "no answer" } }),
    /no answer/,
  );
});
