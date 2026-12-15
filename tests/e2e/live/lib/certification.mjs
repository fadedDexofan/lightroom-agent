import fs from "node:fs";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";
import { showLightroomModule } from "./ax.mjs";
import { measureChange } from "./preview.mjs";

const entriesOf = (rawAnswer) => {
  const entries = rawAnswer?.settings?.MaskGroupBasedCorrections;
  return Array.isArray(entries) ? entries : [];
};

export function maskCount(rawAnswer) {
  return entriesOf(rawAnswer).length;
}

export const STROKE_STEP = "spot stroke";
const REMOVE_TYPE = "heal_patchmatch";
const REMOVE_TITLE = "Create Remove Spot";
const SPOT_STEPS = {
  "spot heal": { spotType: "heal", history: ["Create Heal Spot"] },
  "spot remove": { spotType: REMOVE_TYPE, history: [REMOVE_TITLE, "Update AI Settings"] },
  [STROKE_STEP]: { spotType: REMOVE_TYPE, history: [REMOVE_TITLE] },
};
const SPOT_TOLERANCE = 1e-5;

const errorOf = (answer) => answer.envelope?.error ?? answer.text;

const FIXTURE_LISTS = {
  MaskGroupBasedCorrections: (settings) => settings.MaskGroupBasedCorrections,
  RetouchAreas: (settings) => settings.RetouchAreas,
  FilterList: (settings) => settings.FilterList?.Filters,
};
const FIXTURE_VALUES = {
  CropLeft: 0,
  CropTop: 0,
  CropRight: 1,
  CropBottom: 1,
  CropAngle: 0,
  Exposure2012: 0,
  Contrast2012: 0,
  Highlights2012: 0,
  Shadows2012: 0,
  Whites2012: 0,
  Blacks2012: 0,
  Texture: 0,
  Clarity2012: 0,
  Dehaze: 0,
  Vibrance: 0,
  Saturation: 0,
  WhiteBalance: "As Shot",
  ConvertToGrayscale: false,
  PerspectiveVertical: 0,
  PerspectiveHorizontal: 0,
  PerspectiveRotate: 0,
  PerspectiveAspect: 0,
  PerspectiveScale: 100,
  PerspectiveUpright: 0,
  ...Object.fromEntries(
    ["Hue", "Saturation", "Luminance"].flatMap((part) =>
      ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"].map((color) => [
        `${part}Adjustment${color}`,
        0,
      ]),
    ),
  ),
};
export const FIXTURE_STATE_KEYS = [...Object.keys(FIXTURE_LISTS), ...Object.keys(FIXTURE_VALUES)];

export function fixtureStateProblems(settings) {
  const listed = Object.entries(FIXTURE_LISTS)
    .filter(([, listOf]) => (listOf(settings) ?? []).length > 0)
    .map(([key]) => key);
  const valued = Object.entries(FIXTURE_VALUES)
    .filter(([key, value]) => key in settings && settings[key] !== value)
    .map(([key]) => key);
  return [...listed, ...valued];
}

const RAW_FILE = /\.(arw|cr2|cr3|nef|nrw|dng|raf|orf|rw2|pef|srw)$/i;
export const FIXTURE_BASELINE_KEYS = [...FIXTURE_STATE_KEYS, "CameraProfile", "Look"];

export const isRawFixture = (file) => RAW_FILE.test(file ?? "");

export function fixtureBaselineProblems(settings, raw) {
  const profile = raw
    ? [settings.CameraProfile !== "Adobe Standard" && "CameraProfile", settings.Look?.Name !== "Adobe Color" && "Look"]
    : [settings.Look !== undefined && "Look"];
  return [...fixtureStateProblems(settings), ...profile.filter(Boolean)];
}

export function uncertifiedFixtures(read, photoIds) {
  const settingsOf = new Map((read.photos ?? []).map((photo) => [String(photo.photo_id), photo.settings ?? {}]));
  return photoIds.flatMap((photoId) => {
    const settings = settingsOf.get(String(photoId));
    if (!settings) return [{ photo_id: String(photoId), keys: ["not returned by the read"] }];
    const keys = fixtureStateProblems(settings);
    return keys.length > 0 ? [{ photo_id: String(photoId), keys }] : [];
  });
}

export async function clearMasks(toolData, photoIds) {
  const cleared = [];
  for (const photoId of photoIds) {
    if ((await toolData("list_masks", { photo_ids: [photoId] })).count > 0) {
      await toolData("delete_masks", { photo_ids: [photoId], all: true });
      cleared.push(photoId);
    }
  }
  return cleared;
}

