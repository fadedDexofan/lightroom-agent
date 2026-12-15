#!/usr/bin/env node
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";
import { decodedGrid } from "../../../server/dist/catalog/image-codec.js";
import { DEVELOP_KEYS } from "../../../server/dist/develop/develop-keys.js";
import { showLightroomModule } from "./lib/ax.mjs";
import { requireRemoval } from "./lib/certification.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { RpcTimeout } from "./lib/mcp.mjs";
import { compareRenderings } from "./lib/preview.mjs";
import { createReport } from "./lib/proof.mjs";

const profile = ["LensProfileName", "LensProfileFilename", "LensProfileDigest"];
const matrices = Array.from({ length: 6 }, (_, i) => "UprightTransform_" + i);
const segments = Array.from({ length: 4 }, (_, i) => "UprightFourSegments_" + i);
const geometry = [
  ...profile,
  ...matrices,
  "UprightFourSegmentsCount",
  ...segments,
  "LensProfileEnable",
  "LensProfileSetup",
  "LensProfileDistortionScale",
  "LensProfileVignettingScale",
  "PerspectiveUpright",
];
const guides = [
  { start: { x: 0.22, y: 0.1 }, end: { x: 0.14, y: 0.9 } },
  { start: { x: 0.78, y: 0.1 }, end: { x: 0.86, y: 0.9 } },
];

const uprightWait = { withinMs: 5_000, pollMs: 500 };
const matrixTolerance = 1e-7;
const identity = [1, 0, 0, 0, 1, 0, 0, 0, 1];

function numbers(value, count) {
  const fields = value.split(",");
  assert.equal(fields.length, count);
  assert.ok(
    fields.every((field) => field.trim() !== ""),
    "Empty geometry field",
  );
  const cells = fields.map(Number);
  assert.ok(cells.every(Number.isFinite));
  return cells;
}

function close(left, right, tolerance) {
  return left.every((cell, i) => Math.abs(cell - right[i]) <= tolerance);
}

function sameGeometry(left, right, count, tolerance) {
  if (left === undefined || right === undefined) return left === right;
  return close(numbers(left, count), numbers(right, count), tolerance);
}

const sameMatrix = (left, right) => sameGeometry(left, right, 9, matrixTolerance);
const sameGuide = (left, right) => sameGeometry(left, right, 4, 1e-4);

function requireCorrection(value, message = "Identity matrix") {
  assert.ok(!close(numbers(value, 9), identity, matrixTolerance), message);
}

const NO_UPRIGHT =
  "give a photo with converging verticals or a tilted horizon, where Upright Auto computes a correction";

function requirePresence(settings, keys) {
  for (const key of keys) assert.ok(Object.hasOwn(settings, key), "Missing fixture key " + key);
}

