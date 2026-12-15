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
const off = jpeg("two-rows.jpg");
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
          if (args.keys.join() === "LensProfileName")
            profileReads.push({ id, start, end: now, deadline: photo.enabledAt + timing.withinMs });
          if (timing.readMs > timeoutMs) throw new RpcTimeout("rpc timeout after " + timeoutMs + " ms: tools/call");
          if (photo.settings.LensProfileEnable === 1 && !photo.settings.LensProfileName && profiles[photo.base]) {
            const resolved =
              timing.resolveAfterMs === undefined
                ? photo.unresolvedReads-- <= 0
                : now >= photo.enabledAt + timing.resolveAfterMs;
            if (resolved) Object.assign(photo.settings, profiles[photo.base]);
          }
          const settings = { ...photo.settings };
          if (photo.late) {
            delete settings.UprightTransform_1;
            photo.late = false;
          }
          return done({ photos: [{ photo_id: id, settings }] });
        }
        case "set_develop_settings":
          Object.assign(photo.settings, args.settings);
          if (args.settings.LensProfileEnable === 1) {
            photo.settings.LensProfileSetup ??= "LensDefaults";
            photo.unresolvedReads = readsBeforeProfile(photo.base);
            photo.enabledAt = now;
          }
          if ("LensProfileDistortionScale" in args.settings)
            photo.settings.LensProfileSetup = photo.settings.LensProfileName ? "Custom" : "LensDefaults";
          if (args.settings.PerspectiveUpright === 1) {
            photo.settings.UprightTransform_1 =
              photo.base === "1" ? auto : photo.settings.LensProfileEnable === 1 ? target : "0.9,0,0.1,0,1,0,0,0,1";
            if (photo.base === "2" && fault === "flat target") photo.settings.UprightTransform_1 = "1,0,0,0,1,0,0,0,1";
            if (photo.base === "1" && fault === "near identity")
              photo.settings.UprightTransform_1 = "1.000000001,0,0,0,1,0,0,0,1";
            if (photo.base === "1" && fault === "empty coefficient")
              photo.settings.UprightTransform_1 = "1,,0.2,0,1,0,0,0,1";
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
            if (fault !== "foreign matrix") photo.settings.UprightTransform_1 = target;
            if (fault === "equivalent matrix") photo.settings.UprightTransform_1 = "1.0,0,0.10000001,0,1,0,0,0,1";
            if (fault === "late matrix") photo.late = true;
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
          const route = args.develop && fault !== "private" ? "temporary_copy" : cold ? "export" : "private";
          const data =
            fault === "same pixels"
              ? normal
              : photo.settings.PerspectiveUpright
                ? corrected
                : photo.settings.LensProfileEnable
                  ? normal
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
    showModule: async () => ({ switched: true }),
    profileWait: { withinMs: timing.withinMs, pollMs: timing.pollMs },
    clock: {
      now: () => now,
      sleep: async (ms) => {
        now += ms;
      },
    },
  });
  return { rows, removed, profileReads };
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

test("accepts a control copy rendered on the export route within the measured tolerance", async () => {
  const { rows } = await simulate("cold control");
  const guided = rows.get("Guided");
  assert.equal(guided.passed, true, guided.error);
  const routes = guided.calls.filter(({ tool }) => tool === "render_photo").map(({ reply }) => reply.data.route);
  assert.deepEqual(routes.slice(0, 2), ["private", "export"]);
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

for (const spelling of ["equivalent matrix", "late matrix"]) {
  test("accepts the target's " + spelling, async () => {
    const { rows } = await simulate(spelling);
    assert.equal(rows.get("Auto").passed, true, rows.get("Auto").error);
  });
}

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
]) {
  test("keeps the failed row and its evidence for " + fault, async () => {
    const { rows, removed } = await simulate(fault);
    const failed = rows.get(row);
    assert.equal(failed.passed, false, fault + " was accepted");
    assert.ok(failed.calls.length > 0);
    for (const id of failed.copies) assert.ok(!removed.includes(id));
    if (row.startsWith("snapshot")) assert.ok(!failed.calls.some(({ tool }) => tool === "delete_develop_snapshot"));
  });
}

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

test("names the --custom fixture and writes no scale when its lens profile never resolves", async () => {
  const { rows, removed } = await simulate("unresolved custom");
  const custom = rows.get("Custom");
  assert.equal(custom.passed, false);
  assert.match(
    custom.error,
    /^fixture: --custom \(photo 3\) has no resolved LensProfileName 0\.05 s after LensProfileEnable 1 on its copy \d+; give a lens Lightroom has a profile for$/,
  );
  assert.ok(
    !custom.calls.some(
      ({ tool, args }) => tool === "set_develop_settings" && "LensProfileDistortionScale" in args.settings,
    ),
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
    assert.ok(
      !rows
        .get("Custom")
        .calls.some(
          ({ tool, args }) => tool === "set_develop_settings" && "LensProfileDistortionScale" in args.settings,
        ),
    );
    for (const { start, end, deadline } of profileReads) {
      assert.ok(start < deadline, `a profile read started at ${start} ms, past its deadline ${deadline} ms`);
      assert.ok(end <= deadline, `a profile read ran to ${end} ms, past its deadline ${deadline} ms`);
    }
  });
}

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