export function fixturesNotProvenReset(answer, photoIds) {
  const reset = new Set(
    (answer.data?.results ?? []).filter((result) => result.status === "reset").map((result) => String(result.photo_id)),
  );
  return photoIds.filter((photoId) => !reset.has(String(photoId)));
}

export const REGION_RENDERS = {
  "sky batch": {
    regions: [
      { name: "sky", x0: 0.06, y0: 0.02, x1: 0.2, y1: 0.12 },
      { name: "ground", x0: 0.35, y0: 0.72, x1: 0.5, y1: 0.8 },
    ],
    changed: "sky",
    untouched: "ground",
    direction: -1,
    check: "region_contrast",
  },
};

export function regionRender({ changed, untouched, direction, check }, deltas) {
  return { check, measured: { deltas, changed, untouched, direction } };
}

export const DEPTH_STEP = "depth range";
export const NOT_EXERCISED = ["depth range (needs a photo with device depth)"];
const LOCAL_SCALES_NOT_EXERCISED =
  "local slider stored scales (written and checked through the plug-in's own LOCAL_KEYS formula, so not observed independently)";
const NO_PRESET_STEP = "applying a plug-in preset that carries masks (the run has no preset with masks step)";
export const INVERTED_COPY_STEP = "inverted copy";
export const INVERTED_IN_PLACE_STEP = "inverted in place";
const NO_INVERTED_COPY_STEP = "inverted copies (the run has no inverted copy step)";
const NO_INVERTED_IN_PLACE_STEP = "in-place inversion (the run has no inverted in place step)";

export function requireThrowaway(status) {
  if (status?.throwaway_catalog !== true) {
    throw new Error("the open catalog is not the live kit's throwaway catalog; nothing certified");
  }
}

const problemPosition = (problem) => {
  const match = /^existing mask (\d+)\b/.exec(problem);
  return match ? Number(match[1]) : null;
};

function writtenBy(before, after) {
  const held = new Map(entriesOf(before).map((entry) => [String(entry.CorrectionID), entry]));
  const positions = new Set();
  entriesOf(after).forEach((entry, index) => {
    const was = held.get(String(entry.CorrectionID));
    if (was === undefined || firstChange(was, entry) !== null) positions.add(index + 1);
  });
  return positions;
}

function restoredExactly(before, after) {
  const was = entriesOf(before);
  const now = entriesOf(after);
  return (
    was.length === now.length &&
    was.every((entry, index) => String(entry.CorrectionID) === String(now[index].CorrectionID)) &&
    was.every((entry, index) => firstChange(entry, now[index]) === null)
  );
}

export const THRESHOLDS = {
  min_change: 0.05,
  max_untouched_change: 0.01,
  min_radial_iou: 0.8,
  min_changed_share: 0.005,
  min_share_in_region: 0.7,
  min_contrast_change: 0.01,
  min_contrast_ratio: 5,
  max_region_mean_change: 0.01,
};

const RENDER_CHECKS = {
  radial_iou: ({ iou }, t) => iou >= t.min_radial_iou,
  region_moves: ({ deltas, changed, untouched, direction }, t) =>
    (direction > 0 ? deltas[changed] >= t.min_change : deltas[changed] <= -t.min_change) &&
    Math.abs(deltas[untouched]) < t.max_untouched_change,
  regions_swap: ({ deltas, brightened, darkened }, t) =>
    deltas[brightened] >= t.min_change && deltas[darkened] <= -t.min_change,
  region_contrast: ({ deltas, changed, untouched, direction }, t) =>
    direction * deltas[changed] >= t.min_contrast_change &&
    Math.abs(deltas[changed]) >= t.min_contrast_ratio * Math.abs(deltas[untouched]),
  region_means_kept: ({ region_mean_change, rest_mean_change }, t) =>
    Math.abs(region_mean_change) <= t.max_region_mean_change && Math.abs(rest_mean_change) <= t.max_region_mean_change,
  darkens: ({ darkened }, t) => darkened >= t.min_changed_share,
  darkens_within: ({ darkened, share_in_region, brightened }, t) =>
    darkened >= t.min_changed_share && share_in_region >= t.min_share_in_region && brightened < t.min_changed_share,
  changes_within: ({ changed, share_in_region }, t) =>
    changed >= t.min_changed_share && share_in_region >= t.min_share_in_region,
};

