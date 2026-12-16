import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { encodedCrops } from "../../../../server/dist/catalog/image-codec.js";
import { runReadBack } from "../develop-read-back.mjs";
import { RpcTimeout } from "../lib/mcp.mjs";

const ids = {
  source: "1",
  target: "2",
  custom: "3",
  unresolved: "4",
  presenceSource: "5",
  presenceTarget: "6",
  preset: "external",
  held: "ProcessVersion",
  missing: "GrainSeed",
};
const jpeg = (file) =>
  readFileSync(new URL("../../../../measure-image/fixtures/" + file, import.meta.url)).toString("base64");
const normal = jpeg("lines.jpg");
const corrected = jpeg("saturated.jpg");
const off = jpeg("restart-rows-420.jpg");
const reencoded = async (base64) =>
  (await encodedCrops(Buffer.from(base64, "base64"), { maxBytes: 1 << 24 })).crops[0].jpeg.toString("base64");
const exported = new Map(
  await Promise.all([normal, corrected, off].map(async (data) => [data, await reencoded(data)])),
);
const own = { LensProfileName: "own", LensProfileFilename: "own.lcp", LensProfileDigest: "abc" };
const wide = { LensProfileName: "wide", LensProfileFilename: "wide.lcp", LensProfileDigest: "def" };
const auto = "1,0,0.2,0,1,0,0,0,1";
const target = "1,0,0.1,0,1,0,0,0,1";
const declared = { ProcessVersion: "15.4", GrainSeed: 42 };
const preset = { settings: declared };
const warning = (id) => "Lightroom stores no GrainSeed for photo " + id;
const done = (data, warnings = []) => ({ outcome: "done", data, envelope: { outcome: "done", data, warnings } });

