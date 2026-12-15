#!/usr/bin/env node
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { isDeepStrictEqual, parseArgs } from "node:util";
import { removeStepPreset, requireRemoval } from "./lib/certification.mjs";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { PLUGIN_PRESETS_DIR } from "./lib/paths.mjs";
import { createReport } from "./lib/proof.mjs";

const OUTDATED = "AI settings are out of date";
const NOT_COMPARED = new Set(["MaskGroupBasedCorrections", "Version"]);
const KEYS_PER_READ = 200;
const AI_TIMEOUT_MS = 300_000;
const FILL_WAIT_MS = 5_000;
const FILL_POLL_MS = 1_000;
const FILL_LIMIT_MS = 20_000;

export function refreshNamed(warnings, photoId) {
  const prefix = `Photo ${photoId}: Update AI Settings also changed `;
  const texts = (warnings ?? []).filter((text) => text.startsWith(prefix));
  const listed = texts.map((text) => text.slice(prefix.length));
  return {
    keys: listed.flatMap((text) => [...text.matchAll(/(?:^|, )([A-Za-z][A-Za-z0-9_]*) \(was /g)].map((m) => m[1])),
    truncated: listed.some((text) => / [0-9]+ more on the photo/.test(text)),
    warnings: texts.length,
  };
}

const stored = (value) =>
  value !== null && typeof value === "object" && Object.keys(value).length === 0 ? undefined : value;

function filledIn(key, before, after) {
  const asShot = (settings) => settings.WhiteBalance === undefined || settings.WhiteBalance === "As Shot";
  return (
    (key === "Temperature" || key === "Tint") && stored(before[key]) === undefined && asShot(before) && asShot(after)
  );
}

const uncomparable = (before, after) => new Set([...before.unavailable, ...after.unavailable]);

export function changedKeys(before, after) {
  const unavailable = uncomparable(before, after);
  return [...new Set([...Object.keys(before.settings), ...Object.keys(after.settings)])]
    .filter((key) => !NOT_COMPARED.has(key) && !unavailable.has(key))
    .filter((key) => !filledIn(key, before.settings, after.settings))
    .filter((key) => !isDeepStrictEqual(stored(before.settings[key]), stored(after.settings[key])))
    .sort();
}

const sameReading = (left, right) =>
  isDeepStrictEqual(left.settings, right.settings) &&
  isDeepStrictEqual([...left.unavailable].sort(), [...right.unavailable].sort());

export function refreshProblem({ named, before, after, written, derived = [] }) {
  if (named.warnings > 1) return `${named.warnings} refresh warnings for one photo`;
  const changed = changedKeys(before, after);
  const unavailable = uncomparable(before, after);
  const wrote = (key) =>
    derived.includes(key) ||
    (written !== null && key in written && isDeepStrictEqual(stored(after.settings[key]), stored(written[key])));
  for (const key of named.keys) {
    if (NOT_COMPARED.has(key)) return `the warning names ${key}`;
    if (unavailable.has(key)) continue;
    if (!changed.includes(key)) return `the warning names ${key}, which the reads show unchanged`;
    if (wrote(key)) return `the warning names ${key}, which the call itself wrote`;
  }
  if (!named.truncated) {
    const missing = changed.filter((key) => !named.keys.includes(key) && !wrote(key));
    if (missing.length) return `the warning leaves out ${missing.join(", ")}, which changed`;
  }
  return null;
}

const uncomparedNames = (named, before, after) => named.keys.filter((key) => uncomparable(before, after).has(key));

export async function runCollateral(
  session,
  report,
  ids,
  {
    presetFolder = PLUGIN_PRESETS_DIR,
    now = Date.now,
    sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
  } = {},
) {
  const kept = [];
  const passedCopies = [];
  const kitFor = (evidence) => {
    const kit = {
      async answer(tool, args, expected = ["done"]) {
        const entry = { tool, args };
        evidence.calls.push(entry);
        const reply = await session.tool(tool, args, { timeoutMs: AI_TIMEOUT_MS });
        entry.reply = reply.envelope;
        assert.ok(
          expected.includes(reply.outcome),
          `${tool} answered ${reply.outcome}: ${reply.envelope?.error ?? ""}`,
        );
        return reply;
      },
      async readAll(id) {
        const listed = (await kit.answer("get_develop_settings", { photo_ids: [id] })).data.photos[0];
        const unavailable = new Set(listed.unavailable ?? []);
        const names = listed.keys.map((key) => key.name).filter((name) => !unavailable.has(name));
        const settings = {};
        for (let at = 0; at < names.length; at += KEYS_PER_READ) {
          const keys = names.slice(at, at + KEYS_PER_READ);
          const row = (await kit.answer("get_develop_settings", { photo_ids: [id], keys }, ["done", "partial"])).data
            .photos[0];
          Object.assign(settings, row.settings);
          for (const key of row.unavailable ?? []) unavailable.add(key);
        }
        return { settings, unavailable: [...unavailable].sort() };
      },
      async copyOf(base, label) {
        const reply = await kit.answer("create_virtual_copies", { photo_ids: [base], copy_name: "LRAGENT " + label });
        const id = reply.data.copies[0].copy_photo_id;
        assert.ok(id && id !== base, "no new copy");
        evidence.copies.push(id);
        return id;
      },
      async freshness(id) {
        const reply = await kit.answer("render_photo", { photo_ids: [id], size: 256 }, ["done", "failed"]);
        if (reply.outcome === "done") return "current";
        const item = (reply.envelope?.failed ?? []).find((entry) => String(entry.photo_id) === String(id));
        assert.ok(item, `render_photo failed without a failed item for photo ${id}: ${reply.envelope?.error ?? ""}`);
        assert.ok(
          String(item.reason).includes(OUTDATED),
          `render_photo refused photo ${id} for another reason: ${item.reason}`,
        );
        return "outdated";
      },
      async settled(id, since) {
        let last = await kit.readAll(id);
        for (;;) {
          await sleep(FILL_POLL_MS);
          const read = await kit.readAll(id);
          const waited = now() - since;
          if (sameReading(last, read) && waited >= FILL_WAIT_MS) return read;
          if (waited >= FILL_LIMIT_MS)
            throw new Error(
              `photo ${id} still changed ${changedKeys(last, read).join(", ")} ${waited} ms after its render`,
            );
          last = read;
        }
      },
      async fresh(id) {
        const state = await kit.freshness(id);
        return { state, reading: await kit.settled(id, now()) };
      },
    };
    return kit;
  };
  async function row(label, exercise) {
    const evidence = { calls: [], copies: [] };
    try {
      const result = (await exercise(kitFor(evidence))) ?? {};
      report.check(label, true, { ...evidence, ...result });
      passedCopies.push(...evidence.copies);
      return result;
    } catch (error) {
      kept.push(...evidence.copies);
      report.check(label, false, { ...evidence, error: error.message });
      return null;
    }
  }

  const shared = { calls: [], copies: [] };
  const setup = kitFor(shared);
  const presetName = `LRAGENT ai collateral ${now()}`;
  let source;
  let preset;
  let presetSettings;
  try {
    source = await setup.copyOf(ids.current, "subject source");
    await setup.answer("create_mask", { photo_ids: [source], type: "subject" });
    const created = await setup.answer("create_develop_preset", {
      photo_ids: [source],
      preset_name: presetName,
      masks: true,
    });
    preset = created.data;
    presetSettings = (await setup.answer("get_develop_preset", { preset_uuid: preset.uuid, preset_scope: "plugin" }))
      .data.settings;
  } catch (error) {
    kept.push(...shared.copies);
    report.check("subject source and preset", false, { ...shared, error: error.message });
    return { kept, preset: preset && { name: presetName, uuid: preset.uuid, file: preset.file } };
  }
  report.check("subject source and preset", true, shared);
  let presetPassed = true;

  const writers = [
    {
      label: "create_mask",
      run: async (kit, id) => ({
        reply: await kit.answer("create_mask", { photo_ids: [id], type: "subject" }),
        written: null,
      }),
    },
    {
      label: "full copy_develop_settings",
      run: async (kit, id) => {
        const copySource = await kit.copyOf(ids.outdated, "copy source");
        await kit.answer("create_mask", { photo_ids: [copySource], type: "subject" });
        const held = await kit.readAll(copySource);
        const copy = { source_photo_id: copySource, photo_ids: [id] };
        const plan = (await kit.answer("copy_develop_settings", { ...copy, dry_run: true })).data;
        const detail = plan.details.find((entry) => entry.id === String(id));
        assert.ok(detail, "the dry run lists no detail for the target");
        assert.ok(
          detail.changes.every((change) => change.key !== "profile"),
          "the dry run pastes a profile onto a copy of the same photo",
        );
        const reply = await kit.answer("copy_develop_settings", copy);
        assert.equal(reply.data.copied, 1);
        assert.deepEqual(reply.data.computed, [id]);
        const written = Object.fromEntries(detail.changes.map(({ key }) => [key, held.settings[key]]));
        const modeWrites = detail.derived_on_write ?? [];
        const marker = modeWrites.length && held.settings.WhiteBalance === "Auto" ? ["AutoWhiteVersion"] : [];
        const derived = [...modeWrites, ...marker];
        return { reply, written, derived };
      },
    },
    {
      label: "apply_develop_preset",
      run: async (kit, id) => {
        const reply = await kit.answer("apply_develop_preset", {
          photo_ids: [id],
          preset_uuid: preset.uuid,
          preset_scope: "plugin",
          replace_masks: true,
        });
        assert.equal(reply.data.applied, 1);
        return { reply, written: presetSettings };
      },
      usesPreset: true,
    },
  ];
  for (const writer of writers) {
    const passed = await row(writer.label + " on an outdated copy", async (kit) => {
      if (!ids.outdated) return { exercised: false, reason: "no --outdated photo was given" };
      const id = await kit.copyOf(ids.outdated, writer.label);
      const { state, reading: before } = await kit.fresh(id);
      if (state !== "outdated")
        return { exercised: false, reason: `the copy of ${ids.outdated} reads current, so no outdated photo was made` };
      const { reply, written, derived } = await writer.run(kit, id);
      const after = await kit.readAll(id);
      const named = refreshNamed(reply.envelope.warnings, id);
      const problem = refreshProblem({ named, before, after, written, derived });
      if (problem) throw new Error(problem);
      const uncompared = uncomparedNames(named, before, after);
      if (named.keys.length === 0)
        return { exercised: false, reason: "the compute changed nothing outside the call's own writes", before, after };
      return { exercised: true, named: named.keys, uncompared, before, after };
    });
    if (!passed && writer.usesPreset) presetPassed = false;
  }

  const rendered = await row("render_photo temporary preset on a current copy", async (kit) => {
    const twin = await kit.copyOf(ids.current, "render twin");
    const target = await kit.copyOf(ids.current, "render source");
    const [twinFresh, targetFresh] = [await kit.fresh(twin), await kit.fresh(target)];
    for (const fresh of [twinFresh, targetFresh]) assert.equal(fresh.state, "current");
    const before = twinFresh.reading;
    const applied = await kit.answer("apply_develop_preset", {
      photo_ids: [twin],
      preset_uuid: preset.uuid,
      preset_scope: "plugin",
    });
    const after = await kit.readAll(twin);
    const twinNamed = refreshNamed(applied.envelope.warnings, twin);
    const problem = refreshProblem({ named: twinNamed, before, after, written: presetSettings });
    if (problem) throw new Error("twin apply: " + problem);
    const held = await kit.readAll(target);
    assert.deepEqual(changedKeys(targetFresh.reading, held), [], "the render source changed before its render");
    const reply = await kit.answer("render_photo", {
      photo_ids: [target],
      size: 1024,
      develop: { preset: { preset_uuid: preset.uuid, preset_scope: "plugin" } },
    });
    assert.equal(reply.data.route, "temporary_copy");
    assert.ok(reply.image?.data, "no image");
    const copyId = /^Photo ([0-9]+): Update AI Settings also changed /.exec(
      (reply.envelope.warnings ?? []).find((text) => text.includes(": Update AI Settings also changed ")) ?? "",
    )?.[1];
    const named = copyId ? refreshNamed(reply.envelope.warnings, copyId) : { keys: [], truncated: false, warnings: 0 };
    assert.notEqual(copyId, target, "the refresh warning names the source, not its temporary copy");
    assert.deepEqual(named.keys, twinNamed.keys, "the render and its twin apply name different refreshed keys");
    assert.deepEqual(changedKeys(held, await kit.readAll(target)), [], "render_photo changed its source");
    return {
      exercised: named.keys.length > 0,
      named: named.keys,
      twin: twinNamed.keys,
      unverified: "the temporary copy cannot be read; only its twin apply was observed, read at the same stage",
    };
  });
  if (!rendered) presetPassed = false;

  if (presetPassed) passedCopies.push(source);
  else kept.push(source);
  const result = { kept, preset: { name: presetName, uuid: preset.uuid, file: preset.file } };
  if (presetPassed) result.preset_removed = removeStepPreset(preset.file, presetName, presetFolder);
  if (passedCopies.length) {
    const removal = await session.tool("remove_photos_from_catalog", { photo_ids: passedCopies, confirm: true });
    requireRemoval(removal, passedCopies.length);
  }
  return result;
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values } = parseArgs({
    options: { outdated: { type: "string" }, evidence: { type: "string" } },
  });
  if (values.outdated) assert.match(values.outdated, /^\d+$/, "outdated");
  const report = createReport("AI compute collateral", ["--evidence", values.evidence]);
  const { session, marker } = await openLiveSession();
  try {
    const outcome = await runCollateral(session, report, {
      current: requireFixtureId(marker, "people_photo"),
      outdated: values.outdated,
    });
    if (outcome.kept.length) console.log(`kept copies ${outcome.kept.join(", ")} for the failed rows`);
    if (outcome.preset_removed === undefined) console.log(`kept preset ${JSON.stringify(outcome.preset)}`);
    else if (outcome.preset_removed !== true) report.check("preset cleanup", false, { reason: outcome.preset_removed });
    report.finish({ values, outcome });
  } finally {
    await session.stop();
  }
}
