#!/usr/bin/env node
import assert from "node:assert/strict";
import { parseArgs } from "node:util";
import { pathToFileURL } from "node:url";
import { requireRemoval } from "./lib/certification.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

export const OWN = {
  Exposure2012: { reference: 0.2, target: 1.4 },
  Sharpness: { reference: 40, target: 25 },
  SharpenRadius: { reference: 1, target: 1.5 },
  SharpenDetail: { reference: 25, target: 40 },
  SharpenEdgeMasking: { reference: 0, target: 30 },
  LuminanceSmoothing: { reference: 0, target: 45 },
  LuminanceNoiseReductionDetail: { reference: 50, target: 60 },
  LuminanceNoiseReductionContrast: { reference: 0, target: 10 },
  ColorNoiseReduction: { reference: 25, target: 40 },
  ColorNoiseReductionDetail: { reference: 50, target: 60 },
  ColorNoiseReductionSmoothness: { reference: 50, target: 60 },
};

export const LOOK = {
  Contrast2012: { reference: 30, target: 0 },
  Highlights2012: { reference: -40, target: 0 },
  Clarity2012: { reference: 15, target: 0 },
  Vibrance: { reference: 20, target: 0 },
};

const KEYS = [...Object.keys(OWN), ...Object.keys(LOOK)];
const valuesOf = (side) =>
  Object.fromEntries(Object.entries({ ...OWN, ...LOOK }).map(([key, values]) => [key, values[side]]));

export function isoOf(metadata) {
  const digits = String(metadata.iso_speed_rating ?? "").match(/\d+/);
  assert.ok(digits, `photo ${metadata.photo_id} has no ISO`);
  return Number(digits[0]);
}

export async function runLookOnly({ session, report }, { reference, target }) {
  const answer = (name, args) => session.tool(name, args, { timeoutMs: 300_000 });
  const data = async (name, args) => {
    const reply = await answer(name, args);
    assert.equal(reply.outcome, "done", JSON.stringify(reply.envelope));
    return reply.data;
  };
  const read = async (id) => (await data("get_develop_settings", { photo_ids: [id], keys: KEYS })).photos[0].settings;

  const evidence = { copies: [] };
  let pendingRemoval;
  try {
    const metadata = (await data("get_photo_metadata", { photo_ids: [reference, target] })).photos;
    evidence.iso = { reference: isoOf(metadata[0]), target: isoOf(metadata[1]) };
    assert.deepEqual(evidence.iso, { reference: 200, target: 6400 }, "the release check runs on ISO 200 and ISO 6400");
    for (const [base, name] of [
      [reference, "reference"],
      [target, "target"],
    ]) {
      const made = await data("create_virtual_copies", { photo_ids: [base], copy_name: "LRAGENT look-only " + name });
      const id = made.copies[0].copy_photo_id;
      assert.ok(id && id !== base);
      evidence.copies.push(id);
    }
    const [from, to] = evidence.copies;
    await data("set_develop_settings", { photo_ids: [from], settings: valuesOf("reference") });
    await data("set_develop_settings", { photo_ids: [to], settings: valuesOf("target") });
    evidence.reference = await read(from);
    evidence.before = await read(to);
    assert.deepEqual(evidence.reference, valuesOf("reference"), "the reference reads back as seeded");
    assert.deepEqual(evidence.before, valuesOf("target"), "the target reads back as seeded");
    evidence.match = await data("match_photo_style", { reference_photo_id: from, photo_ids: [to] });
    assert.equal(evidence.match.matched, 1);
    evidence.after = await read(to);
    for (const key of Object.keys(OWN)) assert.equal(evidence.after[key], evidence.before[key], key);
    for (const key of Object.keys(LOOK)) assert.equal(evidence.after[key], evidence.reference[key], key);
    pendingRemoval = "copies " + evidence.copies.join(", ");
    const removal = await answer("remove_photos_from_catalog", { photo_ids: evidence.copies, confirm: true });
    evidence.removal = removal.envelope;
    requireRemoval(removal, evidence.copies.length);
    report.check("look only", true, evidence);
  } catch (error) {
    report.check("look only", false, { ...evidence, error: error.message });
    if (pendingRemoval) throw new Error(`Unconfirmed removal of ${pendingRemoval}: ${error.message}`, { cause: error });
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values: ids } = parseArgs({
    options: Object.fromEntries(["reference", "target", "evidence"].map((key) => [key, { type: "string" }])),
  });
  for (const key of ["reference", "target"]) assert.match(ids[key] ?? "", /^\d+$/, "Missing catalog id --" + key);
  const report = createReport("Look-only style match");
  const { session } = await openLiveSession();
  try {
    await runLookOnly({ session, report }, ids);
    report.finish({ ids });
  } finally {
    await session.stop();
  }
}
