import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { isDeepStrictEqual } from "node:util";
import { changedKeys, refreshNamed, runCollateral } from "../ai-collateral.mjs";

const PRESET_NAME = "LRAGENT ai collateral 1";
const SUBJECT = [{ CorrectionID: "S", CorrectionMasks: [{ What: "Mask/Image", MaskSubType: 1, MaskDigest: "d" }] }];
const OUTDATED_REASON =
  "Lightroom reports that this photo's AI settings are out of date. Exporting it could wait on an AI update";
const done = (data, warnings = [], extra = {}) => ({
  outcome: "done",
  data,
  ...extra,
  envelope: { outcome: "done", data, warnings },
});
const failedItem = (id, reason) => ({
  outcome: "failed",
  envelope: { outcome: "failed", error: "1 failed", failed: [{ photo_id: id, reason }] },
});
const refresh = (id, keys) =>
  `Photo ${id}: Update AI Settings also changed ${keys.map((key) => key + " (was a table, now a table)").join(", ")}` +
  " on the photo, which is not rolled back";
const reading = (settings, unavailable = []) => ({ settings, unavailable });
const CALL_MS = 500;
const SLOW_RENDER_MS = 3_450;

function simulate(fault, folder, clock) {
  const photos = new Map([
    ["1", { settings: { Exposure2012: 0.3, LensBlur: { Depth: 1 } }, outdated: false }],
    ["2", { settings: { Exposure2012: 0, LensBlur: { Depth: 1 }, FilterList: { old: true } }, outdated: true }],
  ]);
  if (fault?.startsWith("adaptive")) photos.get("2").settings.AILook = [1];
  const staleLabel = { "stale As Shot": "As Shot", "stale Auto": "Auto", "mode write named": "As Shot" }[fault];
  if (staleLabel) Object.assign(photos.get("2").settings, { WhiteBalance: staleLabel, Temperature: 6000, Tint: 5 });
  const calls = [];
  const removed = [];
  let next = 100;
  const preset = { MaskGroupBasedCorrections: SUBJECT };
  const refreshed = (photo) => {
    if (!photo.outdated && !photo.staleDepth) return [];
    photo.outdated = false;
    photo.staleDepth = false;
    photo.settings.LensBlur = { Depth: 2 };
    const keys = ["LensBlur"];
    if (photo.settings.AILook) {
      photo.settings.AILook = [2];
      keys.push("AILook");
    }
    if (photo.settings.FilterList) {
      photo.settings.FilterList = { fresh: true };
      keys.push("FilterList");
    }
    return keys.sort();
  };
  const visible = (photo) => {
    if (photo.fill && clock.now() >= photo.fill.at) {
      Object.assign(photo.settings, photo.fill.settings);
      photo.fill = null;
    }
    return photo;
  };
  const session = {
    async tool(tool, args) {
      await clock.sleep(CALL_MS);
      calls.push(tool);
      const id = args.photo_ids?.[0];
      const photo = photos.get(id);
      switch (tool) {
        case "create_virtual_copies": {
          const copy = String(next++);
          const edited = fault === "own write named" && args.copy_name.endsWith("copy source");
          photos.set(copy, {
            settings: { ...structuredClone(photo.settings), ...(edited ? { Exposure2012: 0.9 } : {}) },
            outdated: photo.outdated && fault !== "reads current",
            staleDepth: ["twin unnamed", "render omits", "render refreshes"].includes(fault),
          });
          return done({ copies: [{ master_photo_id: id, copy_photo_id: copy }] });
        }
        case "render_photo": {
          if (!args.develop) {
            if (fault === "refused otherwise" && photo.outdated) return failedItem(id, "the catalog is busy");
            if (photo.outdated) return failedItem(id, OUTDATED_REASON);
            if (fault === "late fill") {
              await clock.sleep(SLOW_RENDER_MS);
              photo.fill = { at: clock.now() + 3_000, settings: { PointColors: [{ Hue: 0 }] } };
            }
            return done({});
          }
          if (fault === "render changed source") photo.settings.Exposure2012 = 3;
          const keys =
            fault === "render differs"
              ? ["FilterList"]
              : ["twin unnamed", "render refreshes"].includes(fault)
                ? ["LensBlur"]
                : [];
          return done({ route: "temporary_copy" }, keys.length ? [refresh("900", keys)] : [], {
            image: { data: "jpeg" },
          });
        }
        case "get_develop_settings": {
          const { settings, unavailable = [] } = visible(photo);
          const row = unavailable.length ? { unavailable } : {};
          if (!args.keys)
            return done({
              photos: [
                { photo_id: id, ...row, keys: [...Object.keys(settings), ...unavailable].map((name) => ({ name })) },
              ],
            });
          return done({
            photos: [
              {
                photo_id: id,
                ...row,
                settings: Object.fromEntries(
                  args.keys.filter((key) => key in settings).map((key) => [key, settings[key]]),
                ),
              },
            ],
          });
        }
        case "create_mask": {
          photo.settings.MaskGroupBasedCorrections = SUBJECT;
          const keys = refreshed(photo);
          if (keys.length && fault === "missing name") photo.settings.Exposure2012 = 2;
          if (keys.length && fault === "unchanged named") keys.push("Exposure2012");
          if (keys.length && fault === "materialises") {
            photo.settings.PointColors = [];
            delete photo.settings.Exposure2012;
            photo.unavailable = ["Exposure2012"];
          }
          return done({ mask_id: "S" }, keys.length ? [refresh(id, keys)] : []);
        }
        case "create_develop_preset":
          fs.writeFileSync(path.join(folder, args.preset_name + ".lrtemplate"), "s = {}");
          return done({ uuid: "U", file: path.join(folder, args.preset_name + ".lrtemplate") });
        case "get_develop_preset":
          return done({ settings: preset });
        case "copy_develop_settings": {
          const source = photos.get(args.source_photo_id).settings;
          const planned = Object.keys(source).filter(
            (key) => !["FilterList", "AILook"].includes(key) && !isDeepStrictEqual(source[key], photo.settings[key]),
          );
          const mode = ["As Shot", "Auto"].includes(source.WhiteBalance) ? source.WhiteBalance : undefined;
          if (args.dry_run) {
            const changes = planned.map((key) => ({ key }));
            if (fault === "profile pasted") changes.push({ key: "profile" });
            const derived = mode ? { derived_on_write: ["Temperature", "Tint"] } : {};
            return fault === "plan unlisted"
              ? done({ dry_run: true, details: [], detail_truncated: true })
              : done({ dry_run: true, details: [{ id, changes, ...derived }], detail_truncated: false });
          }
          for (const key of planned) photo.settings[key] = structuredClone(source[key]);
          if (mode) Object.assign(photo.settings, { Temperature: 4950, Tint: 12 });
          if (mode === "Auto") photo.settings.AutoWhiteVersion = 134348800;
          const keys = photo.outdated ? ["FilterList"] : [];
          if (keys.length) photo.settings.FilterList = { fresh: true };
          if (photo.outdated && photo.settings.AILook) {
            photo.settings.AILook = [2];
            if (fault !== "adaptive omitted") keys.unshift("AILook");
          }
          if (fault === "own write named") keys.push("Exposure2012");
          if (fault === "mode write named") keys.push("Temperature");
          if (fault === "copy omits") keys.length = 0;
          photo.outdated = false;
          return done({ copied: 1, computed: [id] }, keys.length ? [refresh(id, keys)] : []);
        }
        case "apply_develop_preset": {
          Object.assign(photo.settings, structuredClone(preset));
          const keys = refreshed(photo);
          if (fault === "preset omits" || fault === "twin unnamed") keys.length = 0;
          return done({ applied: 1 }, keys.length ? [refresh(id, keys)] : []);
        }
        case "remove_photos_from_catalog":
          removed.push(...args.photo_ids);
          return done({ removed: args.photo_ids.length });
        default:
          throw new Error("unexpected tool " + tool);
      }
    },
  };
  return { session, calls, removed };
}