export function renderPasses(rendered, thresholds = THRESHOLDS) {
  return RENDER_CHECKS[rendered.check](rendered.measured, thresholds);
}

const entryOf = (rawAnswer, id) => entriesOf(rawAnswer).find((entry) => String(entry.CorrectionID) === String(id));

const isText = (value) => typeof value === "string";
const LIGHTROOM_FILLS = {
  entry: {
    CorrectionSyncID: () => true,
    CorrectionReferenceX: () => true,
    CorrectionReferenceY: () => true,
    LocalCurveRefineSaturation: () => true,
  },
  component: {
    MaskSyncID: (value, holder) => isText(value) && holder.What !== "Mask/Image",
    Flipped: (value, holder) => holder.What === "Mask/CircularGradient" && value === (holder.MaskInverted !== true),
  },
  paint: { MaskID: isText, MaskSyncID: isText },
  range: {
    Invert: (value) => value === false,
    LuminanceDepthSampleInfo: (value, holder) => isText(value) && (holder.Type === 2 || holder.Type === -1),
  },
};

function placeOf(holder, holderKey) {
  if (holderKey === "CorrectionRangeMask") return "range";
  if (holder.What === "Correction") return "entry";
  if (holder.What === "Mask/Paint") return "paint";
  if (typeof holder.What === "string" && holder.What.startsWith("Mask/")) return "component";
  return null;
}

function filledOnWrite(key, value, holder, holderKey) {
  const rule = LIGHTROOM_FILLS[placeOf(holder, holderKey)]?.[key];
  return rule !== undefined && rule(value, holder);
}

const isPlainObject = (value) => typeof value === "object" && value !== null && !Array.isArray(value);
const fieldPath = (path, key) => (path === "" ? key : `${path}.${key}`);

function firstChange(before, after, path = "", holderKey = null) {
  if (Array.isArray(before) && Array.isArray(after)) {
    if (before.length !== after.length) return path;
    for (const [index, item] of before.entries()) {
      const change = firstChange(item, after[index], `${path}[${index}]`);
      if (change !== null) return change;
    }
    return null;
  }
  if (isPlainObject(before) && isPlainObject(after)) {
    for (const key of Object.keys(before).sort()) {
      const at = fieldPath(path, key);
      if (!Object.hasOwn(after, key)) return at;
      const change = firstChange(before[key], after[key], at, key);
      if (change !== null) return change;
    }
    const added = Object.keys(after)
      .sort()
      .find((key) => !Object.hasOwn(before, key) && !filledOnWrite(key, after[key], after, holderKey));
    return added === undefined ? null : fieldPath(path, added);
  }
  return isDeepStrictEqual(before, after) ? null : path;
}

export function entryChange(entries, after, id) {
  const was = entries.find((entry) => String(entry.CorrectionID) === String(id));
  const held = after.find((entry) => String(entry.CorrectionID) === String(id));
  if (held === undefined) return `entry ${id} is not on the photo after the call`;
  const change = firstChange(was, held);
  return change === null ? null : `entry ${id} changed at ${change}`;
}

export const changedEntries = (before, after, exceptIds = []) =>
  before
    .map((entry) => String(entry.CorrectionID))
    .filter((id) => !exceptIds.includes(id))
    .map((id) => entryChange(before, after, id))
    .filter((change) => change !== null);

const unchangedEntryProblem = (before, after, id) => entryChange(entriesOf(before), entriesOf(after), id);

const toolIdsOf = (entry) => (entry?.CorrectionMasks ?? []).map((component) => String(component.MaskID));

function keptEntryProblem(before, after, id) {
  const held = entryOf(after, id);
  if (held === undefined) return `entry ${id} is not on the photo after the call`;
  const was = toolIdsOf(entryOf(before, id));
  const now = toolIdsOf(held);
  return isDeepStrictEqual(was, now)
    ? null
    : `entry ${id} did not keep its tool ids: ${was.join(", ")} before, ${now.join(", ")} after`;
}

const VOIDED_BY_AI_UPDATE = /Update AI Settings/;
const LIGHTROOM_FOUND_NOTHING = /^Lightroom found no/;

function refusalClass(answer) {
  if (answer.outcome === "failed") return "failed";
  if (answer.outcome === "unknown" && VOIDED_BY_AI_UPDATE.test(errorOf(answer) ?? "")) return "unknown";
  return null;
}