async function simulate(fault, calls = [], wait = {}) {
  const timing = { withinMs: 50, pollMs: 1, readMs: 0, ...wait };
  let now = 0;
  const profileReads = [];
  const uprightReads = [];
  const inputs = {
    1: { ...wide, LensProfileEnable: 1 },
    2: { LensProfileEnable: 0, PerspectiveUpright: 0 },
    3: { LensProfileEnable: 0 },
    4: { LensProfileEnable: 0 },
    5: fault === "unstored source" ? { ProcessVersion: "15.4" } : declared,
    6: { ProcessVersion: "11.0" },
  };
  const profiles = { 2: own, 3: wide };
  const resolving = { 2: "target", 3: "custom" };
  const readsBeforeProfile = (base) =>
    fault === "unresolved " + resolving[base] ? Infinity : fault === "late " + resolving[base] ? 2 : 0;
  const photos = new Map();
  const removed = [];
  const rows = new Map();
  let module = "Develop";
  let label;
  const session = {
    async tool(tool, args, { timeoutMs }) {
      calls.push(tool);
      const id = args.photo_ids?.[0];
      const photo = photos.get(id);
      switch (tool) {
        case "create_virtual_copies": {
          label = args.copy_name.slice(8);
          const copy = String(100 + photos.size);
          photos.set(copy, { base: id, settings: { ...(photo?.settings ?? inputs[id]) } });
          return done({ copies: [{ master_photo_id: id, copy_photo_id: copy }] });
        }
        case "get_photo_preview":
          assert.equal(args.size, 256);
          photo.previewedAt = now;
          if (photo.upright !== undefined && fault !== "unrendered upright")
            photo.uprightAt = { at: now + (timing.uprightAfterMs ?? 0), matrix: photo.upright };
          delete photo.upright;
          if (photo.custom) photo.settings.LensProfileSetup = "Custom";
          delete photo.custom;
          return done({ photos: [{ photo_id: id }] });
        case "get_photo_metadata":
          return done({
            photos: args.photo_ids.map((photo_id) => {
              const tele = photos.get(photo_id).base === "2";
              return { photo_id, file_format: "RAW", camera_model: tele ? "B" : "A", lens: tele ? "tele" : "wide" };
            }),
          });
        case "get_develop_settings": {
          const start = now;
          now += Math.min(timing.readMs, timeoutMs);
          if (photo.uprightAt && now >= photo.uprightAt.at) {
            photo.settings.UprightTransform_1 = photo.uprightAt.matrix;
            delete photo.uprightAt;
          }
          const profileRead = args.keys.join() === "LensProfileName";
          if (profileRead) profileReads.push({ id, start, end: now, deadline: photo.enabledAt + timing.withinMs });
          else if (photo.previewedAt !== undefined)
            uprightReads.push({ id, start, end: now, renderedAt: photo.previewedAt });
          if (timing.readMs > timeoutMs) throw new RpcTimeout("rpc timeout after " + timeoutMs + " ms: tools/call");
          if (
            fault === (profileRead ? "failed profile read" : "failed upright read") &&
            (profileRead || photo.previewedAt !== undefined)
          )
            throw new Error("connection reset");
          if (photo.settings.LensProfileEnable === 1 && !photo.settings.LensProfileName && profiles[photo.base]) {
            const resolved =
              timing.resolveAfterMs === undefined
                ? photo.unresolvedReads-- <= 0
                : now >= photo.enabledAt + timing.resolveAfterMs;
            if (resolved) {
              Object.assign(photo.settings, profiles[photo.base]);
              if (photo.held) photo.settings.LensProfileSetup = "Custom";
            }
          }
          return done({ photos: [{ photo_id: id, settings: { ...photo.settings } }] });
        }
        case "set_develop_settings":
          Object.assign(photo.settings, args.settings);
          if (args.settings.LensProfileEnable === 1) {
            photo.settings.LensProfileSetup ??= "LensDefaults";
            photo.unresolvedReads = readsBeforeProfile(photo.base);
            photo.enabledAt = now;
          }
          if ("LensProfileDistortionScale" in args.settings) {
            if (args.settings.LensProfileEnable === 1) photo.held = true;
            else photo.custom = Boolean(photo.settings.LensProfileName);
          }
          if (args.settings.PerspectiveUpright === 1) {
            photo.upright =
              photo.base === "1" ? auto : photo.settings.LensProfileEnable === 1 ? target : "0.9,0,0.1,0,1,0,0,0,1";
            if (photo.base === "2" && fault === "flat target") photo.upright = "1,0,0,0,1,0,0,0,1";
            if (photo.base === "1" && fault === "near identity") photo.upright = "1.000000001,0,0,0,1,0,0,0,1";
            if (photo.base === "1" && fault === "empty coefficient") photo.upright = "1,,0.2,0,1,0,0,0,1";
          }
          return done({});
        case "apply_guided_upright":
          Object.assign(photo.settings, {
            PerspectiveUpright: 5,
            UprightFourSegmentsCount: fault === "wrong count" ? 2.00001 : 2,
            UprightFourSegments_0: fault === "changed guide" ? "0.22,0.1,0.145,0.9" : "0.22,0.1,0.14,0.9",
            UprightFourSegments_1: "0.78,0.1,0.86,0.9",
            UprightTransform_5: fault === "no correction" ? "1,0,0,0,1,0,0,0,1" : auto,
          });
          return done({
            upright_transform: fault === "wrong Guided matrix" ? target : auto,
            stored_guides: ["0.22000,0.100000,0.14001,0.9000", "0.7800,0.1,0.86,0.90"],
          });
        case "copy_develop_settings": {
          const source = photos.get(args.source_photo_id).settings;
          if (args.dry_run) return done({ setting_totals: { ProcessVersion: 1, GrainSeed: 1 } });
          if (label === "copy") {
            photo.settings.ProcessVersion = "15.4";
            return done({ copied: 1, not_stored: fault === "copy" ? [] : [{ photo_id: id, keys: ["GrainSeed"] }] }, [
              warning(id),
            ]);
          }
          if (label === "Guided" && fault !== "carried Guided") {
            photo.settings.LensProfileEnable = source.LensProfileEnable;
            if (fault === "copied guide") photo.settings.UprightFourSegments_0 = source.UprightFourSegments_0;
            if (fault === "copied count") photo.settings.UprightFourSegmentsCount = 2;
            if (fault === "copied matrix") photo.settings.UprightTransform_5 = auto;
            return done({ copied: 1 }, [
              "UprightTransform_5",
              "A full copy leaves out Guided Upright. Run apply_guided_upright on photo " +
                (fault === "wrong target" ? args.source_photo_id : id),
            ]);
          }
          photo.settings = { ...source };
          if (label === "Auto") {
            if (fault !== "foreign lens") Object.assign(photo.settings, own);
            if (fault !== "foreign matrix") {
              delete photo.settings.UprightTransform_1;
              photo.upright = fault === "equivalent matrix" ? "1.0,0,0.10000001,0,1,0,0,0,1" : target;
            }
            if (fault === "extra matrix") photo.settings.UprightTransform_4 = auto;
          }
          if (label === "Custom" && fault === "lost profile") delete photo.settings.LensProfileFilename;
          return done({ copied: 1 }, [
            "LensProfileName, LensProfileFilename, LensProfileDigest, UprightTransform_1, UprightTransform_5",
          ]);
        }
        case "get_develop_preset":
          return done(preset);
        case "apply_develop_preset":
          photo.settings.ProcessVersion = "15.4";
          return done(
            { applied: 1, not_stored: [{ photo_id: id, keys: ["GrainSeed"] }] },
            fault === "preset" ? [] : [warning(id)],
          );
        case "render_photo": {
          if (args.develop && fault === "unknown render")
            return { outcome: "unknown", envelope: { outcome: "unknown", error: "removal not confirmed" } };
          const cold = fault?.startsWith("cold control") && label === "Guided" && !(photo.base in inputs);
          const route = (args.develop && fault !== "private") || cold ? "temporary_copy" : "private";
          const data =
            fault === "same pixels"
              ? normal
              : photo.settings.PerspectiveUpright
                ? corrected
                : photo.settings.LensProfileEnable
                  ? normal
                  : fault === "sub-level change"
                    ? exported.get(normal)
                    : off;
          const sent = cold
            ? fault === "cold control changed" && data === corrected
              ? normal
              : exported.get(data)
            : data;
          return {
            ...done({ route }, args.develop && fault !== "temporary" ? [warning("400")] : []),
            image: { data: sent },
          };
        }
        case "create_develop_snapshot":
          return done({ results: [{ photo_id: id, snapshot: { id: "snap", name: args.name } }] });
        case "apply_develop_snapshot":
          if (!fault?.includes("snapshot")) photo.settings.Exposure2012 = 1;
          return done(
            { photo_id: id, snapshot_id: "snap" },
            fault === "snapshot warning"
              ? [
                  "No change was visible on photo " +
                    id +
                    ". It already matched the snapshot or Lightroom did not apply it.",
                ]
              : [],
          );
        case "delete_develop_snapshot":
          if (fault === "refused deletion")
            return { outcome: "unknown", envelope: { outcome: "unknown", error: "deletion not confirmed" } };
          return done({});
        case "remove_photos_from_catalog":
          if (fault === "short removal") return done({ removed: 0 });
          removed.push(...args.photo_ids);
          return done({ removed: args.photo_ids.length });
        default:
          throw new Error(tool);
      }
    },
  };
  const report = {
    check(name, passed, evidence) {
      rows.set(name, { passed, at: now, ...evidence });
    },
    preview() {
      return "preview.jpg";
    },
  };
  await runReadBack(session, report, ids, {
    showModule: async (next) => {
      if (fault?.endsWith("no Library") && next === "Library") throw new Error("Library menu item not found");
      const switched = module !== next;
      module = next;
      return { switched };
    },
    profileWait: { withinMs: timing.withinMs, pollMs: timing.pollMs },
    clock: {
      now: () => now,
      sleep: async (ms) => {
        now += ms;
      },
    },
  });
  return { rows, removed, profileReads, uprightReads, module };
}