async function run(fault, ids = { current: "1", outdated: "2" }) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "ai-collateral-"));
  const checks = [];
  const report = { check: (label, passed, detail) => checks.push({ label, passed, detail }) };
  let time = 1;
  const clock = {
    now: () => time,
    sleep: async (ms) => {
      time += ms;
    },
  };
  const world = simulate(fault, folder, clock);
  try {
    const outcome = await runCollateral(world.session, report, ids, { presetFolder: folder, ...clock });
    const presetLeft = fs.existsSync(path.join(folder, PRESET_NAME + ".lrtemplate"));
    return { ...world, checks, outcome, presetLeft };
  } finally {
    fs.rmSync(folder, { recursive: true, force: true });
  }
}

const byLabel = (checks, start) => checks.find((check) => check.label.startsWith(start));

test("names each refreshed key and passes every row on an outdated photo", async () => {
  const { checks, outcome, removed, presetLeft } = await run();
  assert.deepEqual(
    checks.map((check) => [check.label, check.passed, check.detail.exercised]),
    [
      ["subject source and preset", true, undefined],
      ["create_mask on an outdated copy", true, true],
      ["full copy_develop_settings on an outdated copy", true, true],
      ["apply_develop_preset on an outdated copy", true, true],
      ["render_photo temporary preset on a current copy", true, false],
    ],
  );
  assert.deepEqual(byLabel(checks, "create_mask").detail.named, ["FilterList", "LensBlur"]);
  assert.deepEqual(byLabel(checks, "full copy").detail.named, ["FilterList"]);
  assert.deepEqual(byLabel(checks, "apply_develop_preset").detail.named, ["FilterList", "LensBlur"]);
  assert.match(byLabel(checks, "render_photo").detail.unverified, /only its twin/);
  assert.deepEqual(outcome.kept, []);
  assert.equal(outcome.preset_removed, true);
  assert.equal(presetLeft, false);
  assert.equal(removed.length, 7);
});

