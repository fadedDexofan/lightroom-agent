import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runModes } from "../white-balance-modes.mjs";

const fixture = (name) =>
  readFileSync(new URL("../../../../measure-image/fixtures/" + name, import.meta.url)).toString("base64");
const original = fixture("lines.jpg");
const other = fixture("saturated-444.jpg");
const subsampled = fixture("lines-444.jpg");
const ids = { source: "1", target: "2", stale: "3", jpeg: "4", dng: "5" };
const raw = { WhiteBalance: "As Shot", Temperature: 4900, Tint: 8, Exposure2012: 0 };
const rendered = { WhiteBalance: "As Shot", IncrementalTemperature: 0, IncrementalTint: 0 };
const automatic = { WhiteBalance: "Auto", Temperature: 7500, Tint: 10, AutoWhiteVersion: 42, Exposure2012: 0 };
const done = (data) => ({ outcome: "done", data, envelope: { outcome: "done", data } });

async function run(fault, probe, { rows = new Map(), calls = [] } = {}) {
  const photos = new Map([
    ["1", { ...raw, Temperature: 5700, Tint: 15 }],
    ["2", raw],
    ["3", { ...raw, Temperature: 6000, Tint: 5 }],
    ["4", rendered],
    ["5", fault === "used DNG" ? { WhiteBalance: "Custom", IncrementalTemperature: 3, IncrementalTint: -1 } : rendered],
  ]);
  const removed = new Set();
  const history = new Map();
  let presetRemoved = false;
  let pending;
  let next = 6;
  let renders = 0;
  const session = {
    async tool(name, args) {
      calls.push(args.develop ? "temporary render" : name);
      const id = args.photo_ids?.[0];
      const photo = photos.get(id);
      switch (name) {
        case "create_virtual_copies": {
          const copy = String(next++);
          const master = id === "3" ? "2" : id;
          photos.set(copy, { ...photo });
          return done({ copies: [{ copy_photo_id: copy, master_photo_id: master }] });
        }
        case "remove_photos_from_catalog":
          if (fault === "lost removal") throw new Error("lost removal reply");
          if (fault === "unknown removal")
            return { outcome: "unknown", envelope: { outcome: "unknown", error: "check selection" } };
          if (fault === "short removal") {
            const answer = done({ removed: 2 });
            return { ...answer, text: JSON.stringify(answer.envelope) };
          }
          for (const copy of args.photo_ids) removed.add(copy);
          return done({ removed: args.photo_ids.length });
        case "get_develop_settings":
          if (pending === id)
            return {
              outcome: "partial",
              data: { photos: [{ settings: { WhiteBalance: "As Shot" }, unavailable: ["Temperature", "Tint"] }] },
            };
          return done({ photos: [{ photo_id: id, settings: { ...photo } }] });
        case "set_develop_settings": {
          if (probe) {
            let error =
              "cancelled. Please request As Shot again. written before this stopped: Set White Balance Custom";
            photos.set(id, { ...photo, WhiteBalance: "Custom" });
            if (probe === "after" && fault !== "wrong ledger") {
              error =
                "Please read the photo before any retry. written before this stopped: Set White Balance Custom, Set White Balance As Shot";
              photos.set(id, raw);
            }
            return { outcome: "unknown", envelope: { error } };
          }
          const settings = args.settings;
          if (settings.WhiteBalance === "Auto") {
            photos.set(id, photo.Temperature === 5700 ? { ...automatic, Temperature: 7000 } : automatic);
          } else if (settings.WhiteBalance === "As Shot") {
            if (photo.IncrementalTint !== undefined)
              photos.set(id, fault === "stray pair" ? { ...rendered, Tint: 1 } : rendered);
            else photos.set(id, raw);
          } else
            photos.set(id, {
              ...photo,
              ...settings,
              WhiteBalance:
                settings.IncrementalTint === undefined ? (settings.WhiteBalance ?? photo.WhiteBalance) : "Custom",
            });
          history.set(
            id,
            fault === "one step"
              ? [{ name: "Set White Balance As Shot" }]
              : [{ name: "Set White Balance Custom" }, { name: "Set White Balance " + settings.WhiteBalance }],
          );
          return done({});
        }
        case "set_develop_settings_batch":
          if (fault !== "stale") photos.set(args.photos[0].photo_id, raw);
          return done({ results: [{ photo_id: args.photos[0].photo_id }] });
        case "copy_develop_settings": {
          const source = photos.get(args.source_photo_id);
          if (args.dry_run)
            return done({
              changed_targets: 1,
              details: [
                {
                  id,
                  derived_on_write: ["Temperature", "Tint"],
                  changes: [
                    { key: "WhiteBalance", before: "Custom", after: source.WhiteBalance },
                    ...(fault === "predicted" ? [{ key: "Tint", after: 15 }] : []),
                    ...(fault === "foreign source" ? [{ key: "AutoLateralCA", after: 1 }] : []),
                  ],
                },
              ],
            });
          photos.set(id, fault === "foreign pair" ? source : source.WhiteBalance === "Auto" ? automatic : raw);
          return done({ copied: 1 });
        }
        case "create_develop_preset":
          return done({
            name: fault === "foreign preset" ? "someone else" : args.preset_name,
            file: "preset",
            uuid: "uuid",
          });
        case "get_develop_preset":
          return done({ settings: fault === "preset values" ? raw : { WhiteBalance: "As Shot" } });
        case "apply_develop_preset":
          pending = id;
          return done({});
        case "list_spots":
          pending = undefined;
          photos.set(id, raw);
          return done({});
        case "render_photo": {
          if (args.develop && fault === "lost render") throw new Error("lost render reply");
          if (fault === "mutated source" && args.develop) photos.set(id, raw);
          const namedControl = ++renders === 2;
          const different = fault === "pixels" && args.develop && id !== "2";
          const jpeg =
            different || (fault === "changed control" && namedControl)
              ? other
              : fault === "sub-level control" && namedControl
                ? subsampled
                : original;
          const data = {
            photo_id: id,
            route: args.develop && fault !== "wrong route" ? "temporary_copy" : "private",
            left_on_photo: [],
            width: different ? 1088 : 1024,
            height: different ? 816 : 768,
            bytes: Buffer.byteLength(jpeg, "base64"),
            jpeg_quality: 80,
          };
          const image = { type: "image", mimeType: "image/jpeg", data: jpeg };
          if (args.develop && fault === "unknown render") {
            const envelope = {
              outcome: "unknown",
              data,
              error: "1 with an unknown outcome (read their state before retrying)",
              unknown: [
                { photo_id: id, copy_photo_id: "99", reason: "Temporary copy 99 removal sent but not confirmed" },
              ],
            };
            return { outcome: envelope.outcome, data, envelope, image };
          }
          return { ...done(data), image };
        }
        default:
          throw new Error("Unexpected " + name);
      }
    },
  };
  await runModes(
    {
      session,
      history: async (id) => history.get(id) ?? [],
      cleanupPreset: () => (presetRemoved = true),
      report: {
        preview() {},
        check(label, passed, detail) {
          rows.set(label, { passed, detail });
        },
      },
    },
    { ...ids, probe },
  );
  return { rows, removed, presetRemoved };
}