function onlyNothingFound(answer, allowed = []) {
  const stopped = [
    ...(answer.envelope?.failed ?? []).map((entry) => ({ ...entry, voided: false })),
    ...(answer.envelope?.unknown ?? []).map((entry) => ({ ...entry, voided: true })),
  ];
  return (
    answer.outcome === "partial" &&
    stopped.length > 0 &&
    stopped.every(
      (entry) =>
        allowed.includes(String(entry.photo_id)) &&
        LIGHTROOM_FOUND_NOTHING.test(entry.reason ?? "") &&
        (!entry.voided || VOIDED_BY_AI_UPDATE.test(entry.reason)),
    )
  );
}

function problemOf(
  {
    failure,
    added,
    expectRefusal,
    answer,
    before,
    after,
    admission,
    rendered,
    landed_ms: landedMs,
    render_cap_ms: capMs,
    unchangedEntry,
    keptEntry,
    nothingFoundAllowed,
  },
  thresholds,
) {
  if (failure) return failure;
  if (expectRefusal && !answer.isError) return "expected a refusal, the tool succeeded";
  if (expectRefusal && refusalClass(answer) === null) {
    return `expected a refusal with nothing changed (outcome failed, or unknown naming Update AI Settings), got ${answer.outcome}: ${errorOf(answer)}`;
  }
  if (expectRefusal && !LIGHTROOM_FOUND_NOTHING.test(errorOf(answer) ?? "")) {
    return `expected Lightroom to find nothing, but the call was refused for another reason: ${errorOf(answer)}`;
  }
  if (!expectRefusal && answer.isError && !onlyNothingFound(answer, nothingFoundAllowed))
    return `tool failed: ${errorOf(answer)}`;
  const found = maskCount(after) - maskCount(before);
  if (found !== added) return `expected ${added} mask(s) added, found ${found}`;
  if (expectRefusal && !restoredExactly(before, after)) return "the masks are not back exactly after the refusal";
  const problems = admission?.photo?.schema_problems;
  if (!Array.isArray(problems)) return "the admission read returned no schema check for the photo";
  const written = writtenBy(before, after);
  const judged = problems.filter(
    (problem) => problemPosition(problem) === null || written.has(problemPosition(problem)),
  );
  if (judged.length > 0) return `masks left the pinned format: ${judged.join("; ")}`;
  const unchanged = unchangedEntry === undefined ? null : unchangedEntryProblem(before, after, unchangedEntry);
  if (unchanged !== null) return unchanged;
  const kept = keptEntry === undefined ? null : keptEntryProblem(before, after, keptEntry);
  if (kept !== null) return kept;
  if (rendered && !Object.hasOwn(RENDER_CHECKS, rendered.check))
    return `rendered check ${rendered.check} is not one this kit judges: ${JSON.stringify(rendered.measured)}`;
  if (rendered && !renderPasses(rendered, thresholds)) {
    const landing = landedMs === null ? `the expected change never landed within ${capMs / 1000} s; ` : "";
    return `${landing}rendered check ${rendered.check} failed: ${JSON.stringify(rendered.measured)}`;
  }
  return null;
}

export function requireRemoval(answer, count) {
  if (answer.outcome !== "done") throw new Error(errorOf(answer) ?? answer.outcome);
  if (answer.data?.removed !== count) throw new Error(`confirmed ${answer.data?.removed ?? 0} of ${count}`);
}

export async function cleanupCopies(session, copies, evidence, readRaw, log) {
  const passed = [];
  for (const id of copies) {
    const entry = evidence.find((step) => step.photo_id === id || step.photo_ids?.includes(id));
    if (entry && evaluateStep(entry).passed) {
      passed.push(id);
      continue;
    }
    const kept = `kept copy ${id} for ${entry?.name ?? "incomplete setup"}`;
    try {
      log(`${kept}, last read ${JSON.stringify(await readRaw(id))}`);
    } catch (error) {
      const last = entry?.photo_id === id && (entry.after ?? entry.answered ?? entry.before);
      log(`${kept}, final read failed (${error.message}), last read ${last ? JSON.stringify(last) : "none"}`);
    }
  }
  if (!passed.length) return;
  try {
    const answer = await session.tool("remove_photos_from_catalog", { photo_ids: passed, confirm: true });
    requireRemoval(answer, passed.length);
  } catch (error) {
    await session.stop();
    throw new Error(`Unconfirmed removal of copies ${passed.join(", ")}: ${error.message}`, { cause: error });
  }
}

export const PRESET_STEP = "preset with masks";
const SUBJECT_SUBTYPE = 1;

