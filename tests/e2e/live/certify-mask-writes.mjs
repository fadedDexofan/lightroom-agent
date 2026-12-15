#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  certificationResult,
  cleanupCopies,
  clearMasks,
  DEPTH_STEP,
  evaluateStep,
  FIXTURE_STATE_KEYS,
  fixturesNotProvenReset,
  INVERTED_COPY_STEP,
  INVERTED_IN_PLACE_STEP,
  judgeRun,
  observeCall,
  PRESET_STEP,
  REGION_RENDERS,
  finishPreset,
  regionRender,
  renderPasses,
  requireThrowaway,
  STROKE_STEP,
  THRESHOLDS,
  uncertifiedFixtures,
  writeCertification,
} from "./lib/certification.mjs";
import { developHistory, lastExportTimestamp, pollCatalog } from "./lib/catalog-db.mjs";
import { compareRanges } from "./lib/develop-ranges.mjs";
import { fixtureIdOrNull, openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { PLUGIN_PRESETS_DIR, REPO_ROOT } from "./lib/paths.mjs";
import {
  changedShare,
  changedWhere,
  decodeJpegBase64,
  detailLevel,
  ellipseInside,
  intersectionOverUnion,
  measureChange,
  regionDeltas,
  regionMeanChanges,
  sampledMaxLuminanceDifference,
} from "./lib/preview.mjs";

const AI_TIMEOUT_MS = 240_000;
const RENDER_WAIT_CAP_MS = 60_000;
const AI_AMOUNT = { local_Exposure: -1 };
const SETTLED = { minDetailRatio: 0.5, tries: 20 };
const NAMED_WAIT_MS = 15_000;
const NAMED_POLL_MS = 500;
const WHOLE_FRAME = { shape: "radial", center: { x: 0.5, y: 0.5 }, width: 2, height: 2, rotation: 0, feather: 0 };

function logStep(step) {
  if (step.notExercised) return console.log(`not exercised: ${step.notExercised}`);
  console.log(
    `${step.passed ? "pass" : "FAIL"} ${step.name}${step.problem ? `: ${step.problem}` : ""}${step.refusal ? ` (answered ${step.refusal})` : ""}`,
  );
}

function writeResult(status, steps, { notExercised, ranges, kitCommit, thresholds, judgedFrom, runFile }) {
  for (const step of steps) logStep(step);
  try {
    const { record, exitCode, lines } = certificationResult(status, steps, new Date(), {
      kitCommit,
      notExercised,
      ranges,
      thresholds,
      judgedFrom,
    });
    writeCertification(status.certification_file, record);
    console.log(
      `certified ${record.lightroom.build}, process versions ${record.process_versions.join(", ")}; record ${status.certification_file}; run ${runFile}`,
    );
    for (const line of lines) console.error(line);
    return exitCode;
  } catch (error) {
    console.error(`${error.message}; the previous record is unchanged; run ${runFile}`);
    return 1;
  }
}

const rejudgeAt = process.argv.indexOf("--rejudge");
if (rejudgeAt !== -1) {
  const runFile = path.resolve(process.argv[rejudgeAt + 1] ?? "");
  const run = JSON.parse(fs.readFileSync(runFile, "utf8"));
  const thresholds = { ...THRESHOLDS, ...run.thresholds };
  for (let at = process.argv.indexOf("--threshold"); at !== -1; at = process.argv.indexOf("--threshold", at + 1)) {
    const [key, value] = (process.argv[at + 1] ?? "").split("=");
    if (!(key in THRESHOLDS) || !Number.isFinite(Number(value)))
      throw new Error(`--threshold takes one of ${Object.keys(THRESHOLDS).join(", ")}=<number>`);
    thresholds[key] = Number(value);
  }
  const previews = runFile.replace(/\.json$/, "-previews");
  for (const step of run.steps) {
    const spec = REGION_RENDERS[step.name];
    if (!spec || !step.previews?.before || !step.previews?.after) continue;
    const [before, after] = [step.previews.before, step.previews.after].map(({ file }) =>
      decodeJpegBase64(fs.readFileSync(path.join(previews, file)).toString("base64")),
    );
    step.rendered = regionRender(spec, regionDeltas(before, after, spec.regions));
    console.log(
      `${step.name}: measured again from its saved previews with the kit's regions: ${JSON.stringify(step.rendered.measured.deltas)}`,
    );
  }
  const { steps, notExercised } = judgeRun(run.steps, thresholds);
  console.log(notExercised.length ? `not exercised: ${notExercised.join("; ")}` : "every step exercised");
  process.exit(
    writeResult(run.status, steps, {
      notExercised,
      ranges: run.ranges,
      kitCommit: run.kit_commit,
      thresholds,
      judgedFrom: runFile,
      runFile,
    }),
  );
}

const startedAt = new Date();
const { session, marker, catalogPath } = await openLiveSession();
const id = (key) => String(requireFixtureId(marker, key));
const ids = {
  wide: id("wide_plain"),
  ramp: id("ramp256"),
  chart: id("chart80"),
  arw14: id("arw_14bit"),
  arw12: id("arw_12bit"),
  orient1: id("orient_1"),
  pano: id("pano"),
  flat: id("flat_gray"),
  people: id("people_photo"),
};

async function toolData(name, args, options) {
  const answer = await session.tool(name, args, options);
  if (answer.isError) throw new Error(`${name} failed: ${answer.text}`);
  return answer.data;
}

const status = await toolData("get_mask_write_admission", {});
requireThrowaway(status);
console.log(`certifying ${status.running.build} on ${catalogPath}`);

const depthPhoto = fixtureIdOrNull(marker, "depth_heic");
const certified = depthPhoto === null ? Object.values(ids) : [...Object.values(ids), String(depthPhoto)];
const leftOver = await clearMasks(toolData, certified);
if (leftOver.length > 0) console.log(`deleted the masks left on these fixtures: ${leftOver.join(", ")}`);
const resetAnswer = await session.tool(
  "reset_develop_adjustments",
  { photo_ids: certified, confirm: true },
  { timeoutMs: AI_TIMEOUT_MS },
);
const unproven = fixturesNotProvenReset(resetAnswer, certified);
if (unproven.length > 0) {
  const read = await toolData("get_develop_settings", { photo_ids: unproven, keys: FIXTURE_STATE_KEYS });
  const edited = uncertifiedFixtures(read, unproven);
  if (edited.length > 0) {
    throw new Error(
      `the reset did not clear these fixtures; nothing certified: ${edited.map((photo) => `${photo.photo_id} (${photo.keys.join(", ")})`).join("; ")}`,
    );
  }
  console.log(
    `fixtures already in their certified state (the reset saw nothing to clear): ${unproven.join(", ")}; edits outside ${FIXTURE_STATE_KEYS.join(", ")} are not checked on them`,
  );
}

const runStem = path.join(
  path.dirname(catalogPath),
  "certification-runs",
  startedAt.toISOString().replaceAll(":", "-"),
);
const runFile = `${runStem}.json`;
const partialFile = `${runStem}.partial.json`;
const previewsDirectory = `${runStem}-previews`;
fs.mkdirSync(previewsDirectory, { recursive: true });

const readRaw = async (photoId) =>
  (
    await toolData("get_develop_settings", {
      photo_ids: [photoId],
      keys: ["MaskGroupBasedCorrections", "RetouchAreas", "RetouchInfo", "ProcessVersion"],
    })
  ).photos[0];
const evidence = [];
const flushedTrace = (photoId) =>
  pollCatalog(
    () => ({
      history: developHistory(catalogPath, photoId),
      last_export_timestamp: lastExportTimestamp(catalogPath, photoId),
    }),
    () => false,
  );

function savePreview(index, side, pixels) {
  const bytes = Buffer.from(pixels.jpeg, "base64");
  const file = `${String(index).padStart(2, "0")}-${side}.jpg`;
  fs.writeFileSync(path.join(previewsDirectory, file), bytes);
  return { file, sha256: createHash("sha256").update(bytes).digest("hex") };
}

const copies = [];
async function createCopy(master, role) {
  const copy = String(
    (await toolData("create_virtual_copies", { photo_ids: [master], copy_name: `LRAGENT certification ${role}` }))
      .copies[0].copy_photo_id,
  );
  copies.push(copy);
  return copy;
}

async function check({
  name,
  photoId,
  photoIds,
  setup,
  added,
  expectRefusal = false,
  prepare,
  call,
  render,
  expectsChange = true,
  unchangedEntry,
  keptEntry,
  nothingFoundAllowed,
  spot = false,
  preset,
}) {
  const entry = { name, photo_id: photoId, photo_ids: photoIds, added, expectRefusal, nothingFoundAllowed };
  try {
    if (setup) entry.photo_id = photoId = await setup();
    await clearMasks(
      toolData,
      (photoIds ?? [photoId]).filter((id) => copies.includes(id)),
    );
    const prepared = prepare ? await prepare() : undefined;
    if (unchangedEntry) entry.unchangedEntry = unchangedEntry(prepared);
    if (keptEntry) entry.keptEntry = keptEntry(prepared);
    if (prepared?.landed_ms !== undefined) entry.prepared_landed_ms = prepared.landed_ms;
    entry.before = await readRaw(photoId);
    if (spot) entry.catalog = { before: await flushedTrace(photoId) };
    const waited = Date.now();
    const shows = expectsChange ? (before, current) => renderPasses(render(before, current)) : () => true;
    const { answer, answered, pixels, rangeView } = await observeCall(session, photoId, call, {
      rangeLog:
        name === DEPTH_STEP || name === "luminance range"
          ? path.join(os.homedir(), "Documents", "LrClassicLogs", "LightroomAgent.log")
          : undefined,
      readOnAnswer: spot ? readRaw : undefined,
      measure: render ? { settleMs: RENDER_WAIT_CAP_MS, shows, ...SETTLED } : undefined,
    });
    if (rangeView) entry.rangeView = rangeView;
    if (spot) entry.answered = answered;
    if (render) {
      entry.render_wait_ms = Date.now() - waited;
      entry.detail_ratio = detailLevel(pixels.after) / detailLevel(pixels.before);
      if (expectsChange) Object.assign(entry, { landed_ms: pixels.landedMs, render_cap_ms: RENDER_WAIT_CAP_MS });
      entry.previews = {
        before: savePreview(evidence.length, "before", pixels.before),
        after: savePreview(evidence.length, "after", pixels.after),
        ...(prepared?.reference ? { reference: savePreview(evidence.length, "reference", prepared.reference) } : {}),
      };
      entry.rendered = render(pixels.before, pixels.after, prepared);
    }
    entry.answer = { isError: answer.isError, outcome: answer.outcome, text: answer.text, envelope: answer.envelope };
    entry.data = answer.data;
    entry.after = await readRaw(photoId);
    if (spot) entry.catalog.after = await flushedTrace(photoId);
    entry.admission = await toolData("get_mask_write_admission", { photo_ids: [photoId] });
  } catch (error) {
    entry.failure = `the step threw: ${error.message}`;
  }
  if (preset) finishPreset(entry, preset(), maskPresetName, PLUGIN_PRESETS_DIR, console.log);
  evidence.push(entry);
  fs.writeFileSync(partialFile, `${JSON.stringify(evidence)}\n`);
  logStep(evaluateStep(entry));
  return entry.data;
}

const tool = (name, args, options) => () => session.tool(name, args, options);

const regionsChange =
  (regions, changed, untouched, direction = 1, check = "region_moves") =>
  (before, after) => ({
    check,
    measured: { deltas: regionDeltas(before, after, regions), changed, untouched, direction },
  });

const radialGeometry = { center: { x: 0.5, y: 0.5 }, width: 0.4, height: 0.3, rotation: 30, feather: 0 };
const radial = await check({
  name: "radial create",
  photoId: ids.wide,
  added: 1,
  call: tool("create_gradient_mask", {
    photo_ids: [ids.wide],
    shape: "radial",
    ...radialGeometry,
    adjustments: { local_Exposure: 2 },
  }),
  render: (before, after) => ({
    check: "radial_iou",
    measured: {
      iou: intersectionOverUnion(
        before,
        after,
        ellipseInside({ ...radialGeometry, rotationDegrees: radialGeometry.rotation }),
      ),
    },
  }),
});
await check({
  name: "radial update",
  photoId: ids.wide,
  added: 0,
  call: tool("update_gradient_mask", { photo_ids: [ids.wide], tool_id: radial?.tool_id ?? "missing", rotation: -30 }),
});
const linear = await check({
  name: "linear create",
  photoId: ids.wide,
  added: 1,
  call: tool("create_gradient_mask", {
    photo_ids: [ids.wide],
    shape: "linear",
    start: { x: 0.2, y: 0.3 },
    end: { x: 0.6, y: 0.3 },
    adjustments: { local_Exposure: 1 },
  }),
  render: regionsChange(
    [
      { name: "full", x0: 0, y0: 0, x1: 0.15, y1: 1 },
      { name: "beyond", x0: 0.7, y0: 0, x1: 1, y1: 1 },
    ],
    "full",
    "beyond",
  ),
});
await check({
  name: "linear update",
  photoId: ids.wide,
  added: 0,
  call: tool("update_gradient_mask", {
    photo_ids: [ids.wide],
    tool_id: linear?.tool_id ?? "missing",
    end: { x: 0.7, y: 0.4 },
  }),
});
const LINEAR_HALVES = [
  { name: "full", x0: 0, y0: 0, x1: 0.15, y1: 1 },
  { name: "beyond", x0: 0.7, y0: 0, x1: 1, y1: 1 },
];
const inverted = await createCopy(ids.wide, "inverted copy");
let invertedSource = "missing";
await check({
  name: INVERTED_COPY_STEP,
  photoId: inverted,
  added: 1,
  prepare: async () => {
    invertedSource = String(
      (
        await toolData("create_gradient_mask", {
          photo_ids: [inverted],
          shape: "linear",
          start: { x: 0.2, y: 0.3 },
          end: { x: 0.6, y: 0.3 },
          adjustments: { local_Exposure: 1 },
        })
      ).mask_id,
    );
  },
  unchangedEntry: () => invertedSource,
  call: () => session.tool("invert_mask", { photo_ids: [inverted], mask_id: invertedSource, mode: "copy" }),
  render: regionsChange(LINEAR_HALVES, "beyond", "full"),
});
const invertedInPlace = await createCopy(ids.wide, "inverted in place");
const inPlaceMasks = { held: "missing", inverted: "missing" };
await check({
  name: INVERTED_IN_PLACE_STEP,
  photoId: invertedInPlace,
  added: 0,
  prepare: async () => {
    const held = await toolData("create_gradient_mask", {
      photo_ids: [invertedInPlace],
      shape: "radial",
      center: { x: 0.42, y: 0.5 },
      width: 0.08,
      height: 0.08,
      rotation: 0,
      feather: 0,
      adjustments: { local_Exposure: 0.5 },
    });
    const inverted = await toolData("create_gradient_mask", {
      photo_ids: [invertedInPlace],
      shape: "linear",
      start: { x: 0.2, y: 0.3 },
      end: { x: 0.6, y: 0.3 },
      adjustments: { local_Exposure: 1 },
    });
    inPlaceMasks.held = String(held.mask_id);
    inPlaceMasks.inverted = String(inverted.mask_id);
  },
  keptEntry: () => inPlaceMasks.inverted,
  unchangedEntry: () => inPlaceMasks.held,
  call: () =>
    session.tool("invert_mask", { photo_ids: [invertedInPlace], mask_id: inPlaceMasks.inverted, mode: "in_place" }),
  render: (before, after) => ({
    check: "regions_swap",
    measured: { deltas: regionDeltas(before, after, LINEAR_HALVES), brightened: "beyond", darkened: "full" },
  }),
});
const brush = await check({
  name: "brush create",
  photoId: ids.wide,
  added: 1,
  call: tool("create_brush_mask", {
    photo_ids: [ids.wide],
    strokes: [
      {
        points: [
          { x: 0.1, y: 0.85 },
          { x: 0.4, y: 0.85 },
        ],
        radius: 0.05,
      },
    ],
    adjustments: { local_Exposure: 0.7 },
  }),
  render: regionsChange(
    [
      { name: "stroke", x0: 0.15, y0: 0.82, x1: 0.35, y1: 0.88 },
      { name: "far", x0: 0.75, y0: 0.05, x1: 0.95, y1: 0.25 },
    ],
    "stroke",
    "far",
  ),
});
await check({
  name: "brush erase stroke",
  photoId: ids.wide,
  added: 0,
  call: tool("add_brush_strokes", {
    photo_ids: [ids.wide],
    tool_id: brush?.tool_id ?? "missing",
    strokes: [{ points: [{ x: 0.3, y: 0.85 }], radius: 0.04, erase: true }],
  }),
});
await check({
  name: "luminance range",
  photoId: ids.ramp,
  added: 1,
  call: tool("create_range_mask", {
    photo_ids: [ids.ramp],
    type: "luminance",
    luminance: { min: 0.6, max: 1 },
    adjustments: { local_Exposure: -1 },
  }),
  render: regionsChange(
    [
      { name: "bright", x0: 0.5, y0: 0.88, x1: 1, y1: 1 },
      { name: "dark", x0: 0, y0: 0, x1: 1, y1: 0.12 },
    ],
    "bright",
    "dark",
    -1,
  ),
});
await check({
  name: "colour range",
  photoId: ids.chart,
  added: 1,
  call: tool("create_range_mask", {
    photo_ids: [ids.chart],
    type: "color",
    color: { sample: { x: 0.048726, y: 0.060942, l: 0.570123, a: 0.961792, b: 0.817275 }, amount: 0.494949 },
    adjustments: { local_Exposure: -1 },
  }),
  render: regionsChange(
    [
      { name: "red", x0: 0.01, y0: 0.01, x1: 0.09, y1: 0.115 },
      { name: "grey", x0: 0.21, y0: 0.885, x1: 0.29, y1: 0.99 },
    ],
    "red",
    "grey",
    -1,
  ),
});
if (depthPhoto !== null) {
  let copy;
  await check({
    name: DEPTH_STEP,
    setup: async () => (copy = await createCopy(String(depthPhoto), DEPTH_STEP)),
    added: 1,
    call: () =>
      session.tool("create_range_mask", {
        photo_ids: [copy],
        type: "depth",
        depth: { min: 0, max: 0.3 },
        adjustments: { local_Exposure: -1 },
      }),
    render: regionsChange(
      [
        { name: "near", x0: 0.55, y0: 0.88, x1: 0.95, y1: 0.98 },
        { name: "far", x0: 0.2, y0: 0.06, x1: 0.8, y1: 0.22 },
      ],
      "near",
      "far",
      -1,
    ),
  });
}
await check({
  name: "copy settings with masks",
  photoId: ids.orient1,
  added: 3,
  call: tool("copy_develop_settings", { source_photo_id: ids.wide, photo_ids: [ids.orient1] }),
});

const skyKept = await createCopy(ids.arw14, "sky kept");
await check({
  name: "a computed Sky kept by a guarded write",
  photoId: skyKept,
  added: 1,
  prepare: async () => {
    await toolData("create_gradient_mask", {
      photo_ids: [skyKept],
      shape: "linear",
      start: { x: 0.5, y: 0.6 },
      end: { x: 0.5, y: 0.5 },
    });
    let sky;
    const darkens = (before, current) =>
      changedShare(before, current, () => true, { direction: "darker" }).changed >= THRESHOLDS.min_changed_share;
    const landing = await measureChange(
      session,
      skyKept,
      async () => {
        sky = await toolData(
          "create_mask",
          { photo_ids: [skyKept], type: "sky", adjustments: AI_AMOUNT },
          { timeoutMs: AI_TIMEOUT_MS },
        );
      },
      { settleMs: RENDER_WAIT_CAP_MS, shows: darkens, ...SETTLED },
    );
    return { ...sky, landed_ms: landing.landedMs, reference: landing.before };
  },
  unchangedEntry: (sky) => sky.mask_id,
  call: tool("create_gradient_mask", {
    photo_ids: [skyKept],
    shape: "linear",
    start: { x: 0.5, y: 0.9 },
    end: { x: 0.5, y: 0.7 },
  }),
  expectsChange: false,
  render: (before, after, sky) => ({
    check: "region_means_kept",
    measured: {
      ...regionMeanChanges(sky.reference, before, after),
      sampled_max_luminance_difference: sampledMaxLuminanceDifference(before, after),
    },
  }),
});
const landscape = await createCopy(ids.arw14, "landscape");
await check({
  name: "landscape",
  photoId: landscape,
  added: 2,
  call: tool(
    "create_mask",
    { photo_ids: [landscape], type: "landscape", categories: ["sky", "vegetation"] },
    { timeoutMs: AI_TIMEOUT_MS },
  ),
});
const noPerson = await createCopy(ids.arw12, "no person");
await check({
  name: "people refused with cleanup",
  photoId: noPerson,
  added: 0,
  expectRefusal: true,
  call: tool(
    "create_mask",
    { photo_ids: [noPerson], type: "people", parts: ["face_skin"] },
    { timeoutMs: AI_TIMEOUT_MS },
  ),
});
const batchJudged = await createCopy(ids.arw12, "sky batch");
const batchOther = await createCopy(ids.arw14, "sky batch");
const skyBatch = [batchJudged, batchOther];
await check({
  name: "sky batch",
  photoId: batchJudged,
  photoIds: skyBatch,
  added: 1,
  nothingFoundAllowed: [batchOther],
  call: tool(
    "create_mask_batch",
    { photo_ids: skyBatch, type: "sky", adjustments: AI_AMOUNT },
    { timeoutMs: AI_TIMEOUT_MS },
  ),
  render: (before, after) =>
    regionRender(REGION_RENDERS["sky batch"], regionDeltas(before, after, REGION_RENDERS["sky batch"].regions)),
});

let subject = null;
const subjectCopy = await createCopy(ids.people, "subject");
await check({
  name: "Subject created in the saved settings",
  photoId: subjectCopy,
  added: 1,
  call: tool(
    "create_mask",
    { photo_ids: [subjectCopy], type: "subject", adjustments: AI_AMOUNT },
    { timeoutMs: AI_TIMEOUT_MS },
  ),
  render: (before, after) => {
    subject = changedWhere(before, after, { direction: "darker" });
    return {
      check: "darkens",
      measured: { darkened: changedShare(before, after, () => true, { direction: "darker" }).changed },
    };
  },
});
const inSubject = (fx, fy) => subject(fx, fy);
const outsideSubject = (fx, fy) => !subject(fx, fy);

function darkensWithin(inside) {
  return (before, after) => {
    if (!subject) throw new Error("the Subject step left no subject region to compare with");
    const darkened = changedShare(before, after, inside, { direction: "darker" });
    const brightened = changedShare(before, after, () => true, { direction: "brighter" });
    return {
      check: "darkens_within",
      measured: { darkened: darkened.changed, share_in_region: darkened.inside, brightened: brightened.changed },
    };
  };
}

const TOP_STRIP = { shape: "linear", start: { x: 0.5, y: 0.02 }, end: { x: 0.5, y: 0.1 } };
const combineSteps = [
  { operation: "add", target: TOP_STRIP, darkens: (fx, fy) => fy < 0.1 || inSubject(fx, fy) },
  { operation: "subtract", target: WHOLE_FRAME, darkens: outsideSubject },
  { operation: "intersect", target: WHOLE_FRAME, darkens: inSubject },
];
for (const { operation, target, darkens } of combineSteps) {
  const combined = await createCopy(ids.people, `combine ${operation}`);
  await check({
    name: `a mask made and Subject combined into it (${operation}) in the saved settings`,
    photoId: combined,
    added: 1,
    call: async () => {
      const maskId = (
        await toolData("create_gradient_mask", { photo_ids: [combined], ...target, adjustments: AI_AMOUNT })
      ).mask_id;
      return session.tool(
        "combine_mask",
        { photo_ids: [combined], mask_id: String(maskId), operation, type: "subject" },
        { timeoutMs: AI_TIMEOUT_MS },
      );
    },
    render: darkensWithin(darkens),
  });
}
async function untilNamed(photoId) {
  const deadline = Date.now() + NAMED_WAIT_MS;
  while (Date.now() < deadline) {
    const entries = (await readRaw(photoId)).settings?.MaskGroupBasedCorrections ?? [];
    if (entries.every((entry) => entry.CorrectionID !== undefined && entry.CorrectionID !== null)) return;
    await new Promise((resolve) => setTimeout(resolve, NAMED_POLL_MS));
  }
}

let maskPreset = null;
const maskPresetName = `LRAGENT certification masks ${startedAt.getTime()}`;
const presetTarget = await createCopy(ids.people, "preset target");
await check({
  name: PRESET_STEP,
  photoId: presetTarget,
  added: 0,
  prepare: async () => {
    await toolData("create_gradient_mask", {
      photo_ids: [presetTarget],
      shape: "linear",
      start: { x: 0.5, y: 0.9 },
      end: { x: 0.5, y: 0.7 },
    });
    maskPreset = await toolData("create_develop_preset", {
      photo_ids: [subjectCopy],
      preset_name: maskPresetName,
      masks: true,
    });
  },
  call: async () => {
    const answer = await session.tool(
      "apply_develop_preset",
      { photo_ids: [presetTarget], preset_uuid: maskPreset.uuid, preset_scope: "plugin", replace_masks: true },
      { timeoutMs: AI_TIMEOUT_MS },
    );
    await untilNamed(presetTarget);
    return answer;
  },
  render: darkensWithin(inSubject),
  preset: () => maskPreset,
});
const background = await createCopy(ids.people, "background");
await check({
  name: "Background created in the saved settings",
  photoId: background,
  added: 1,
  call: tool(
    "create_mask",
    { photo_ids: [background], type: "background", adjustments: AI_AMOUNT },
    { timeoutMs: AI_TIMEOUT_MS },
  ),
  render: darkensWithin(outsideSubject),
});
const nothing = await createCopy(ids.flat, "nothing found");
await check({
  name: "nothing found refused with nothing left",
  photoId: nothing,
  added: 0,
  expectRefusal: true,
  call: tool("create_mask", { photo_ids: [nothing], type: "subject" }, { timeoutMs: AI_TIMEOUT_MS }),
});

const SPOT_CENTER = { x: 0.42, y: 0.76 };
const SPOT_SIZE = 0.08;
const circle = { position: SPOT_CENTER, size: SPOT_SIZE };
const insideSpot = ellipseInside({ center: SPOT_CENTER, width: SPOT_SIZE * 2.5, height: SPOT_SIZE * 3.75 });
for (const { name, spot } of [
  { name: "spot heal", spot: { type: "heal", ...circle, source: { x: 0.15, y: 0.15 } } },
  { name: "spot remove", spot: { type: "remove", ...circle } },
  {
    name: STROKE_STEP,
    spot: {
      type: "remove",
      stroke: {
        points: [
          { x: 0.36, y: 0.76 },
          { x: 0.42, y: 0.73 },
          { x: 0.48, y: 0.76 },
        ],
        size: 0.04,
      },
    },
  },
]) {
  let copy;
  await check({
    name,
    setup: async () => (copy = await createCopy(ids.arw14, name)),
    spot: true,
    call: () => session.tool("create_spot", { photo_ids: [copy], ...spot }, { timeoutMs: AI_TIMEOUT_MS }),
    render: (before, after) => {
      const changed = changedShare(before, after, insideSpot);
      return { check: "changes_within", measured: { changed: changed.changed, share_in_region: changed.inside } };
    },
  });
}

let ranges;
try {
  const localRangesMask = (
    await toolData("create_gradient_mask", {
      photo_ids: [ids.pano],
      shape: "linear",
      start: { x: 0.5, y: 0.9 },
      end: { x: 0.5, y: 0.7 },
    })
  ).mask_id;
  const raw = await toolData("describe_develop_keys", { photo_ids: [ids.arw12] });
  const jpeg = await toolData("describe_develop_keys", { photo_ids: [ids.pano], mask_id: localRangesMask });
  ranges = compareRanges(raw.keys, jpeg.keys, jpeg.local);
} catch (error) {
  ranges = { error: error.message, compared: [], stale_ranges: [], not_compared: [] };
  console.error(`ranges not compared: ${error.message}`);
}

const kitCommit = execFileSync("git", ["-C", REPO_ROOT, "rev-parse", "--short", "HEAD"], { encoding: "utf8" }).trim();
fs.writeFileSync(
  runFile,
  `${JSON.stringify(
    {
      status,
      started_at: startedAt.toISOString(),
      finished_at: new Date().toISOString(),
      kit_commit: kitCommit,
      thresholds: THRESHOLDS,
      steps: evidence,
      ranges,
    },
    null,
    2,
  )}\n`,
);
fs.rmSync(partialFile, { force: true });
await cleanupCopies(session, copies, evidence, readRaw, console.log);
try {
  await clearMasks(toolData, certified);
} catch (error) {
  console.error(`the masks this run made on the fixtures were not deleted: ${error.message}`);
}
await session.stop();

const { steps, notExercised } = judgeRun(evidence);
console.log(notExercised.length ? `not exercised: ${notExercised.join("; ")}` : "every step exercised");
process.exit(writeResult(status, steps, { notExercised, ranges, kitCommit, thresholds: THRESHOLDS, runFile }));