test("checks target renders, all three presence paths and both snapshot modules", async () => {
  const { rows, removed } = await simulate();
  assert.deepEqual(
    [...rows.keys()],
    ["Auto", "Custom", "Guided", "copy", "preset", "temporary", "snapshot library", "snapshot develop"],
  );
  for (const [name, row] of rows) {
    assert.equal(row.passed, true, name + " " + row.error);
    for (const id of row.copies) assert.ok(removed.includes(id));
  }
  for (const module of ["Library", "Develop"]) {
    const calls = rows.get("snapshot " + module.toLowerCase()).calls;
    const index = calls.findIndex(({ tool }) => tool === "apply_develop_snapshot");
    assert.deepEqual(calls[index - 1], { module, switched: true });
  }
});

test("the snapshot rows leave Lightroom in Library when they end", async () => {
  const { rows, module } = await simulate();
  assert.equal(module, "Library");
  for (const label of ["snapshot library", "snapshot develop"]) {
    const { calls } = rows.get(label);
    const index = calls.findIndex(({ tool }) => tool === "delete_develop_snapshot");
    assert.deepEqual(calls.slice(index + 1, -1), [{ module: "Library", switched: label === "snapshot develop" }]);
  }
});

test("accepts a cold control copy rendered on a temporary copy within the measured tolerance", async () => {
  const { rows } = await simulate("cold control");
  const guided = rows.get("Guided");
  assert.equal(guided.passed, true, guided.error);
  const routes = guided.calls.filter(({ tool }) => tool === "render_photo").map(({ reply }) => reply.data.route);
  assert.deepEqual(routes.slice(0, 2), ["private", "temporary_copy"]);
  const [control, switchedOff] = guided.comparisons;
  assert.equal(control.label, "control copy");
  assert.ok(control.mean_level_difference > 0 && control.mean_level_difference <= 1, control.mean_level_difference);
  assert.equal(switchedOff.label, "PerspectiveUpright off");
  const switchOffs = [...rows.values()].flatMap(({ comparisons = [] }) =>
    comparisons.filter(({ label }) => label.endsWith(" off")),
  );
  assert.deepEqual(
    switchOffs.map(({ label }) => label),
    ["PerspectiveUpright off", "LensProfileEnable off", "LensProfileEnable off", "PerspectiveUpright off"],
  );
  for (const { label, mean_level_difference: difference } of switchOffs)
    assert.ok(Number.isFinite(difference) && difference > 1, label + " " + difference);
});