test("settles an unavailable preset pair in Develop and cleans up only the new copies and preset", async () => {
  const { rows, removed, presetRemoved } = await run();
  assert.equal(rows.size, 13);
  for (const [label, row] of rows) {
    assert.equal(row.passed, true, label + " " + row.detail.error);
    for (const id of row.detail.copies) assert.ok(removed.has(id) && Number(id) > 5);
  }
  assert.equal(presetRemoved, true);
  assert.deepEqual(rows.get("preset").detail.after, raw);
  for (const label of ["named", "full", "Auto", "repair setter", "repair batch", "repair copy", "repair render"]) {
    const routes = rows.get(label).detail.renders.map(({ route }) => route);
    assert.deepEqual(routes, label === "repair render" ? ["temporary_copy", "temporary_copy"] : ["private", "private"]);
  }
});

for (const [fault, label] of [
  ["foreign pair", "named"],
  ["predicted", "full"],
  ["preset values", "preset"],
  ["stale", "repair batch"],
  ["one step", "healthy"],
  ["stray pair", "incremental DNG"],
  ["pixels", "repair render"],
  ["changed control", "named"],
  ["wrong route", "repair render"],
  ["mutated source", "repair render"],
  ["foreign preset", "preset"],
  ["wrong ledger", "interrupted after"],
]) {
  test("retains evidence for " + fault, async () => {
    const { rows, removed, presetRemoved } = await run(fault, fault === "wrong ledger" ? "after" : undefined);
    const row = rows.get(label);
    assert.equal(row.passed, false, label);
    for (const id of row.detail.copies) assert.ok(!removed.has(id));
    if (label === "preset") assert.equal(presetRemoved, false);
  });
}