test("passes the render row when the twin and the render name the same refresh", async () => {
  const { checks } = await run("render refreshes");
  const check = byLabel(checks, "render_photo");
  assert.equal(check.passed, true);
});

for (const [name, ids, fault, reason] of [
  ["no outdated photo given", { current: "1" }, undefined, "no --outdated photo was given"],
  ["a copy that reads current", undefined, "reads current", "reads current, so no outdated photo was made"],
]) {
  test("records the writer rows as not exercised for " + name, async () => {
    const { checks } = await run(fault, ids);
    for (const label of ["create_mask", "full copy", "apply_develop_preset"]) {
      const check = byLabel(checks, label);
      assert.equal(check.passed, true);
      assert.equal(check.detail.exercised, false);
      assert.match(check.detail.reason, new RegExp(reason));
    }
  });
}

test("does not count an emptied table or an unavailable value as a refresh the warning leaves out", async () => {
  const { checks } = await run("materialises");
  const check = byLabel(checks, "create_mask");
  assert.equal(check.passed, true, check.detail.error);
  assert.deepEqual(check.detail.named, ["FilterList", "LensBlur"]);
});

test("names an Adaptive profile refresh the copy does not write, equal to the source's own refresh", async () => {
  const { checks } = await run("adaptive");
  const check = byLabel(checks, "full copy");
  assert.equal(check.passed, true, check.detail.error);
  assert.deepEqual(check.detail.named, ["AILook", "FilterList"]);
});