for (const [fault, row, role] of [
  ["late custom", "Custom", "custom"],
  ["late target", "Auto", "target"],
]) {
  test("waits for the --" + role + " lens profile to resolve before going on", async () => {
    const { rows } = await simulate(fault);
    const passed = rows.get(row);
    assert.equal(passed.passed, true, passed.error);
    const copy = passed.copies[role === "custom" ? 0 : 1];
    const reads = passed.calls.filter(
      ({ tool, args }) => tool === "get_develop_settings" && args.photo_ids[0] === copy && args.keys.length === 1,
    );
    assert.deepEqual(
      reads.map(({ reply }) => reply.data.photos[0].settings.LensProfileName),
      [undefined, undefined, role === "custom" ? "wide" : "own"],
    );
  });
}

test("accepts the target's equivalent matrix", async () => {
  const { rows } = await simulate("equivalent matrix");
  assert.equal(rows.get("Auto").passed, true, rows.get("Auto").error);
});

test("renders each Auto copy before reading the Upright matrices Lightroom computes at a render", async () => {
  const { rows } = await simulate();
  const { calls, copies } = rows.get("Auto");
  const previews = calls.filter(({ tool }) => tool === "get_photo_preview").map(({ args }) => args.photo_ids[0]);
  assert.deepEqual(previews, [copies[0], copies[1], copies[2]]);
});

const uprightReadsAfterPreviews = (calls) =>
  calls.flatMap(({ tool, args }, i) => {
    if (tool !== "get_photo_preview") return [];
    const reads = [];
    for (const call of calls.slice(i + 1)) {
      if (call.tool !== "get_develop_settings" || call.args.photo_ids[0] !== args.photo_ids[0]) break;
      reads.push(call.reply.data.photos[0].settings.UprightTransform_1);
    }
    return [reads];
  });

test("reads each Auto copy once when its Upright matrix is there on the first read after its render", async () => {
  const { rows } = await simulate();
  const auto = rows.get("Auto");
  assert.equal(auto.passed, true, auto.error);
  assert.deepEqual(uprightReadsAfterPreviews(auto.calls), [
    ["1,0,0.2,0,1,0,0,0,1"],
    ["1,0,0.1,0,1,0,0,0,1"],
    ["1,0,0.1,0,1,0,0,0,1"],
  ]);
});