export function removeStepPreset(file, presetName, folder) {
  if (typeof file !== "string" || file === "") return "create_develop_preset returned no preset file";
  let stat;
  try {
    stat = fs.lstatSync(file);
  } catch (error) {
    return `the preset file ${file} could not be read: ${error.message}`;
  }
  if (stat.isSymbolicLink()) return `the preset file ${file} is a link; not removed`;
  if (!stat.isFile()) return `the preset path ${file} is not a regular file; not removed`;
  let real;
  let home;
  try {
    real = fs.realpathSync(file);
    home = fs.realpathSync(folder);
  } catch (error) {
    return `the preset file ${file} or its folder could not be resolved: ${error.message}`;
  }
  if (path.dirname(real) !== home) return `the preset file ${file} is not in ${folder}; not removed`;
  if (path.basename(real) !== `${presetName}.lrtemplate`)
    return `the preset file ${file} is not named ${presetName}.lrtemplate; not removed`;
  try {
    fs.unlinkSync(real);
  } catch (error) {
    return `the preset file ${file} could not be removed: ${error.message}`;
  }
  return true;
}

export function finishPreset(entry, preset, name, folder, log) {
  if (!preset) return;
  entry.preset = { name, uuid: preset.uuid, file: preset.file };
  if (!evaluateStep(entry).passed) {
    log(`kept preset for ${entry.name} on copy ${entry.photo_id}: ${JSON.stringify(entry.preset)}`);
    return;
  }
  entry.preset_removed = removeStepPreset(preset.file, name, folder);
  if (entry.preset_removed !== true) log(`preset cleanup failed for ${entry.name}: ${entry.preset_removed}`);
}

function presetProblemOf({ before, after, data, rendered }) {
  if (!rendered) return "the step recorded no render check";
  const held = entriesOf(before).map((entry) => String(entry.CorrectionID));
  const now = entriesOf(after);
  if (now.some((entry) => held.includes(String(entry.CorrectionID))))
    return "a mask that was on the photo before the preset is still there";
  if (now.length !== 1) return `expected the preset's one mask after the apply, found ${now.length}`;
  const subject = (now[0].CorrectionMasks ?? []).find(
    (component) => component?.What === "Mask/Image" && component.MaskSubType === SUBJECT_SUBTYPE,
  );
  if (!subject) return "the mask after the apply holds no Subject component";
  if ((subject.ErrorReason ?? 0) !== 0)
    return `Lightroom could not compute the Subject (ErrorReason ${subject.ErrorReason})`;
  if (!(typeof subject.MaskDigest === "string" && subject.MaskDigest !== ""))
    return "the Subject was not computed for the photo: it holds no MaskDigest";
  const named = (data?.replaced_masks ?? []).flatMap((photo) => photo.masks ?? []).map((mask) => String(mask.mask_id));
  if (!isDeepStrictEqual(named, held))
    return `replaced_masks named ${JSON.stringify(named)}, not the masks the photo held ${JSON.stringify(held)}`;
  return null;
}

function listOf(read, key, noun, when) {
  const entries = read.settings[key];
  if (entries === undefined || entries === null) return { entries: [] };
  if (!Array.isArray(entries)) return { problem: `${key} ${when} is not a list` };
  if (entries.some((entry) => !isPlainObject(entry)))
    return { problem: `the read ${when} holds a ${noun} that is not an entry` };
  return { entries };
}

const closeTo = (expected, actual) =>
  typeof expected === "number" &&
  typeof actual === "number" &&
  Math.abs(expected - actual) <= SPOT_TOLERANCE * Math.max(1, Math.abs(expected));

const BEFORE = "before the call";
const ANSWERED = "when the call answered";
const AFTER = "after the call";