test("accepts a named copy whose render differs from its control's by less than a level on average", async () => {
  const { rows, removed } = await run("sub-level control");
  const row = rows.get("named");
  assert.equal(row.passed, true, row.detail.error);
  const [target, control] = row.detail.renders;
  assert.equal(target.route, control.route);
  assert.notEqual(target.pixels, control.pixels);
  const [{ ids: compared, mean_level_difference: difference }] = row.detail.comparisons;
  assert.deepEqual(compared, [target.id, control.id]);
  assert.ok(difference > 0 && difference < 1, String(difference));
  for (const id of row.detail.copies) assert.ok(removed.has(id));
});

for (const [fault, label, reason] of [
  ["foreign source", "full", /^fixture: a full copy from --source would also change AutoLateralCA;/],
  [
    "used DNG",
    "incremental DNG",
    /^fixture: --dng must be an increment-storing DNG still at As Shot 0\/0.*reads Custom 3\/-1$/,
  ],
]) {
  test("names the fixture the " + label + " row needs before writing to its copy", async () => {
    const { rows, removed } = await run(fault);
    const row = rows.get(label);
    assert.equal(row.passed, false);
    assert.match(row.detail.error, reason);
    for (const id of row.detail.copies) assert.ok(!removed.has(id));
    assert.equal(row.detail[label === "full" ? "result" : "after"], undefined);
  });
}

for (const [fault, label, action, reason] of [
  ["unknown removal", "named", "remove_photos_from_catalog", /check selection/],
  ["lost removal", "named", "remove_photos_from_catalog", /lost removal reply/],
  ["short removal", "named", "remove_photos_from_catalog", /confirmed 2 of 3/],
  ["unknown render", "repair render", "temporary render", /Temporary copy 99 removal sent but not confirmed/],
  ["lost render", "repair render", "temporary render", /lost render reply/],
]) {
  test("records the failure and makes no further catalog calls after " + fault, async () => {
    const rows = new Map();
    const calls = [];
    await assert.rejects(run(fault, undefined, { rows, calls }), /Unconfirmed removal/);
    const index = calls.indexOf(action);
    assert.ok(index >= 0);
    assert.deepEqual(calls.slice(index + 1), []);
    const row = rows.get(label);
    assert.equal(row.passed, false);
    assert.ok(row.detail.copies.length);
    assert.match(row.detail.error, reason);
  });
}

for (const probe of ["before", "after"]) {
  test("checks the interrupted reply and reads the photo " + probe + " submission", async () => {
    const { rows } = await run(undefined, probe);
    const row = rows.get("interrupted " + probe);
    assert.equal(row.passed, true, row.detail.error);
    assert.equal(row.detail.after.WhiteBalance, probe === "before" ? "Custom" : "As Shot");
  });
}