for (const [latency, wait] of [
  ["instant reads", { uprightAfterMs: 4_000 }],
  ["reads that take 100 ms", { withinMs: 30_000, readMs: 100, uprightAfterMs: 4_850 }],
]) {
  test(
    "reads an Auto copy again until its Upright matrix appears within 5 s of its render with " + latency,
    async () => {
      const { rows } = await simulate(undefined, [], wait);
      const auto = rows.get("Auto");
      assert.equal(auto.passed, true, auto.error);
      const reads = uprightReadsAfterPreviews(auto.calls);
      assert.deepEqual(
        reads.map((matrices) => matrices.at(-1)),
        ["1,0,0.2,0,1,0,0,0,1", "1,0,0.1,0,1,0,0,0,1", "1,0,0.1,0,1,0,0,0,1"],
      );
      for (const matrices of reads) {
        assert.ok(matrices.length > 1);
        assert.ok(matrices.slice(0, -1).every((matrix) => matrix === undefined));
      }
    },
  );
}

for (const [path, wait] of [
  ["a poll the sleep carries to it", { withinMs: 30_000, readMs: 100, uprightAfterMs: 5_050 }],
  ["a read that runs past it", { withinMs: 30_000, readMs: 6_000, uprightAfterMs: 5_700 }],
  ["a read that answers at it", { withinMs: 30_000, readMs: 2_250, uprightAfterMs: 4_900 }],
]) {
  test("refuses an Upright matrix read at or after 5 s from its render through " + path, async () => {
    const { rows, removed, uprightReads } = await simulate(undefined, [], wait);
    const auto = rows.get("Auto");
    assert.equal(auto.passed, false, "Auto accepted a late Upright matrix");
    const [copy] = auto.copies;
    assert.equal(auto.error, `No UprightTransform_1 on photo ${copy} after its render`);
    const deadline = uprightReads.find(({ id }) => id === copy).renderedAt + 5_000;
    assert.equal(auto.at, deadline, "Auto did not fail at its deadline");
    for (const { id, start, end, renderedAt } of uprightReads) {
      assert.ok(start < renderedAt + 5_000, `an Upright read of ${id} started at ${start} ms, past its deadline`);
      assert.ok(end <= renderedAt + 5_000, `an Upright read of ${id} ran to ${end} ms, past its deadline`);
    }
    for (const id of auto.copies) assert.ok(!removed.includes(id));
  });
}

for (const [fault, failing] of [
  ["failed profile read", ["Auto", "Custom"]],
  ["failed upright read", ["Auto"]],
]) {
  test("reports a read error other than a timeout as itself for a " + fault, async () => {
    const { rows, removed } = await simulate(fault);
    for (const row of failing) {
      const failed = rows.get(row);
      assert.equal(failed.passed, false, row + " passed");
      assert.equal(failed.error, "connection reset");
      for (const id of failed.copies) assert.ok(!removed.includes(id));
    }
  });
}

test("writes the --custom scale with LensProfileEnable so the product renders the copy, with no render of its own", async () => {
  const { rows } = await simulate();
  const { calls, copies } = rows.get("Custom");
  const writes = calls.filter(({ tool, args }) => tool === "set_develop_settings" && args.photo_ids[0] === copies[0]);
  assert.deepEqual(
    writes.map(({ args }) => args.settings),
    [{ LensProfileEnable: 1, LensProfileDistortionScale: 150 }],
  );
  assert.ok(!calls.some(({ tool }) => tool === "get_photo_preview"));
});

test("names a render after which Lightroom shows no Upright matrix", async () => {
  const { rows } = await simulate("unrendered upright");
  const auto = rows.get("Auto");
  assert.equal(auto.passed, false);
  assert.equal(auto.error, `No UprightTransform_1 on photo ${auto.copies[0]} after its render`);
  assert.equal(auto.at, 5_000);
});

