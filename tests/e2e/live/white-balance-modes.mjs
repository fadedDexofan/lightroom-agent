#!/usr/bin/env node
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { parseArgs } from "node:util";
import { pathToFileURL } from "node:url";
import { decodedGrid } from "../../../server/dist/catalog/image-codec.js";
import { developHistory, pollCatalog } from "./lib/catalog-db.mjs";
import { removeStepPreset, requireRemoval } from "./lib/certification.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { PLUGIN_PRESETS_DIR } from "./lib/paths.mjs";
import { compareRenderings } from "./lib/preview.mjs";
import { createReport } from "./lib/proof.mjs";

const sliders = ["Temperature", "Tint"];
const increments = ["IncrementalTemperature", "IncrementalTint"];
const values = [...sliders, ...increments, "AutoWhiteVersion"];
const keys = ["WhiteBalance", ...values, "Exposure2012"];
const custom = { WhiteBalance: "Custom", Temperature: 6000, Tint: 5 };
const shot = { WhiteBalance: "As Shot" };
const auto = { WhiteBalance: "Auto" };

function rawPair(settings, label) {
  assert.equal(settings.WhiteBalance, label);
  for (const key of sliders) assert.ok(Number.isFinite(settings[key]), key);
  for (const key of increments) assert.equal(settings[key], undefined);
  if (label === "Auto") assert.ok(Number.isFinite(settings.AutoWhiteVersion));
  return sliders.map((key) => settings[key]);
}

function matches(actual, expected) {
  const label = expected.WhiteBalance;
  assert.deepEqual(rawPair(actual, label), rawPair(expected, label));
  assert.equal(actual.Exposure2012, expected.Exposure2012);
}