function processedProblemOf({ name, before, data }, added, read, when) {
  const mask = Array.isArray(added.Masks) && isPlainObject(added.Masks[0]) ? added.Masks[0] : null;
  if (mask?.MaskID === undefined || mask.MaskID === null)
    return `the new spot has no MaskID ${when}, so Lightroom did not process it`;
  const { entries: held, problem: heldProblem } = listOf(before, "RetouchInfo", "derived spot row", BEFORE);
  if (heldProblem) return heldProblem;
  const { entries: now, problem: nowProblem } = listOf(read, "RetouchInfo", "derived spot row", when);
  if (nowProblem) return nowProblem;
  if (name === STROKE_STEP) {
    if (!isDeepStrictEqual(now, held)) return `RetouchInfo changed for a stroke ${when}`;
    if (mask.What !== "Mask/Paint") return `expected Mask/Paint ${when}`;
    if (!data?.spot_id || mask.MaskID !== data.spot_id) return `the stroke MaskID differs from the reply ${when}`;
    const paint = data.params?.Masks?.[0];
    if (!(mask.Radius > 0 && closeTo(paint?.Radius, mask.Radius))) return `wrong stroke Radius ${when}`;
    if (!Array.isArray(mask.Dabs) || mask.Dabs.length < 2 || !isDeepStrictEqual(mask.Dabs, paint.Dabs))
      return `missing or changed stroke Dabs ${when}`;
    return null;
  }
  if (now.length !== held.length + 1)
    return `expected 1 derived spot row added to RetouchInfo ${when}, found ${now.length - held.length}, so Lightroom did not process the new spot`;
  if (held.some((row, index) => !isDeepStrictEqual(row, now[index])))
    return `a derived spot row (RetouchInfo) that was already there changed ${when}`;
  const row = now[now.length - 1];
  if (
    row.spotType !== added.SpotType ||
    !closeTo(mask.X, row.centerX) ||
    !closeTo(mask.Y, row.centerY) ||
    !closeTo(mask.SizeX, row.radius)
  )
    return `the new derived spot row (RetouchInfo) ${when} does not match the new spot: ${JSON.stringify(row)}`;
  return null;
}

const isTrace = (trace) =>
  isPlainObject(trace) &&
  Array.isArray(trace.history) &&
  trace.history.every(isPlainObject) &&
  (trace.last_export_timestamp === null || Number.isFinite(trace.last_export_timestamp));

function pathProblemOf(name, catalog) {
  if (!isTrace(catalog?.before) || !isTrace(catalog?.after))
    return "the step recorded no history steps and exported mark of the photo from the catalog";
  const held = catalog.before.history;
  const added = catalog.after.history
    .filter((step) => !held.some((known) => known.id === step.id))
    .map((step) => step.name);
  const { history } = SPOT_STEPS[name];
  if (!isDeepStrictEqual(added, history))
    return `expected the history steps ${JSON.stringify(history)}, found ${JSON.stringify(added)}`;
  if (catalog.before.last_export_timestamp !== catalog.after.last_export_timestamp)
    return "the call moved the photo's exported mark";
  return null;
}

function spotReadProblemOf(step, held, read, when) {
  const { entries: now, problem: nowProblem } = listOf(read, "RetouchAreas", "spot", when);
  if (nowProblem) return nowProblem;
  if (now.length !== held.length + 1) return `expected 1 spot added, found ${now.length - held.length} ${when}`;
  if (held.some((spot, index) => !isDeepStrictEqual(spot, now[index])))
    return `a spot that was already there changed ${when}`;
  const added = now[now.length - 1];
  const { spotType } = SPOT_STEPS[step.name];
  if (added.SpotType !== spotType) return `expected a ${spotType} spot, found ${added.SpotType} ${when}`;
  if (added.SpotType === REMOVE_TYPE && !(typeof added.pm_patch === "string" && added.pm_patch !== ""))
    return `the Remove spot holds no computed patch ${when}`;
  return processedProblemOf(step, added, read, when);
}

function spotProblemOf(step, thresholds) {
  const { name, failure, answer, before, answered, after, catalog, rendered } = step;
  if (failure) return failure;
  if (!answer) return "the step recorded no answer";
  if (typeof answer.isError !== "boolean") return "the step recorded no successful answer";
  if (answer.isError) return `tool failed: ${errorOf(answer)}`;
  if (answer.outcome !== "done") return `the answer's outcome was ${answer.outcome ?? "missing"}, not done`;
  if (!before) return "the step recorded no read before the call";
  if (!answered) return "the step recorded no read when the call answered";
  if (!after) return "the step recorded no read after the call";
  if (!isPlainObject(before.settings)) return "the read before the call holds no settings";
  if (!isPlainObject(answered.settings)) return "the read when the call answered holds no settings";
  if (!isPlainObject(after.settings)) return "the read after the call holds no settings";
  const { entries: held, problem: heldProblem } = listOf(before, "RetouchAreas", "spot", BEFORE);
  if (heldProblem) return heldProblem;
  for (const [read, when] of [
    [answered, ANSWERED],
    [after, AFTER],
  ]) {
    const problem = spotReadProblemOf(step, held, read, when);
    if (problem) return problem;
  }
  const offPath = pathProblemOf(name, catalog);
  if (offPath) return offPath;
  if (rendered?.check !== "changes_within")
    return `the step recorded no changes_within render check${rendered ? ` (it recorded ${rendered.check})` : ""}`;
  if (typeof rendered.measured?.changed !== "number" || typeof rendered.measured?.share_in_region !== "number")
    return "the changes_within render check holds no numeric measurements";
  if (!renderPasses(rendered, thresholds))
    return `rendered check ${rendered.check} failed: ${JSON.stringify(rendered.measured)}`;
  return null;
}