for (const [fault, row] of [
  ["foreign lens", "Auto"],
  ["foreign matrix", "Auto"],
  ["same pixels", "Custom"],
  ["lost profile", "Custom"],
  ["near identity", "Auto"],
  ["empty coefficient", "Auto"],
  ["extra matrix", "Auto"],
  ["carried Guided", "Guided"],
  ["wrong target", "Guided"],
  ["copied guide", "Guided"],
  ["copied count", "Guided"],
  ["copied matrix", "Guided"],
  ["wrong count", "Guided"],
  ["changed guide", "Guided"],
  ["wrong Guided matrix", "Guided"],
  ["cold control changed", "Guided"],
  ["no correction", "Guided"],
  ["copy", "copy"],
  ["preset", "preset"],
  ["private", "temporary"],
  ["temporary", "temporary"],
  ["snapshot ignored", "snapshot library"],
  ["refused deletion", "snapshot library"],
]) {
  test("keeps the failed row and its evidence for " + fault, async () => {
    const { rows, removed, module } = await simulate(fault);
    const failed = rows.get(row);
    assert.equal(failed.passed, false, fault + " was accepted");
    assert.ok(failed.calls.length > 0);
    for (const id of failed.copies) assert.ok(!removed.includes(id));
    if (row.startsWith("snapshot")) {
      const deleted = failed.calls.some(({ tool }) => tool === "delete_develop_snapshot");
      assert.equal(deleted, fault === "refused deletion");
      assert.equal(module, "Library");
      assert.deepEqual(rows.get("snapshot develop").calls.at(-1), { module: "Library", switched: true });
    }
  });
}

test("keeps a failed snapshot row's own error when Lightroom cannot return to Library", async () => {
  const { rows } = await simulate("snapshot ignored, no Library");
  const failed = rows.get("snapshot develop");
  assert.equal(failed.passed, false);
  assert.equal(failed.error, "Snapshot did not land and no warning explained it");
  assert.deepEqual(failed.calls.at(-1), { module: "Library", error: "Library menu item not found" });
  assert.equal(failed.calls.filter(({ module }) => module === "Library").length, 1);
});

test("fails a snapshot row that passed when Lightroom cannot return to Library, recording the switch", async () => {
  const { rows, removed } = await simulate("no Library");
  const failed = rows.get("snapshot develop");
  assert.equal(failed.passed, false);
  assert.equal(failed.error, "Library menu item not found");
  assert.ok(failed.calls.some(({ tool }) => tool === "delete_develop_snapshot"));
  assert.deepEqual(failed.calls.at(-1), { module: "Library", error: "Library menu item not found" });
  for (const id of failed.copies) assert.ok(!removed.includes(id));
});

test("refuses a correction whose switch-off moves the render by less than a level on average", async () => {
  const { rows, removed } = await simulate("sub-level change");
  const failed = rows.get("Custom");
  assert.equal(failed.passed, false);
  const { label, mean_level_difference: difference } = failed.comparisons.at(-1);
  assert.equal(label, "LensProfileEnable off");
  assert.ok(difference > 0 && difference <= 1, difference);
  assert.equal(
    failed.error,
    `LensProfileEnable made no visible change: the render moved by a mean ${difference} of 255 levels`,
  );
  for (const id of failed.copies) assert.ok(!removed.includes(id));
});

test("records how far a cold control copy's render is from its target's", async () => {
  const { rows } = await simulate("cold control changed");
  const failed = rows.get("Guided");
  assert.equal(failed.passed, false);
  const [{ label, mean_level_difference: difference }] = failed.comparisons;
  assert.equal(label, "control copy");
  assert.ok(difference > 1, difference);
  assert.equal(failed.error, `Control copy differs before disabling corrections by a mean ${difference} of 255 levels`);
});

for (const [fault, message] of [
  ["flat target", /^fixture: Upright Auto computes the identity on --target; give a photo with converging verticals/],
  [
    "unresolved target",
    /^fixture: --target \(photo 2\) has no resolved LensProfileName 0\.05 s after LensProfileEnable 1 on its copy \d+; give a lens Lightroom has a profile for$/,
  ],
]) {
  test("names the Auto fixture miss for the " + fault, async () => {
    const calls = [];
    const { rows } = await simulate(fault, calls);
    const auto = rows.get("Auto");
    assert.equal(auto.passed, false);
    assert.match(auto.error, message);
    assert.ok(
      auto.calls.some(
        ({ tool, args }) =>
          tool === "set_develop_settings" &&
          args.settings.LensProfileEnable === 1 &&
          args.photo_ids[0] === auto.copies[1],
      ),
      "the target's lens profile was not enabled",
    );
  });
}