export async function runReadBack(
  session,
  report,
  ids,
  {
    showModule = showLightroomModule,
    profileWait = { withinMs: 30_000, pollMs: 500 },
    clock = { now: Date.now, sleep },
  } = {},
) {
  const selector = { preset_uuid: ids.preset };
  const keys = [ids.held, ids.missing];
  async function row(label, exercise) {
    const evidence = { copies: [], calls: [], comparisons: [] };
    let pending;
    const answer = async (tool, args, timeoutMs = 300_000) => {
      const entry = { tool, args };
      evidence.calls.push(entry);
      if (args.develop || tool === "remove_photos_from_catalog") pending = tool;
      const reply = await session.tool(tool, args, { timeoutMs });
      entry.reply = reply.envelope;
      if (args.develop && reply.outcome !== "unknown") pending = null;
      assert.equal(reply.outcome, "done", tool);
      return reply;
    };
    const copy = async (base) => {
      const result = await answer("create_virtual_copies", { photo_ids: [base], copy_name: "LRAGENT " + label });
      const { copy_photo_id: id, master_photo_id: master } = result.data.copies[0];
      assert.ok(id && master && id !== base && id !== master);
      evidence.copies.push(id);
      return id;
    };
    const read = async (id, keys = geometry, timeoutMs = undefined) =>
      (await answer("get_develop_settings", { photo_ids: [id], keys }, timeoutMs)).data.photos[0].settings;
    const set = (id, settings) => answer("set_develop_settings", { photo_ids: [id], settings });
    const show = async (module) => {
      try {
        evidence.calls.push({ module, ...(await showModule(module)) });
      } catch (error) {
        evidence.calls.push({ module, error: error.message });
        throw error;
      }
    };
    const render = async (id, develop) => {
      const reply = await answer("render_photo", { photo_ids: [id], size: 1024, ...(develop ? { develop } : {}) });
      const jpeg = reply.image.data;
      const saved = report.preview(label + " " + id, { jpeg });
      const { grid } = await decodedGrid(Buffer.from(jpeg, "base64"), { edge: 1024 });
      const pixels = createHash("sha256").update(grid.data).digest("hex");
      Object.assign(evidence.calls.at(-1), { saved, pixels });
      return { id, reply, route: reply.data.route, grid };
    };
    const compare = (label, left, right) => {
      const comparison = compareRenderings(left, right);
      const { mean_level_difference } = comparison;
      evidence.comparisons.push({ label, ids: [left.id, right.id], mean_level_difference });
      return comparison;
    };
    const full = (source, target) => answer("copy_develop_settings", { source_photo_id: source, photo_ids: [target] });
    try {
      await exercise({ answer, copy, read, set, show, render, compare, full, evidence });
      const removal = await answer("remove_photos_from_catalog", { photo_ids: evidence.copies, confirm: true });
      requireRemoval(removal, evidence.copies.length);
    } catch (error) {
      report.check(label, false, { ...evidence, error: error.message });
      if (pending) throw new Error("Unconfirmed removal during " + pending, { cause: error });
      return;
    }
    report.check(evidence.notExercised ? `${label}: not exercised, ${evidence.notExercised}` : label, true, evidence);
  }

  for (const mode of ["Auto", "Custom", "Guided"]) {
    await row(mode, async ({ copy, answer, read, set, full, render, compare }) => {
      const from = await copy(mode === "Custom" ? ids.custom : ids.source);
      const to = await copy(mode === "Custom" ? ids.unresolved : ids.target);
      const metadata = (await answer("get_photo_metadata", { photo_ids: [from, to] })).data.photos;
      const [origin, destination] = [from, to].map((id) => metadata.find((photo) => photo.photo_id === id));
      for (const photo of [origin, destination]) {
        assert.equal(photo.file_format, "RAW");
        assert.ok(photo.lens && photo.camera_model);
      }
      const readUntil = async ({ id, keys, wait, ready, failure }) => {
        const deadline = clock.now() + wait.withinMs;
        const remaining = () => deadline - clock.now();
        for (;;) {
          if (remaining() <= 0) throw failure();
          let settings;
          try {
            settings = await read(id, keys, remaining());
          } catch (error) {
            throw error instanceof RpcTimeout ? failure(error) : error;
          }
          if (remaining() <= 0) throw failure();
          if (ready(settings)) return settings;
          await clock.sleep(Math.min(wait.pollMs, remaining()));
        }
      };
      const enableLens = async (id, role, base, settings = {}) => {
        await set(id, { LensProfileEnable: 1, ...settings });
        await readUntil({
          id,
          keys: ["LensProfileName"],
          wait: profileWait,
          ready: ({ LensProfileName }) => LensProfileName,
          failure: (cause) =>
            new Error(
              `fixture: ${role} (photo ${base}) has no resolved LensProfileName ${profileWait.withinMs / 1000} s after LensProfileEnable 1 on its copy ${id}; give a lens Lightroom has a profile for`,
              { cause },
            ),
        });
      };
      const readGeometry = async (id) => {
        if (mode !== "Auto") return read(id);
        await answer("get_photo_preview", { photo_ids: [id], size: 256 });
        return readUntil({
          id,
          keys: geometry,
          wait: uprightWait,
          ready: (settings) => settings[matrices[1]] !== undefined,
          failure: (cause) => new Error(`No ${matrices[1]} on photo ${id} after its render`, { cause }),
        });
      };
      const applyGuides = async (id) => {
        const reply = await answer("apply_guided_upright", { photo_ids: [id], guides });
        const saved = await read(id);
        assert.equal(saved.PerspectiveUpright, 5);
        requireCorrection(saved.UprightTransform_5);
        assert.ok(sameMatrix(saved.UprightTransform_5, reply.data.upright_transform));
        assert.equal(saved.UprightFourSegmentsCount, guides.length);
        assert.equal(reply.data.stored_guides.length, guides.length);
        for (const [i, guide] of reply.data.stored_guides.entries()) {
          assert.ok(sameGuide(saved[segments[i]], guide), segments[i]);
        }
        return saved;
      };
      if (mode === "Auto") {
        assert.notEqual(origin.camera_model, destination.camera_model);
        assert.notEqual(origin.lens, destination.lens);
        await enableLens(from, "--source", ids.source);
        await set(from, { PerspectiveUpright: 1 });
        await enableLens(to, "--target", ids.target);
      } else if (mode === "Custom") {
        await enableLens(from, "--custom", ids.custom, { LensProfileDistortionScale: 150 });
      } else if (mode === "Guided") {
        await set(from, { LensProfileEnable: 0, PerspectiveUpright: 0 });
      }
      const source = mode === "Guided" ? await applyGuides(from) : await readGeometry(from);
      const before = await read(to);
      if (mode === "Custom") {
        assert.equal(origin.lens, destination.lens);
        assert.equal(source.LensProfileSetup, "Custom");
        assert.ok(
          [source.LensProfileDistortionScale, source.LensProfileVignettingScale].some(
            (scale) => Number.isFinite(scale) && scale !== 100,
          ),
        );
        assert.ok(!before.LensProfileName && !before.LensProfileFilename);
      } else {
        assert.equal(before.PerspectiveUpright, 0);
        if (mode === "Auto") {
          assert.equal(before.UprightTransform_1, undefined);
          assert.equal(source.PerspectiveUpright, 1);
          requireCorrection(
            source.UprightTransform_1,
            "fixture: Upright Auto computes the identity on --source; " + NO_UPRIGHT,
          );
        }
      }
      const reply = await full(from, to);
      assert.equal(reply.data.copied, 1);
      const after = await readGeometry(to);
      const warnings = reply.envelope.warnings?.join(" ") ?? "";
      if (mode !== "Guided") {
        assert.equal(source.LensProfileEnable, 1);
        assert.equal(after.LensProfileEnable, 1);
        const expected = mode === "Auto" ? before : source;
        for (const key of profile) {
          const role = mode === "Auto" ? "--target" : "--custom";
          assert.ok(source[key], `fixture: ${mode === "Auto" ? "--source" : "--custom"} has no resolved ${key}`);
          assert.ok(expected[key], `fixture: ${role} has no resolved ${key}; give a lens Lightroom has a profile for`);
          assert.equal(after[key], expected[key], key);
          if (mode === "Auto") {
            assert.notEqual(before[key], source[key]);
            assert.ok(warnings.includes(key), key);
          }
        }
        if (mode === "Custom") {
          assert.equal(after.LensProfileSetup, "Custom");
          for (const key of ["LensProfileDistortionScale", "LensProfileVignettingScale"])
            if (key in source) assert.equal(after[key], source[key]);
        }
      }
      if (mode === "Auto") {
        assert.equal(after.PerspectiveUpright, 1);
        assert.ok(warnings.includes("UprightTransform_1"));
        const control = await copy(ids.target);
        await enableLens(control, "--target", ids.target);
        await set(control, { PerspectiveUpright: 1 });
        const own = await readGeometry(control);
        requireCorrection(
          own.UprightTransform_1,
          "fixture: Upright Auto computes the identity on --target; " + NO_UPRIGHT,
        );
        requireCorrection(after.UprightTransform_1);
        assert.ok(!sameMatrix(after.UprightTransform_1, source.UprightTransform_1));
        for (const name of matrices) assert.ok(sameMatrix(after[name], own[name]), name);
      } else if (mode === "Guided") {
        assert.equal(after.PerspectiveUpright, before.PerspectiveUpright);
        assert.ok(warnings.includes("UprightTransform_5"));
        assert.ok(
          reply.envelope.warnings.some(
            (text) =>
              text.includes("Guided Upright") &&
              text.includes("apply_guided_upright") &&
              text.match(/\d+/g)?.includes(to),
          ),
          "Missing Guided instruction for photo " + to,
        );
        assert.equal(after.UprightFourSegmentsCount, before.UprightFourSegmentsCount);
        for (const name of segments) assert.ok(sameGuide(after[name], before[name]), name);
        for (const name of matrices) assert.ok(sameMatrix(after[name], before[name]), name);
        await applyGuides(to);
      }
      const control = await copy(to);
      const corrected = await render(to);
      let previous = await render(control);
      const matched = compare("control copy", corrected, previous);
      assert.ok(
        matched.same,
        `Control copy differs before disabling corrections by a mean ${matched.mean_level_difference} of 255 levels`,
      );
      for (const setting of [
        mode !== "Custom" && "PerspectiveUpright",
        mode !== "Guided" && "LensProfileEnable",
      ].filter(Boolean)) {
        await set(control, { [setting]: 0 });
        const next = await render(control);
        assert.equal(next.route, previous.route);
        const moved = compare(setting + " off", next, previous);
        assert.ok(
          !moved.same,
          `${setting} made no visible change: the render moved by a mean ${moved.mean_level_difference} of 255 levels`,
        );
        previous = next;
      }
    });
  }
  for (const route of ["copy", "preset", "temporary"]) {
    await row(route, async ({ answer, copy, read, full, render, evidence }) => {
      for (const key of keys) assert.ok(!DEVELOP_KEYS.some((entry) => entry.name === key), key);
      const target = await copy(ids.presenceTarget);
      const before = await read(target, keys);
      requirePresence(before, [ids.held]);
      assert.ok(!(ids.missing in before));
      let reply;
      if (route === "copy") {
        const source = await copy(ids.presenceSource);
        const stored = await read(source, keys);
        requirePresence(stored, [ids.held]);
        if (!(ids.missing in stored)) {
          evidence.notExercised = `--presenceSource stores no ${ids.missing}`;
          return;
        }
        const preview = await answer("copy_develop_settings", {
          source_photo_id: source,
          photo_ids: [target],
          dry_run: true,
        });
        for (const key of keys) assert.equal(preview.data.setting_totals[key], 1, key + " not in copy preview");
        reply = await full(source, target);
      } else {
        requirePresence((await answer("get_develop_preset", selector)).data.settings, keys);
        reply =
          route === "preset"
            ? await answer("apply_develop_preset", { photo_ids: [target], ...selector })
            : (await render(target, { preset: selector, settings: { WhiteBalance: "As Shot" } })).reply;
      }
      const after = await read(target, keys);
      requirePresence(after, [ids.held]);
      assert.ok(!(ids.missing in after));
      const names = (reply.envelope.warnings ?? []).flatMap(
        (text) => /^Lightroom stores no (.+) for photo [0-9]+$/.exec(text)?.[1].split(", ") ?? [],
      );
      assert.ok(names.includes(ids.missing), "No missing-key warning");
      assert.ok(!names.includes(ids.held));
      if (route === "temporary") {
        assert.equal(reply.data.route, "temporary_copy");
        assert.deepEqual(after, before);
      } else {
        assert.equal(reply.data[route === "copy" ? "copied" : "applied"], 1);
        const absent = reply.data.not_stored?.find((row) => row.photo_id === target)?.keys ?? [];
        assert.ok(absent.includes(ids.missing), "No not_stored row");
        assert.ok(!absent.includes(ids.held));
      }
    });
  }
  for (const module of ["Library", "Develop"]) {
    await row("snapshot " + module.toLowerCase(), async ({ answer, copy, read, set, show }) => {
      const id = await copy(ids.target);
      await set(id, { Exposure2012: 1 });
      assert.equal((await read(id, ["Exposure2012"])).Exposure2012, 1);
      const name = "LRAGENT snapshot " + module.toLowerCase() + " " + Date.now();
      const created = await answer("create_develop_snapshot", { photo_ids: [id], name });
      const { snapshot, photo_id } = created.data.results[0];
      assert.equal(photo_id, id);
      assert.equal(snapshot.name, name);
      const snapshot_id = snapshot.id;
      assert.ok(snapshot_id);
      await set(id, { Exposure2012: -1 });
      assert.equal((await read(id, ["Exposure2012"])).Exposure2012, -1);
      let failure;
      try {
        await show(module);
        const reply = await answer("apply_develop_snapshot", { photo_ids: [id], snapshot_id });
        const after = await read(id, ["Exposure2012"]);
        assert.ok(
          after.Exposure2012 === 1 ||
            (after.Exposure2012 === -1 &&
              reply.envelope.warnings?.some((text) =>
                text.includes("already matched the snapshot or Lightroom did not apply it"),
              )),
          "Snapshot did not land and no warning explained it",
        );
        await answer("delete_develop_snapshot", { photo_ids: [id], snapshot_id });
      } catch (error) {
        failure = error;
      }
      try {
        await show("Library");
      } catch (error) {
        if (!failure) throw error;
      }
      if (failure) throw failure;
    });
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const photos = ["source", "target", "custom", "unresolved", "presenceSource", "presenceTarget"];
  const options = [...photos, "preset", "held", "missing", "evidence"];
  const { values } = parseArgs({ options: Object.fromEntries(options.map((key) => [key, { type: "string" }])) });
  for (const key of options) assert.ok(values[key], "Missing --" + key);
  for (const key of photos) assert.match(values[key], /^\d+$/, key);
  const report = createReport("Develop read-back");
  const { session } = await openLiveSession();
  try {
    await runReadBack(session, report, values);
    report.finish({ values });
  } finally {
    await session.stop();
  }
}