export function missingDepthMap(name, outcome, error) {
  return name === DEPTH_STEP && outcome === "failed" && /\bno depth map\b/.test(error);
}

function rangeViewProblem({ name, answer, rangeView: { switched, before, after, phases } }) {
  if (switched) return "the range write did not return to Library";
  if (!isDeepStrictEqual(before, after)) return "the range write changed the selection";
  if (answer.text.includes("could not restore the view")) return answer.text;
  const expected = name === DEPTH_STEP ? ["photo_open", "view_restore", "handler"] : ["handler"];
  if (!isDeepStrictEqual(phases, expected))
    return `expected range phases ${expected.join(", ")}, saw ${phases.join(", ") || "none"}`;
  return null;
}

export function evaluateStep(step, thresholds = THRESHOLDS) {
  if (step.rangeView && !step.failure) {
    const problem = rangeViewProblem(step);
    if (problem) return { name: step.name, passed: false, problem };
  }
  if (!step.failure && step.answer && missingDepthMap(step.name, step.answer.outcome, errorOf(step.answer)))
    return { name: step.name, notExercised: `${step.name} (Lightroom found no depth map in the supplied depth photo)` };
  const spot = Object.hasOwn(SPOT_STEPS, step.name);
  let problem;
  if (spot) {
    try {
      problem = spotProblemOf(step, thresholds);
    } catch (error) {
      problem = `the spot step could not be judged: ${error.message}`;
    }
  } else {
    problem = problemOf(step, thresholds) ?? (step.name === PRESET_STEP ? presetProblemOf(step) : null);
  }
  if (!problem && typeof step.after?.settings?.ProcessVersion !== "string")
    problem = "the read after the call holds no ProcessVersion";
  if (problem) return { name: step.name, passed: false, problem, ...(spot ? { spot } : {}) };
  const passed = {
    name: step.name,
    passed: true,
    rendered: Boolean(step.rendered),
    process_version: step.after.settings.ProcessVersion,
    ...(spot ? { spot } : {}),
  };
  return step.expectRefusal ? { ...passed, refusal: refusalClass(step.answer) } : passed;
}

async function librarySelection(session, showModule) {
  const { switched } = await showModule("Library");
  const selection = [];
  for (;;) {
    const { data } = await session.toolOrThrow("get_selected_photos", { offset: selection.length });
    for (const photo of data.photos) selection.push(photo.photo_id);
    if (!data.has_more) return { switched, selection: selection.sort() };
  }
}

function rangePhases(log, start) {
  const current = fs.readFileSync(log);
  const bytes = fs.statSync(log).ino === start.ino ? current : Buffer.concat([fs.readFileSync(log + ".1"), current]);
  const lines = bytes.subarray(start.size).toString();
  return Array.from(
    lines.matchAll(/Phase id=\S+ action=create_range_mask phase=(photo_open|view_restore|handler)\b/g),
    (match) => match[1],
  );
}

export async function observeCall(
  session,
  photoId,
  call,
  { readOnAnswer, measure, rangeLog, showModule = showLightroomModule } = {},
) {
  let answer;
  let answered;
  const rangeView = rangeLog ? { before: (await librarySelection(session, showModule)).selection } : undefined;
  const respond = async () => {
    const start = rangeLog && fs.statSync(rangeLog);
    answer = await call();
    if (rangeView) {
      const { switched, selection } = await librarySelection(session, showModule);
      Object.assign(rangeView, { switched, after: selection, phases: rangePhases(rangeLog, start) });
    }
    if (readOnAnswer) answered = await readOnAnswer(photoId);
  };
  let pixels;
  if (measure) pixels = await measureChange(session, photoId, respond, measure);
  else await respond();
  return { answer, answered, pixels, rangeView };
}