test("names the --custom fixture when its lens profile never resolves", async () => {
  const { rows, removed } = await simulate("unresolved custom");
  const custom = rows.get("Custom");
  assert.equal(custom.passed, false);
  assert.match(
    custom.error,
    /^fixture: --custom \(photo 3\) has no resolved LensProfileName 0\.05 s after LensProfileEnable 1 on its copy \d+; give a lens Lightroom has a profile for$/,
  );
  for (const id of custom.copies) assert.ok(!removed.includes(id));
});

for (const [path, wait, seconds] of [
  ["a poll the sleep carries past it", { withinMs: 30_000, pollMs: 500, readMs: 9, resolveAfterMs: 30_010 }, "30"],
  ["a read that runs past it", { withinMs: 1100, pollMs: 300, readMs: 200, resolveAfterMs: 1101 }, "1\\.1"],
  ["a read that answers at it", { withinMs: 1200, pollMs: 300, readMs: 200, resolveAfterMs: 1200 }, "1\\.2"],
]) {
  test("refuses a lens profile that resolves at or after the deadline through " + path, async () => {
    const { rows, profileReads } = await simulate(undefined, [], wait);
    for (const [row, role, base] of [
      ["Auto", "target", "2"],
      ["Custom", "custom", "3"],
    ]) {
      const failed = rows.get(row);
      assert.equal(failed.passed, false, row + " accepted a late lens profile");
      const pattern = new RegExp(
        `^fixture: --${role} \\(photo ${base}\\) has no resolved LensProfileName ${seconds} s after LensProfileEnable 1 on its copy (\\d+); give a lens Lightroom has a profile for$`,
      );
      assert.match(failed.error, pattern);
      const [, copy] = pattern.exec(failed.error);
      assert.equal(
        failed.at,
        profileReads.find(({ id }) => id === copy).deadline,
        row + " did not fail at its deadline",
      );
    }
    for (const { start, end, deadline } of profileReads) {
      assert.ok(start < deadline, `a profile read started at ${start} ms, past its deadline ${deadline} ms`);
      assert.ok(end <= deadline, `a profile read ran to ${end} ms, past its deadline ${deadline} ms`);
    }
  });
}

test("accepts a lens profile that a read taking 200 ms returns before the deadline", async () => {
  const { rows, profileReads } = await simulate(undefined, [], {
    withinMs: 1200,
    pollMs: 300,
    readMs: 200,
    resolveAfterMs: 650,
  });
  for (const row of ["Auto", "Custom"]) assert.equal(rows.get(row).passed, true, rows.get(row).error);
  for (const copy of [rows.get("Auto").copies[1], rows.get("Custom").copies[0]]) {
    const reads = profileReads.filter(({ id }) => id === copy);
    assert.deepEqual(
      reads.map(({ start, end }) => [start - reads[0].start, end - reads[0].start]),
      [
        [0, 200],
        [500, 700],
      ],
    );
  }
});

test("records the copy row as not exercised when the presence source stores no missing key", async () => {
  const { rows, removed } = await simulate("unstored source");
  assert.ok(!rows.has("copy"));
  const row = rows.get("copy: not exercised, --presenceSource stores no GrainSeed");
  assert.equal(row.passed, true);
  assert.ok(!row.calls.some(({ tool }) => tool === "copy_develop_settings"));
  for (const id of row.copies) assert.ok(removed.includes(id));
});

test("accepts a no-change snapshot only with the specific warning", async () => {
  const { rows } = await simulate("snapshot warning");
  assert.equal(rows.get("snapshot develop").passed, true);
});

for (const [fault, last] of [
  ["short removal", "remove_photos_from_catalog"],
  ["unknown render", "render_photo"],
]) {
  test("stops catalog calls after " + fault, async () => {
    const calls = [];
    await assert.rejects(simulate(fault, calls), /Unconfirmed removal/);
    assert.equal(calls.at(-1), last);
  });
}