export async function runModes(
  { session, report, history, cleanupPreset },
  { source, target, stale, jpeg, dng, probe },
) {
  const answer = (name, args) => session.tool(name, args, { timeoutMs: 300_000 });
  const data = async (name, args) => {
    const reply = await answer(name, args);
    assert.equal(reply.outcome, "done", JSON.stringify(reply.envelope));
    return reply.data;
  };
  const set = (id, settings) => data("set_develop_settings", { photo_ids: [id], settings });
  const read = async (id) => (await data("get_develop_settings", { photo_ids: [id], keys })).photos[0].settings;

  async function row(label, work) {
    const evidence = { copies: [], renders: [], comparisons: [] };
    let pendingRemoval;
    const copy = async (base) => {
      const result = await data("create_virtual_copies", { photo_ids: [base], copy_name: "LRAGENT WB " + label });
      const { copy_photo_id: id, master_photo_id: masterId } = result.copies[0];
      evidence.copies.push(id);
      assert.equal(masterId, base === stale ? target : base);
      assert.ok(id && id !== base && id !== masterId);
      return id;
    };
    const render = async (id, settings) => {
      if (settings) pendingRemoval = "temporary copy of " + id;
      const reply = await answer("render_photo", {
        photo_ids: [id],
        size: 1024,
        ...(settings ? { develop: { settings } } : {}),
      });
      if (reply.outcome !== "unknown") pendingRemoval = undefined;
      assert.equal(reply.outcome, "done", JSON.stringify(reply.envelope));
      const jpeg = reply.image.data;
      const saved = report.preview(label + " " + id, { jpeg });
      const { width, height, grid } = await decodedGrid(Buffer.from(jpeg, "base64"), { edge: 1024 });
      const pixels = createHash("sha256").update(grid.data).digest("hex");
      const { route } = reply.data;
      evidence.renders.push({ id, route, saved, width, height, pixels });
      if (settings) assert.equal(route, "temporary_copy");
      return { id, grid };
    };
    const same = (left, right) => {
      const { mean_level_difference, same: matched } = compareRenderings(left, right);
      evidence.comparisons.push({ ids: [left.id, right.id], mean_level_difference });
      assert.ok(
        matched,
        `renders of ${left.id} and ${right.id} differ by a mean ${mean_level_difference} of 255 levels`,
      );
    };
    try {
      await work({ copy, render, same, evidence });
      if (evidence.preset) assert.equal(cleanupPreset(evidence.preset.file, evidence.preset.name), true);
      pendingRemoval = "copies " + evidence.copies.join(", ");
      const reply = await answer("remove_photos_from_catalog", { photo_ids: evidence.copies, confirm: true });
      evidence.removal = reply.envelope;
      requireRemoval(reply, evidence.copies.length);
    } catch (error) {
      report.check(label, false, { ...evidence, error: error.message });
      if (pendingRemoval)
        throw new Error(`Unconfirmed removal of ${pendingRemoval}: ${error.message}`, { cause: error });
      return;
    }
    report.check(label, true, evidence);
  }

  const master = await read(target);
  const camera = rawPair(master, "As Shot");
  assert.notDeepEqual(camera, [6000, 5]);
  const repair = async (copy, evidence) => {
    const id = await copy(stale);
    evidence.before = await read(id);
    assert.deepEqual(rawPair(evidence.before, "As Shot"), [6000, 5]);
    return id;
  };
  if (probe) {
    await row("interrupted " + probe, async ({ copy, evidence }) => {
      const id = await repair(copy, evidence);
      const reply = await answer("set_develop_settings", { photo_ids: [id], settings: shot });
      evidence.reply = reply.envelope;
      evidence.after = await read(id);
      assert.equal(reply.outcome, "unknown");
      const reason = reply.envelope.error;
      if (probe === "before") {
        assert.match(reason, /written before this stopped: Set White Balance Custom$/);
        assert.match(reason, /request As Shot again/);
        assert.deepEqual(rawPair(evidence.after, "Custom"), [6000, 5]);
      } else {
        assert.match(reason, /written before this stopped: Set White Balance Custom, Set White Balance As Shot/);
        assert.match(reason, /read the photo before any retry/);
      }
    });
    return;
  }
  const origin = await read(source);
  assert.notDeepEqual(rawPair(origin, "As Shot"), camera);
  assert.ok(Number.isFinite(master.Exposure2012));
  for (const label of ["named", "full", "Auto"]) {
    await row(label, async ({ copy, render, same, evidence }) => {
      const from = await copy(source);
      const to = await copy(target);
      const control = await copy(target);
      if (label === "Auto") {
        await set(from, auto);
        await set(control, auto);
      }
      if (label === "full") {
        await set(from, { Exposure2012: master.Exposure2012 });
        await set(to, { Exposure2012: master.Exposure2012 === 0 ? 1 : 0 });
      }
      await set(to, custom);
      evidence.source = await read(from);
      evidence.expected = await read(control);
      const mode = label === "Auto" ? "Auto" : "As Shot";
      assert.notDeepEqual(rawPair(evidence.source, mode), rawPair(evidence.expected, mode));
      if (label !== "Auto") matches(evidence.expected, master);
      const args = {
        source_photo_id: from,
        photo_ids: [to],
        ...(label === "full" ? {} : { settings: ["WhiteBalance"] }),
      };
      evidence.before = await read(to);
      evidence.preview = await data("copy_develop_settings", { ...args, dry_run: true });
      evidence.dry = await read(to);
      assert.deepEqual(rawPair(evidence.before, "Custom"), [6000, 5]);
      assert.deepEqual(evidence.dry, evidence.before);
      const preview = evidence.preview.details.find((detail) => detail.id === to);
      assert.equal(evidence.preview.changed_targets, 1);
      assert.deepEqual(preview.derived_on_write, sliders);
      assert.ok(preview.changes.some((change) => change.key === "WhiteBalance" && change.after === mode));
      assert.ok(!preview.changes.some((change) => values.includes(change.key)));
      if (label === "full") {
        const beyond = preview.changes
          .map((change) => change.key)
          .filter((key) => !["WhiteBalance", "Exposure2012"].includes(key));
        assert.deepEqual(
          beyond,
          [],
          `fixture: a full copy from --source would also change ${beyond.join(", ")}; give --source a raw of --target's camera and lens, at Lightroom's defaults, with another As Shot pair`,
        );
      }
      evidence.result = await data("copy_develop_settings", args);
      assert.equal(evidence.result.copied, 1);
      evidence.after = await read(to);
      matches(evidence.after, evidence.expected);
      same(await render(to), await render(control));
    });
  }
  await row("preset", async ({ copy, evidence }) => {
    const id = await copy(target);
    await set(id, custom);
    const presetName = "LRAGENT WB " + Date.now();
    evidence.preset = await data("create_develop_preset", {
      photo_ids: [source],
      settings: ["WhiteBalance", ...sliders],
      preset_name: presetName,
    });
    assert.equal(evidence.preset.name, presetName);
    const selector = { preset_scope: "plugin", preset_uuid: evidence.preset.uuid };
    evidence.stored = (await data("get_develop_preset", selector)).settings;
    assert.equal(evidence.stored.WhiteBalance, "As Shot");
    for (const key of values) assert.equal(evidence.stored[key], undefined, key);
    evidence.result = await data("apply_develop_preset", { ...selector, photo_ids: [id] });
    const reply = await answer("get_develop_settings", { photo_ids: [id], keys });
    evidence.initial = reply.envelope;
    if (reply.outcome === "partial") {
      const initial = reply.data.photos[0];
      assert.equal(initial.settings.WhiteBalance, "As Shot");
      assert.deepEqual(initial.unavailable.toSorted(), sliders);
      await data("list_spots", { photo_ids: [id] });
      evidence.after = await read(id);
    } else {
      assert.equal(reply.outcome, "done");
      evidence.after = reply.data.photos[0].settings;
    }
    matches(evidence.after, master);
  });
  for (const route of ["setter", "batch", "render", "copy"]) {
    await row("repair " + route, async ({ copy, render, same, evidence }) => {
      const id = await repair(copy, evidence);
      if (route === "setter") await set(id, shot);
      if (route === "batch") await data("set_develop_settings_batch", { photos: [{ photo_id: id, settings: shot }] });
      if (route === "copy")
        await data("copy_develop_settings", {
          source_photo_id: target,
          photo_ids: [id],
          settings: ["WhiteBalance", "Exposure2012"],
        });
      const temporary = route === "render" ? shot : undefined;
      same(await render(id, temporary), await render(target, temporary));
      evidence.after = await read(id);
      matches(evidence.after, temporary ? evidence.before : master);
    });
  }
  for (const [label, base] of [
    ["healthy", target],
    ["repeat Auto", target],
    ["JPEG", jpeg],
    ["JPEG increments", jpeg],
    ["incremental DNG", dng],
  ]) {
    await row(label, async ({ copy, evidence }) => {
      const id = await copy(base);
      if (label === "repeat Auto") await set(id, auto);
      if (label === "JPEG increments") await set(id, { IncrementalTemperature: 20, IncrementalTint: 1 });
      evidence.before = await read(id);
      if (label === "incremental DNG")
        assert.ok(
          evidence.before.WhiteBalance === "As Shot" && increments.every((key) => evidence.before[key] === 0),
          `fixture: --dng must be an increment-storing DNG still at As Shot 0/0, such as a fresh import of one exported from a JPEG; its copy reads ${evidence.before.WhiteBalance} ${increments.map((key) => evidence.before[key]).join("/")}`,
        );
      const before = label === "healthy" && (await history(id));
      await set(id, label === "repeat Auto" ? auto : shot);
      evidence.after = await read(id);
      if (label === "healthy") {
        matches(evidence.before, master);
        matches(evidence.after, master);
        evidence.steps = (await history(id)).slice(before.length);
        assert.deepEqual(
          evidence.steps.map((step) => step.name),
          ["Set White Balance Custom", "Set White Balance As Shot"],
        );
      } else if (label === "repeat Auto") {
        rawPair(evidence.before, "Auto");
        rawPair(evidence.after, "Auto");
      } else {
        assert.equal(evidence.before.WhiteBalance, label === "JPEG increments" ? "Custom" : "As Shot");
        assert.deepEqual(
          increments.map((key) => evidence.before[key]),
          label === "JPEG increments" ? [20, 1] : [0, 0],
        );
        assert.equal(evidence.after.WhiteBalance, "As Shot");
        assert.deepEqual(
          increments.map((key) => evidence.after[key]),
          [0, 0],
        );
        for (const key of sliders) assert.equal(evidence.after[key], undefined, key);
      }
    });
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values: ids } = parseArgs({
    options: Object.fromEntries(
      ["source", "target", "stale", "jpeg", "dng", "probe", "evidence"].map((key) => [key, { type: "string" }]),
    ),
  });
  if (ids.probe) assert.ok(["before", "after"].includes(ids.probe));
  for (const key of ids.probe ? ["target", "stale"] : ["source", "target", "stale", "jpeg", "dng"])
    assert.match(ids[key] ?? "", /^\d+$/, "Missing catalog id --" + key);
  const report = createReport("White balance modes");
  const { session, catalogPath } = await openLiveSession();
  try {
    await runModes(
      {
        session,
        report,
        history: (id) =>
          pollCatalog(
            () => developHistory(catalogPath, id),
            () => false,
          ),
        cleanupPreset: (file, name) => removeStepPreset(file, name, PLUGIN_PRESETS_DIR),
      },
      ids,
    );
    report.finish({ ids });
  } finally {
    await session.stop();
  }
}