export function judgeRun(evidence, thresholds = THRESHOLDS) {
  const steps = [];
  let notExercised = NOT_EXERCISED;
  for (const entry of evidence) {
    const step = evaluateStep(entry, thresholds);
    if (step.name === DEPTH_STEP) notExercised = step.notExercised ? [step.notExercised] : [];
    if (!step.notExercised) steps.push(step);
    if (step.passed && entry.preset_removed !== undefined && entry.preset_removed !== true)
      steps.push({ name: `${step.name} cleanup`, passed: false, problem: entry.preset_removed });
  }
  if (!evidence.some((entry) => entry.name === PRESET_STEP)) notExercised = [...notExercised, NO_PRESET_STEP];
  if (!evidence.some((entry) => entry.name === INVERTED_COPY_STEP))
    notExercised = [...notExercised, NO_INVERTED_COPY_STEP];
  if (!evidence.some((entry) => entry.name === INVERTED_IN_PLACE_STEP))
    notExercised = [...notExercised, NO_INVERTED_IN_PLACE_STEP];
  return { steps, notExercised };
}

function spotCertification(steps) {
  const spots = { checks: [] };
  const failures = [];
  for (const [field, names] of [
    ["process_versions", Object.keys(SPOT_STEPS).filter((name) => name !== STROKE_STEP)],
    ["stroke_process_versions", [STROKE_STEP]],
  ]) {
    const runs = steps.filter((step) => names.includes(step.name));
    if (!runs.length) continue;
    const problems = names
      .filter((name) => !runs.some((step) => step.name === name))
      .map((name) => `${name}: did not run`);
    for (const step of runs) {
      if (!step.passed) problems.push(`${step.name}: ${step.problem}`);
    }
    const versions = [...new Set(runs.map((step) => step.process_version))];
    if (!problems.length && versions.length !== 1)
      problems.push(`the spot steps passed on different process versions (${versions.join(", ")})`);
    if (problems.length) failures.push(...problems);
    else {
      spots[field] = versions;
      spots.checks.push(...names);
    }
  }
  return {
    ...(spots.checks.length && { spots }),
    ...(failures.length && { spot_failures: failures }),
  };
}

export function buildCertificationRecord(
  status,
  allSteps,
  now,
  { kitCommit, notExercised = NOT_EXERCISED, ranges, thresholds = THRESHOLDS, judgedFrom } = {},
) {
  const steps = allSteps.filter((step) => !step.spot);
  if (!status.running.build) throw new Error("Lightroom reports no build number; nothing certified");
  if (steps.length === 0) throw new Error("no checks ran; nothing certified");
  const failed = steps.filter((step) => !step.passed);
  if (failed.length > 0) {
    throw new Error(`certification failed: ${failed.map((step) => `${step.name}: ${step.problem}`).join("; ")}`);
  }
  return {
    lightroom: {
      version: status.running.version,
      build: status.running.build,
      version_table: status.running.version_table,
    },
    process_versions: [...new Set(steps.map((step) => step.process_version))].sort(),
    certified_at: now.toISOString(),
    checks: steps.map((step) => step.name),
    rendered_checks: steps.filter((step) => step.rendered).map((step) => step.name),
    ...(steps.some((step) => step.refusal)
      ? { refusals: Object.fromEntries(steps.filter((step) => step.refusal).map((step) => [step.name, step.refusal])) }
      : {}),
    not_exercised: [LOCAL_SCALES_NOT_EXERCISED, ...notExercised],
    ...spotCertification(allSteps.filter((step) => step.spot)),
    kit_commit: kitCommit ?? null,
    thresholds,
    ...(judgedFrom ? { judged_from: judgedFrom } : {}),
    ...(ranges ? { ranges: { build: status.running.build, ...ranges } } : {}),
  };
}

export function certificationResult(status, steps, now, options = {}) {
  const record = buildCertificationRecord(status, steps, now, options);
  const stale = record.ranges?.stale_ranges ?? [];
  const lines = stale.map(
    (entry) =>
      `stale range ${entry.key}: table ${JSON.stringify(entry.table)}, Lightroom ${JSON.stringify(entry.live)}`,
  );
  if (lines.length)
    lines.push(
      `${lines.length} static range(s) in DEVELOP_KEYS differ from Lightroom ${record.lightroom.build}; the mask record was written, but correct the table before installing`,
    );
  for (const failure of record.spot_failures ?? []) {
    const admitted = record.spots?.process_versions ? "circles only" : record.spots ? "strokes only" : "no spot writes";
    lines.push(`spot step failed, so the record admits ${admitted}: ${failure}`);
  }
  return { record, exitCode: lines.length ? 1 : 0, lines };
}

export function writeCertification(file, record) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const temporary = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(temporary, `${JSON.stringify(record, null, 2)}\n`);
  fs.renameSync(temporary, file);
}