for (const label of ["As Shot", "Auto"]) {
  test(`counts a copy's ${label} mode repair over a stale label as the copy's own write`, async () => {
    const { checks } = await run("stale " + label);
    const check = byLabel(checks, "full copy");
    assert.equal(check.passed, true, check.detail.error);
    assert.deepEqual(check.detail.named, ["FilterList"]);
  });
}

test("takes each fresh copy's baseline after the default fill a slow render started", async () => {
  const { checks } = await run("late fill");
  const check = byLabel(checks, "render_photo");
  assert.equal(check.passed, true, check.detail.error);
});

for (const [fault, row, message] of [
  ["unchanged named", "create_mask", "names Exposure2012, which the reads show unchanged"],
  ["missing name", "create_mask", "leaves out Exposure2012, which changed"],
  ["own write named", "full copy", "names Exposure2012, which the call itself wrote"],
  ["mode write named", "full copy", "names Temperature, which the call itself wrote"],
  ["copy omits", "full copy", "leaves out FilterList, which changed"],
  ["adaptive omitted", "full copy", "leaves out AILook, which changed"],
  ["profile pasted", "full copy", "the dry run pastes a profile onto a copy of the same photo"],
  ["plan unlisted", "full copy", "the dry run lists no detail for the target"],
  ["preset omits", "apply_develop_preset", "leaves out FilterList, LensBlur, which changed"],
  ["twin unnamed", "render_photo", "twin apply: the warning leaves out LensBlur, which changed"],
  ["render omits", "render_photo", "name different refreshed keys"],
  ["render differs", "render_photo", "name different refreshed keys"],
  ["render changed source", "render_photo", "render_photo changed its source"],
  ["refused otherwise", "create_mask", "refused photo [0-9]+ for another reason: the catalog is busy"],
]) {
  test("fails the row and keeps its evidence when " + fault, async () => {
    const { checks, outcome, presetLeft } = await run(fault);
    const check = byLabel(checks, row);
    assert.equal(check.passed, false);
    assert.match(check.detail.error, new RegExp(message));
    assert.ok(check.detail.copies.length > 0);
    for (const copy of check.detail.copies) assert.ok(outcome.kept.includes(copy), copy);
    const presetKept = ["render_photo", "apply_develop_preset"].includes(row) || fault === "refused otherwise";
    assert.equal(presetLeft, presetKept);
    assert.equal(outcome.preset_removed === undefined, presetKept);
    const source = byLabel(checks, "subject source").detail.copies[0];
    assert.equal(outcome.kept.includes(source), presetKept);
  });
}

test("reads refreshed names from the warning without splitting values", () => {
  const named = refreshNamed(
    [
      "Photo 7: Update AI Settings also changed DepthMapInfo (was a table, now a table), Exposure2012 (was 0, now 1)," +
        " 3 more on the photo, which is not rolled back",
      "Photo 8: Update AI Settings also changed LensBlur (was a table, now a table) on the photo, which is not rolled back",
    ],
    "7",
  );
  assert.deepEqual(named, { keys: ["DepthMapInfo", "Exposure2012"], truncated: true, warnings: 1 });
});

test("does not count masks, the writer stamp or a filled-in As Shot white balance as changes", () => {
  assert.deepEqual(
    changedKeys(
      reading({ WhiteBalance: "As Shot", Version: 1, MaskGroupBasedCorrections: [] }),
      reading({ WhiteBalance: "As Shot", Version: 2, MaskGroupBasedCorrections: SUBJECT, Temperature: 5000, Tint: 3 }),
    ),
    [],
  );
});

test("counts an absent key and an empty table alike and leaves out keys unavailable on either side", () => {
  assert.deepEqual(
    changedKeys(
      reading({ FilterList: {}, IncrementalTint: 0, Exposure2012: 0 }, ["Contrast2012"]),
      reading({ PointColors: [], Exposure2012: 1, Contrast2012: 5 }, ["IncrementalTint"]),
    ),
    ["Exposure2012"],
  );
});
