import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import {
  buildCertificationRecord,
  certificationResult,
  cleanupCopies,
  clearMasks,
  entryChange,
  evaluateStep,
  INVERTED_IN_PLACE_STEP,
  observeCall,
  removeStepPreset,
  finishPreset,
  fixtureBaselineProblems,
  fixtureStateProblems,
  isRawFixture,
  fixturesNotProvenReset,
  uncertifiedFixtures,
  judgeRun,
  REGION_RENDERS,
  regionRender,
  maskCount,
  NOT_EXERCISED,
  renderPasses,
  THRESHOLDS,
  requireThrowaway,
  writeCertification,
} from "../lib/certification.mjs";
import { REPO_ROOT, THROWAWAY_MARKER_FILE } from "../lib/paths.mjs";
import { regionDeltas } from "../lib/preview.mjs";

const raw = (entries, processVersion = "15.4") => ({
  settings: {
    ProcessVersion: processVersion,
    ...(entries === undefined ? {} : { MaskGroupBasedCorrections: entries }),
  },
});
const admitted = (problems = []) => ({ photo: { schema_problems: problems } });
const answerOf = (envelope) => ({
  isError: envelope.outcome !== "done",
  text: JSON.stringify(envelope),
  envelope,
  outcome: envelope.outcome,
  data: envelope.data,
});
const ok = answerOf({ outcome: "done", data: { mask_id: "a" } });
const refused = answerOf({
  outcome: "failed",
  error: "Lightroom found no face_skin on any person in photo 2139; no mask was left on the photo",
});

test("cleanup removes only passed copies and logs each failed copy with its step and last read", async () => {
  const calls = [];
  const log = [];
  const session = {
    tool: async (...args) => {
      calls.push(args);
      return answerOf({ outcome: "done", data: { removed: 1 } });
    },
  };
  const passed = { name: "gradient", answer: ok, added: 1, before: raw([]), after: raw([{}]), admission: admitted() };
  const evidence = [
    { ...passed, photo_id: "1" },
    { ...passed, photo_id: "master" },
    { name: "preset with masks", photo_id: "2", before: raw([{ CorrectionID: "old" }]), failure: "busy" },
    { name: "sky batch", photo_id: "3", photo_ids: ["3", "4"], failure: "busy" },
  ];
  await cleanupCopies(
    session,
    ["1", "2", "3", "4"],
    evidence,
    async (id) => {
      if (id === "2") throw new Error("read failed");
      return raw([{ CorrectionID: "last-" + id }]);
    },
    (line) => log.push(line),
  );
  assert.deepEqual(calls, [["remove_photos_from_catalog", { photo_ids: ["1"], confirm: true }]]);
  assert.equal(log.length, 3);
  assert.match(log[0], /2.*preset with masks.*read failed.*old/);
  assert.match(log[1], /3.*sky batch.*last-3/);
  assert.match(log[2], /4.*sky batch.*last-4/);
});

for (const [name, answer] of [
  ["failed", refused],
  ["unknown", answerOf({ outcome: "unknown", error: "check selection" })],
  ["short", answerOf({ outcome: "done", data: { removed: 0 } })],
  ["lost", null],
])
  test("an unconfirmed removal stops cleanup and closes the session: " + name, async () => {
    const events = [];
    const session = {
      tool: async () => {
        events.push("remove");
        if (!answer) throw new Error("lost reply");
        return answer;
      },
      stop: async () => events.push("stop"),
    };
    const entry = {
      name: "gradient",
      photo_id: "1",
      answer: ok,
      added: 1,
      before: raw([]),
      after: raw([{}]),
      admission: admitted(),
    };
    await assert.rejects(cleanupCopies(session, ["1"], [entry], assert.fail, assert.fail), /removal.*1/);
    assert.deepEqual(events, ["remove", "stop"]);
  });

test("a photo without the mask setting counts as zero masks", () => {
  assert.equal(maskCount(raw(undefined)), 0);
  assert.equal(maskCount(raw([])), 0);
  assert.equal(maskCount(raw([{}, {}])), 2);
});

test("a write passes when it succeeds, adds the expected masks and leaves every mask in the pinned format", () => {
  const step = evaluateStep({
    name: "linear create",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  });

  assert.deepEqual(step, { name: "linear create", passed: true, rendered: false, process_version: "15.4" });
});

test("a write with a rendered check passes only when the rendered check passed", () => {
  const base = {
    name: "linear create",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };

  assert.equal(evaluateStep({ ...base, rendered: { check: "radial_iou", measured: { iou: 0.9 } } }).rendered, true);
  assert.match(
    evaluateStep({ ...base, rendered: { check: "radial_iou", measured: { iou: 0.5 } } }).problem,
    /rendered check radial_iou failed: \{"iou":0.5\}/,
  );
});

test("a rendered check is judged from its measured numbers against the thresholds it is given", () => {
  const measured = { darkened: 0.2, share_in_region: 0.65, brightened: 0 };
  const step = {
    name: "Background created",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    rendered: { check: "darkens_within", measured },
  };

  assert.match(evaluateStep(step).problem, /rendered check darkens_within failed/);
  assert.equal(evaluateStep(step, { ...THRESHOLDS, min_share_in_region: 0.6 }).passed, true);
  assert.match(
    evaluateStep({
      ...step,
      rendered: { check: "darkens_within", measured: { ...measured, share_in_region: 0.9, brightened: 0.01 } },
    }).problem,
    /darkens_within failed/,
  );
  assert.equal(
    evaluateStep({
      ...step,
      rendered: {
        check: "region_moves",
        measured: { deltas: { full: -0.06, beyond: 0.005 }, changed: "full", untouched: "beyond", direction: -1 },
      },
    }).passed,
    true,
  );
});

test("an AI mask's effect is kept when the mean change of its region and of the rest each stay within the limit, whatever the sampled maximum", () => {
  const step = {
    name: "a computed Sky kept by a guarded write",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };
  const kept = (region, rest) => ({
    ...step,
    rendered: {
      check: "region_means_kept",
      measured: {
        region_share: 0.25,
        region_mean_change: region,
        rest_mean_change: rest,
        sampled_max_luminance_difference: 0.0667,
      },
    },
  });

  assert.equal(evaluateStep(kept(-0.0003, -0.0028)).passed, true);
  assert.match(evaluateStep(kept(0.03, -0.0028)).problem, /region_means_kept failed/);
  assert.match(evaluateStep(kept(-0.0003, -0.012)).problem, /region_means_kept failed/);
  assert.equal(evaluateStep(kept(-0.0003, -0.012), { ...THRESHOLDS, max_region_mean_change: 0.02 }).passed, true);
});

test("a run file whose render check this kit no longer judges is a failed step that names the check", () => {
  const step = {
    name: "a computed Sky kept by a guarded write",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    rendered: { check: "unchanged", measured: { sampled_max_luminance_difference: 0.0667 } },
  };

  assert.equal(
    evaluateStep(step).problem,
    'rendered check unchanged is not one this kit judges: {"sampled_max_luminance_difference":0.0667}',
  );
});

test("a regions swap passes only when one region brightens and the other darkens by at least the minimum", () => {
  const swap = (brightened, darkened) =>
    renderPasses({
      check: "regions_swap",
      measured: { deltas: { full: darkened, beyond: brightened }, brightened: "beyond", darkened: "full" },
    });

  assert.equal(swap(0.2, -0.2), true);
  assert.equal(swap(0.2, 0), false);
  assert.equal(swap(0, -0.2), false);
  assert.equal(swap(0.04, -0.2), false);
});

test("a region contrast passes when the changed region moves at least the minimum and that many times the untouched one", () => {
  const step = { name: "sky batch", added: 1, answer: ok, before: raw([]), after: raw([{}]), admission: admitted() };
  const contrast = (sky, ground) => ({
    ...step,
    rendered: {
      check: "region_contrast",
      measured: { deltas: { sky, ground }, changed: "sky", untouched: "ground", direction: -1 },
    },
  });

  assert.equal(evaluateStep(contrast(-0.022, -0.0014)).passed, true);
  assert.equal(evaluateStep(contrast(-0.022, 0)).passed, true);
  assert.match(evaluateStep(contrast(-0.008, 0)).problem, /region_contrast failed/);
  assert.match(evaluateStep(contrast(-0.022, -0.005)).problem, /region_contrast failed/);
  assert.match(evaluateStep(contrast(0.022, 0)).problem, /region_contrast failed/);
  assert.equal(evaluateStep(contrast(-0.008, 0), { ...THRESHOLDS, min_contrast_change: 0.005 }).passed, true);
});

test("a render step whose expected change never landed within its cap is a miss that says so", () => {
  const step = {
    name: "Subject created",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    rendered: { check: "darkens", measured: { darkened: 0 } },
  };

  assert.match(
    evaluateStep({ ...step, landed_ms: null, render_cap_ms: 60000 }).problem,
    /the expected change never landed within 60 s; rendered check darkens failed/,
  );
  assert.match(
    evaluateStep({ ...step, landed_ms: 1200, render_cap_ms: 60000 }).problem,
    /^rendered check darkens failed/,
  );
  assert.equal(renderPasses({ check: "darkens", measured: { darkened: 0.2 } }), true);
  assert.equal(
    renderPasses({ check: "darkens", measured: { darkened: 0.2 } }, { ...THRESHOLDS, min_changed_share: 0.3 }),
    false,
  );
});

test("a step that could not run, or changed an entry it had to keep, is a failed step", () => {
  const kept = { CorrectionID: "sky", CorrectionAmount: 1 };
  const base = {
    name: "a computed Sky kept by a guarded write",
    added: 1,
    answer: ok,
    before: raw([kept]),
    admission: admitted(),
    unchangedEntry: "sky",
  };

  assert.equal(
    evaluateStep({ ...base, after: raw([kept, {}]), failure: "the step threw: busy" }).problem,
    "the step threw: busy",
  );
  assert.equal(
    evaluateStep({ ...base, after: raw([{ ...kept, CorrectionAmount: 0.5 }, {}]) }).problem,
    "entry sky changed at CorrectionAmount",
  );
  assert.equal(evaluateStep({ ...base, after: raw([kept, {}]) }).passed, true);
});

const unnormalised = {
  What: "Correction",
  CorrectionID: "src",
  CorrectionName: "Linear Gradient",
  CorrectionAmount: 1,
  LocalExposure2012: 0.25,
  CorrectionMasks: [{ What: "Mask/Gradient", MaskID: "t1", ZeroX: 0.6, MaskInverted: false }],
};
const filledIn = {
  ...unnormalised,
  CorrectionSyncID: "9A24AF1D44B64D6080D7573FDDFE8F71",
  CorrectionReferenceX: 0.4,
  CorrectionReferenceY: 0.3,
  LocalCurveRefineSaturation: 100,
  CorrectionMasks: [{ ...unnormalised.CorrectionMasks[0], MaskSyncID: "BBAB5E34DB9447548D65AABE98063567" }],
};
const keptStep = (after) =>
  evaluateStep({
    name: "inverted copy",
    added: 1,
    answer: ok,
    before: raw([unnormalised]),
    after: raw([after, {}]),
    admission: admitted(),
    unchangedEntry: "src",
  });

test("lightroom_filled_fields_keep_an_entry: an entry that gained only the fields Lightroom fills on a write is unchanged", () => {
  assert.equal(keptStep(filledIn).passed, true);
});

for (const [what, after, path] of [
  ["a changed entry field", { ...filledIn, LocalExposure2012: 0.5 }, "LocalExposure2012"],
  [
    "a changed component field",
    { ...filledIn, CorrectionMasks: [{ ...filledIn.CorrectionMasks[0], ZeroX: 0.5 }] },
    "CorrectionMasks[0].ZeroX",
  ],
  ["a removed field", (({ CorrectionName, ...rest }) => rest)(filledIn), "CorrectionName"],
  ["another added field", { ...filledIn, LocalClarity2012: 0.3 }, "LocalClarity2012"],
  [
    "another added component field",
    { ...filledIn, CorrectionMasks: [{ ...filledIn.CorrectionMasks[0], Feather: 50 }] },
    "CorrectionMasks[0].Feather",
  ],
  [
    "a Flipped on a linear gradient",
    { ...filledIn, CorrectionMasks: [{ ...filledIn.CorrectionMasks[0], Flipped: true }] },
    "CorrectionMasks[0].Flipped",
  ],
]) {
  test(`lightroom_filled_fields_keep_an_entry: ${what} fails, naming its path`, () => {
    assert.equal(keptStep(after).problem, `entry src changed at ${path}`);
  });
}

const recordedRadial = {
  CorrectionName: "Radial Gradient",
  What: "Correction",
  CorrectionID: "6A707B76-9E1F-4BF7-8225-67E7CB2C9078",
  LocalCurveRefineSaturation: 100,
  CorrectionMasks: [
    {
      MaskValue: 1,
      Right: 0.718205,
      Left: 0.281795,
      MaskInverted: false,
      MaskSyncID: "22B6B262A9D04A528964B08759EA086C",
      MaskBlendMode: 0,
      Roundness: 0,
      Angle: -30,
      Feather: 0,
      What: "Mask/CircularGradient",
      Midpoint: 50,
      Top: 0.536763,
      Version: 2,
      MaskID: "EC7D7875-6918-4C2E-8A72-94087E2F20A5",
      MaskName: "Radial Gradient",
      MaskActive: true,
      Bottom: 0.463237,
    },
  ],
  CorrectionAmount: 1,
  CorrectionActive: true,
  CorrectionSyncID: "F6CC2CE3A9D643BD91D8F49D0F500984",
  LocalExposure2012: 0.5,
};
const recordedRadialFilled = {
  ...recordedRadial,
  CorrectionReferenceX: 0.5,
  CorrectionReferenceY: 0.5,
  CorrectionMasks: [{ ...recordedRadial.CorrectionMasks[0], Flipped: true }],
};
const recordedColourRange = {
  What: "Correction",
  CorrectionID: "range",
  CorrectionMasks: [
    {
      CorrectionRangeMask: {
        ColorAmount: 0.5,
        PointModels: ["0.500000 0.550000 0.600000 0.500000 0.500000 0"],
        SampleType: 0,
        Type: 1,
        Version: 3,
      },
      MaskActive: true,
      MaskBlendMode: 0,
      MaskID: "9BF8B143-46CB-452D-AE5C-21018794C2BB",
      MaskInverted: false,
      MaskName: "Color Range",
      MaskValue: 1,
      What: "Mask/RangeMask",
    },
  ],
};
const withRange = (range, component = {}) => ({
  ...recordedColourRange,
  CorrectionMasks: [
    {
      ...recordedColourRange.CorrectionMasks[0],
      ...component,
      CorrectionRangeMask: { ...recordedColourRange.CorrectionMasks[0].CorrectionRangeMask, ...range },
    },
  ],
});

const recordedLuminanceRead = {
  CorrectionName: "Luminance Range",
  What: "Correction",
  CorrectionID: "4B8F1D28-024C-43FB-A691-5FC06783CAAB",
  CorrectionReferenceX: 0.576172,
  LocalCurveRefineSaturation: 100,
  CorrectionMasks: [
    {
      MaskValue: 1,
      What: "Mask/RangeMask",
      CorrectionRangeMask: {
        LumRange: "0.500000 0.600000 1.000000 1.000000",
        Type: 2,
        Version: 3,
        SampleType: 0,
        LuminanceDepthSampleInfo: "0 0.576172 0.779297",
        Invert: false,
      },
      MaskInverted: false,
      MaskSyncID: "29D719983A3040ABA9067C937616FD6C",
      MaskBlendMode: 0,
      MaskID: "33B452DC-8A2F-42FB-91B8-D7CB093FA6D4",
      MaskActive: true,
      MaskName: "Luminance Range",
    },
  ],
  CorrectionAmount: 1,
  CorrectionReferenceY: 0.779297,
  CorrectionActive: true,
  CorrectionSyncID: "471C7248BB77406DA8A905B459997647",
  LocalExposure2012: -0.25,
};
const recordedLuminanceWritten = {
  CorrectionName: "Luminance Range",
  What: "Correction",
  CorrectionID: "4B8F1D28-024C-43FB-A691-5FC06783CAAB",
  CorrectionMasks: [
    {
      MaskValue: 1,
      What: "Mask/RangeMask",
      CorrectionRangeMask: { LumRange: "0.500000 0.600000 1.000000 1.000000", Type: 2, Version: 3, SampleType: 0 },
      MaskInverted: false,
      MaskBlendMode: 0,
      MaskID: "33B452DC-8A2F-42FB-91B8-D7CB093FA6D4",
      MaskActive: true,
      MaskName: "Luminance Range",
    },
  ],
  CorrectionAmount: 1,
  CorrectionActive: true,
  LocalExposure2012: -0.25,
};
const recordedStroke = {
  Flow: 1,
  Radius: 0.05,
  MaskValue: 1,
  What: "Mask/Paint",
  MaskInverted: false,
  Dabs: ["d 0.100000 0.850000", "d 0.125000 0.850000"],
  MaskBlendMode: 0,
  MaskActive: true,
  CenterWeight: 0,
};
const recordedBrush = (stroke, component = {}) => ({
  CorrectionName: "Brush",
  What: "Correction",
  CorrectionID: "23779AC1-0374-4CAF-88B8-2B93B44253CF",
  CorrectionMasks: [
    {
      MaskValue: 1,
      What: "Mask/Aggregate",
      MaskInverted: false,
      MaskSyncID: "DFA4C419097045ECA60557329E01079D",
      MaskBlendMode: 0,
      MaskID: "11D5A98B-5DA5-4BC4-B35E-9C6AC08E15ED",
      MaskName: "Brush",
      MaskActive: true,
      Masks: [{ ...recordedStroke, ...stroke }],
      ...component,
    },
  ],
  CorrectionAmount: 1,
  CorrectionActive: true,
  LocalExposure2012: 0.175,
});
const withoutToolId = (entry) => {
  const { MaskID, ...component } = entry.CorrectionMasks[0];
  return { ...entry, CorrectionMasks: [component] };
};
const strokeIds = { MaskID: "D56926F4-250D-4059-AEAF-DC4136FB994F", MaskSyncID: "A85D1B43495D40208BD3057CC0A52DBA" };
const subjectHeld = {
  What: "Correction",
  CorrectionID: "subject",
  CorrectionMasks: [{ What: "Mask/Image", MaskID: "s1", MaskDigest: "210129518E156B287E7024183BED1BB9" }],
};

for (const [what, before, after, problem] of [
  [
    "the recorded radial that gained its implied Flipped (2026-12-08, step 2)",
    recordedRadial,
    recordedRadialFilled,
    null,
  ],
  [
    "the recorded luminance range read after its write, with its sample info (2026-12-08, luminance range)",
    recordedLuminanceWritten,
    recordedLuminanceRead,
    null,
  ],
  [
    "the recorded brush whose stroke gained its id and sync id (2026-12-08, brush create)",
    recordedBrush({}),
    recordedBrush(strokeIds),
    null,
  ],
  [
    "a sample info on a colour range",
    recordedColourRange,
    withRange({ LuminanceDepthSampleInfo: "0 0.576172 0.779297" }),
    "CorrectionMasks[0].CorrectionRangeMask.LuminanceDepthSampleInfo",
  ],
  [
    "a depth range that gained its sample info (2026-11-16, depth range)",
    {
      ...recordedColourRange,
      CorrectionMasks: [
        { ...recordedColourRange.CorrectionMasks[0], CorrectionRangeMask: { Type: -1, DepthRange: "0 0 0.3 0.3" } },
      ],
    },
    {
      ...recordedColourRange,
      CorrectionMasks: [
        {
          ...recordedColourRange.CorrectionMasks[0],
          CorrectionRangeMask: { Type: -1, DepthRange: "0 0 0.3 0.3", LuminanceDepthSampleInfo: "0 0.432292 0.839844" },
        },
      ],
    },
    null,
  ],
  [
    "a sample info outside the range table",
    recordedLuminanceWritten,
    {
      ...recordedLuminanceWritten,
      CorrectionMasks: [{ ...recordedLuminanceWritten.CorrectionMasks[0], LuminanceDepthSampleInfo: "0 0.5 0.7" }],
    },
    "CorrectionMasks[0].LuminanceDepthSampleInfo",
  ],
  [
    "a tool id appearing on a top-level component",
    withoutToolId(recordedBrush({})),
    recordedBrush({}),
    "CorrectionMasks[0].MaskID",
  ],
  [
    "a sync id appearing on an AI component",
    subjectHeld,
    { ...subjectHeld, CorrectionMasks: [{ ...subjectHeld.CorrectionMasks[0], MaskSyncID: "F027F2F5" }] },
    "CorrectionMasks[0].MaskSyncID",
  ],
  [
    "a changed digest on an AI component",
    subjectHeld,
    { ...subjectHeld, CorrectionMasks: [{ ...subjectHeld.CorrectionMasks[0], MaskDigest: "0" }] },
    "CorrectionMasks[0].MaskDigest",
  ],
  [
    "a radial whose added Flipped contradicts its inversion",
    recordedRadial,
    { ...recordedRadialFilled, CorrectionMasks: [{ ...recordedRadialFilled.CorrectionMasks[0], Flipped: false }] },
    "CorrectionMasks[0].Flipped",
  ],
  [
    "the recorded colour range that gained Invert false (live facts row 2, colour range)",
    recordedColourRange,
    withRange({ Invert: false }, { MaskSyncID: "B21B751B40924D3DB8C98889C449C61C" }),
    null,
  ],
  [
    "a colour range that gained Invert true",
    recordedColourRange,
    withRange({ Invert: true }),
    "CorrectionMasks[0].CorrectionRangeMask.Invert",
  ],
  [
    "an Invert false outside the range table",
    recordedColourRange,
    withRange({}, { Invert: false }),
    "CorrectionMasks[0].Invert",
  ],
]) {
  test(`lightroom_filled_fields_by_shape: ${what} ${problem === null ? "is unchanged" : "fails, naming its path"}`, () => {
    const id = before.CorrectionID;
    assert.equal(entryChange([before], [after], id), problem === null ? null : `entry ${id} changed at ${problem}`);
  });
}

test("lightroom_filled_fields_keep_an_entry: an entry gone after the call fails, naming the entry", () => {
  assert.equal(
    keptStep({ ...filledIn, CorrectionID: "other" }).problem,
    "entry src is not on the photo after the call",
  );
});

test("an in-place step passes only when the entry keeps its id and its tool ids", () => {
  const inverted = { ...filledIn, CorrectionMasks: [{ ...filledIn.CorrectionMasks[0], MaskInverted: true }] };
  const inPlace = (after) =>
    evaluateStep({
      name: "inverted in place",
      added: 0,
      answer: ok,
      before: raw([unnormalised]),
      after: raw([after]),
      admission: admitted(),
      keptEntry: "src",
    });

  assert.equal(inPlace(inverted).passed, true);
  assert.equal(
    inPlace({ ...inverted, CorrectionMasks: [{ ...inverted.CorrectionMasks[0], MaskID: "t9" }] }).problem,
    "entry src did not keep its tool ids: t1 before, t9 after",
  );
  assert.equal(inPlace({ ...inverted, CorrectionID: "new" }).problem, "entry src is not on the photo after the call");
});

test("a preset with masks passes only when the photo holds the preset's computed Subject in place of the masks it held", () => {
  const gradient = { CorrectionID: "G1", CorrectionMasks: [{ What: "Mask/Gradient", MaskID: "T1" }] };
  const subject = (component = {}) => ({
    CorrectionID: "S1",
    CorrectionMasks: [{ What: "Mask/Image", MaskID: "T2", MaskSubType: 1, MaskDigest: "D", ...component }],
  });
  const replaced = { replaced_masks: [{ photo_id: "9", masks: [{ mask_id: "G1", name: "Linear Gradient" }] }] };
  const base = {
    name: "preset with masks",
    added: 0,
    answer: answerOf({ outcome: "done", data: replaced }),
    data: replaced,
    before: raw([gradient]),
    after: raw([subject()]),
    admission: admitted(),
    rendered: { check: "darkens_within", measured: { darkened: 0.2, share_in_region: 0.9, brightened: 0 } },
    preset_removed: true,
  };

  assert.equal(evaluateStep(base).passed, true);
  const step = { ...base, preset_removed: undefined };
  assert.equal(evaluateStep(step).passed, true);
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "certify-preset-"));
  try {
    const name = "LRAGENT certification masks 1";
    const file = path.join(folder, name + ".lrtemplate");
    fs.writeFileSync(file, "s = {}");
    const preset = { file, uuid: "preset-1" };
    finishPreset(step, preset, name, folder, assert.fail);
    assert.equal(fs.existsSync(file), false);
    assert.equal(step.preset_removed, true);
    const messages = [];
    finishPreset(step, preset, name, folder, (message) => messages.push(message));
    assert.match(messages[0], /cleanup failed/);
    const { steps } = judgeRun([step]);
    assert.equal(steps[0].passed, true);
    assert.equal(steps[1].passed, false);
    assert.match(steps[1].name, /cleanup/);
  } finally {
    fs.rmSync(folder, { recursive: true, force: true });
  }
  assert.match(evaluateStep({ ...base, after: raw([gradient, subject()]), added: 1 }).problem, /still there/);
  assert.match(evaluateStep({ ...base, after: raw([subject({ MaskDigest: undefined })]) }).problem, /not computed/);
  assert.match(evaluateStep({ ...base, after: raw([subject({ ErrorReason: 1 })]) }).problem, /ErrorReason 1/);
  assert.match(evaluateStep({ ...base, after: raw([subject({ MaskSubType: 2 })]) }).problem, /no Subject/);
  assert.match(evaluateStep({ ...base, data: { replaced_masks: [] } }).problem, /replaced_masks/);
  assert.match(evaluateStep({ ...base, rendered: undefined }).problem, /no render check/);
});

test("the step's preset file is removed only when it is the named regular file in the plug-in presets folder", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-preset-removal-"));
  try {
    const folder = path.join(root, "io.github.fadeddexofan.lightroomagent");
    const elsewhere = path.join(root, "elsewhere");
    fs.mkdirSync(folder);
    fs.mkdirSync(elsewhere);
    const name = "LRAGENT certification masks 1";
    const own = path.join(folder, `${name}.lrtemplate`);
    const other = path.join(folder, "Someone's look.lrtemplate");
    const outside = path.join(elsewhere, `${name}.lrtemplate`);
    const link = path.join(folder, "link.lrtemplate");
    const directory = path.join(folder, "dir.lrtemplate");
    for (const file of [own, other, outside]) fs.writeFileSync(file, "s = {}");
    fs.symlinkSync(outside, link);
    fs.mkdirSync(directory);

    assert.match(removeStepPreset(outside, name, folder), /is not in/);
    assert.match(removeStepPreset(other, name, folder), /is not named/);
    assert.match(removeStepPreset(link, "link", folder), /is a link/);
    assert.match(removeStepPreset(directory, "dir", folder), /not a regular file/);
    assert.match(removeStepPreset(undefined, name, folder), /returned no preset file/);
    assert.deepEqual(
      [outside, other, link].map((file) => fs.existsSync(file)),
      [true, true, true],
    );
    assert.equal(fs.statSync(directory).isDirectory(), true);

    const log = [];
    const failed = { name: "preset with masks", photo_id: "2", failure: "apply failed" };
    const preset = { uuid: "preset-1", file: own, name };
    finishPreset(failed, preset, name, folder, (message) => log.push(message));
    assert.equal(fs.existsSync(own), true);
    assert.match(log.join(" "), /preset with masks.*preset-1/);
    assert.ok(log.join(" ").includes(own));
    assert.equal(removeStepPreset(own, name, folder), true);
    assert.equal(fs.existsSync(own), false);
  } finally {
    fs.rmSync(root, { recursive: true });
  }
});

test("a run without the preset with masks step records the preset route as not exercised, and a failed one still blocks", () => {
  const linear = {
    name: "linear create",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };
  const preset = {
    name: "preset with masks",
    added: 1,
    answer: answerOf({ outcome: "done", data: { replaced_masks: [] } }),
    data: { replaced_masks: [] },
    before: raw([]),
    after: raw([{ CorrectionID: "S1", CorrectionMasks: [{ What: "Mask/Image", MaskSubType: 1, MaskDigest: "D" }] }]),
    admission: admitted(),
    rendered: { check: "darkens_within", measured: { darkened: 0.2, share_in_region: 0.9, brightened: 0 } },
    preset_removed: true,
  };
  const status = { running: { version: "16.0.1", build: "202611171809" } };
  const recordOf = (evidence) => {
    const { steps, notExercised } = judgeRun(evidence);
    return buildCertificationRecord(status, steps, new Date(0), { notExercised });
  };
  const presetRoute = (record) => record.not_exercised.filter((entry) => /plug-in preset/.test(entry));

  assert.equal(presetRoute(recordOf([linear])).length, 1);
  assert.deepEqual(presetRoute(recordOf([linear, preset])), []);
  assert.throws(() => recordOf([linear, { ...preset, preset_removed: "not removed" }]), /preset with masks/);
});

test("a run without the inverted-copy step lists inverted copies as not exercised", () => {
  const step = (name) => ({ name, added: 1, answer: ok, before: raw([]), after: raw([{}]), admission: admitted() });
  const invertedCopies = (evidence) => judgeRun(evidence).notExercised.filter((entry) => /inverted cop/.test(entry));

  assert.equal(invertedCopies([step("linear create")]).length, 1);
  assert.deepEqual(invertedCopies([step("linear create"), step("inverted copy")]), []);
});

const RUN_2026_12_08_STEPS = [
  "radial create",
  "radial update",
  "linear create",
  "linear update",
  "inverted copy",
  "brush create",
  "brush erase stroke",
  "luminance range",
  "colour range",
  "depth range",
  "copy settings with masks",
  "a computed Sky kept by a guarded write",
  "landscape",
  "people refused with cleanup",
  "sky batch",
  "Subject created in the saved settings",
  "a mask made and Subject combined into it (add) in the saved settings",
  "a mask made and Subject combined into it (subtract) in the saved settings",
  "a mask made and Subject combined into it (intersect) in the saved settings",
  "preset with masks",
  "Background created in the saved settings",
  "nothing found refused with nothing left",
];

test("a run without the in-place inversion step, such as the 2026-12-08 run, lists it as not exercised", () => {
  const step = (name) => ({ name, added: 1, answer: ok, before: raw([]), after: raw([{}]), admission: admitted() });
  const inPlace = (evidence) => judgeRun(evidence).notExercised.filter((entry) => /in place/.test(entry));

  assert.equal(inPlace(RUN_2026_12_08_STEPS.map(step)).length, 1);
  assert.deepEqual(inPlace([...RUN_2026_12_08_STEPS, INVERTED_IN_PLACE_STEP].map(step)), []);
});

test("a run is judged again from its evidence alone, depth coverage included", () => {
  const darkening = {
    name: "Background created",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    rendered: { check: "darkens_within", measured: { darkened: 0.2, share_in_region: 0.65, brightened: 0 } },
  };
  const noDepth = answerOf({ outcome: "failed", error: "Lightroom found no depth map on this photo" });
  const depth = {
    name: "depth range",
    added: 1,
    answer: noDepth,
    before: raw([]),
    after: raw([]),
    admission: admitted(),
  };
  const evidence = JSON.parse(JSON.stringify([darkening, depth]));

  assert.deepEqual(
    judgeRun(evidence).steps.map((step) => [step.name, step.passed]),
    [["Background created", false]],
  );
  const relaxed = judgeRun(evidence, { ...THRESHOLDS, min_share_in_region: 0.6 });
  assert.deepEqual(
    relaxed.steps.map((step) => [step.name, step.passed]),
    [["Background created", true]],
  );
  assert.deepEqual(
    relaxed.notExercised.filter((entry) => entry.startsWith("depth range")),
    ["depth range (Lightroom found no depth map in the supplied depth photo)"],
  );
});

test("the command refuses a catalog without the kit marker", () => {
  assert.throws(() => requireThrowaway({ throwaway_catalog: false }), /not the live kit's throwaway catalog/);
  assert.throws(() => requireThrowaway(undefined), /not the live kit's throwaway catalog/);
  assert.doesNotThrow(() => requireThrowaway({ throwaway_catalog: true }));
});

test("a write fails when the tool errs, the mask count is off or Lightroom's entries leave the pinned format", () => {
  const base = { name: "radial create", added: 1, before: raw([]), after: raw([{}]), admission: admitted() };

  assert.match(
    evaluateStep({ ...base, answer: answerOf({ outcome: "failed", error: "boom" }) }).problem,
    /tool failed: boom/,
  );
  assert.match(evaluateStep({ ...base, answer: ok, after: raw([]) }).problem, /expected 1 mask\(s\) added, found 0/);
  assert.match(
    evaluateStep({
      ...base,
      answer: ok,
      admission: admitted(["existing mask 1 component 1: unexpected field Spacing"]),
    }).problem,
    /pinned format: existing mask 1 component 1: unexpected field Spacing/,
  );
});

test("a neighbour that gained only Lightroom's fills counts as not written, so its format is not judged", () => {
  assert.equal(
    evaluateStep({
      name: "linear create",
      added: 1,
      answer: ok,
      before: raw([recordedRadial]),
      after: raw([recordedRadialFilled, { CorrectionID: "c", CorrectionMasks: [{ What: "Mask/Gradient" }] }]),
      admission: admitted(["existing mask 1 component 1: unexpected field Spacing"]),
    }).passed,
    true,
  );
});

test("an expected refusal counts the masks back when they gained only Lightroom's fills, in their order", () => {
  const other = { CorrectionID: "o", CorrectionMasks: [] };
  const base = {
    name: "nothing found refused with nothing left",
    added: 0,
    expectRefusal: true,
    answer: refused,
    before: raw([recordedRadial, other]),
    admission: admitted(),
  };

  assert.equal(evaluateStep({ ...base, after: raw([recordedRadialFilled, other]) }).passed, true);
  assert.match(
    evaluateStep({ ...base, after: raw([other, recordedRadialFilled]) }).problem,
    /masks are not back exactly/,
  );
  assert.match(
    evaluateStep({ ...base, after: raw([recordedRadialFilled]) }).problem,
    /mask\(s\) added|not back exactly/,
  );
});

test("the pinned format is judged only on the masks the step added or changed", () => {
  const neighbour = { CorrectionID: "n", CorrectionMasks: [] };
  const created = { CorrectionID: "c", CorrectionMasks: [{ What: "Mask/Gradient" }] };
  const base = { name: "linear create", added: 1, answer: ok, before: raw([neighbour]) };

  assert.equal(
    evaluateStep({
      ...base,
      after: raw([neighbour, created]),
      admission: admitted(["existing mask 1: no mask components"]),
    }).passed,
    true,
  );
  assert.match(
    evaluateStep({
      ...base,
      after: raw([neighbour, created]),
      admission: admitted(["existing mask 2.CorrectionMasks[1]: unexpected field Spacing"]),
    }).problem,
    /pinned format: existing mask 2\.CorrectionMasks\[1\]: unexpected field Spacing/,
  );
  assert.match(
    evaluateStep({
      ...base,
      added: 0,
      after: raw([{ ...neighbour, CorrectionActive: false }]),
      admission: admitted(["existing mask 1: no mask components"]),
    }).problem,
    /pinned format: existing mask 1: no mask components/,
  );
});

test("a batch step accepts a nothing-found failure only for the photos it names", () => {
  const partial = (failed) => answerOf({ outcome: "partial", failed, data: { created: 1 } });
  const nothing = {
    photo_id: "14",
    reason: "Lightroom found nothing for Sky on photo 14 (ErrorReason 1); the new masks were removed",
  };
  const base = {
    name: "sky batch",
    added: 1,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    nothingFoundAllowed: ["14"],
  };

  assert.equal(evaluateStep({ ...base, answer: partial([nothing]) }).passed, true);
  assert.match(evaluateStep({ ...base, answer: partial([{ ...nothing, photo_id: "12" }]) }).problem, /tool failed/);
  assert.match(
    evaluateStep({ ...base, answer: partial([{ ...nothing, reason: "the catalog stayed busy" }]) }).problem,
    /tool failed/,
  );
  assert.match(
    evaluateStep({ ...base, nothingFoundAllowed: undefined, answer: partial([nothing]) }).problem,
    /tool failed/,
  );
});

test("an expected refusal passes only when the tool refused and left the photo's masks as they were", () => {
  const base = { name: "people refused with cleanup", added: 0, expectRefusal: true, admission: admitted() };

  assert.equal(evaluateStep({ ...base, answer: refused, before: raw(undefined), after: raw([]) }).passed, true);
  assert.match(evaluateStep({ ...base, answer: ok, before: raw([]), after: raw([]) }).problem, /expected a refusal/);
  assert.match(
    evaluateStep({ ...base, answer: refused, before: raw([]), after: raw([{}]) }).problem,
    /expected 0 mask\(s\) added, found 1/,
  );
});

test("only Lightroom finding nothing counts as the expected refusal, never a refusal before the call reached it", () => {
  const base = { name: "people refused with cleanup", added: 0, expectRefusal: true, admission: admitted() };
  for (const error of [
    'Invalid arguments for create_mask: unknown property "photo_id": use photo_ids',
    'Unknown tool "create_maks". Only listed tools can be called.',
    'Tool "create_mask" is disabled. Enable "masks" in LIGHTROOM_AGENT_TOOLSETS and restart the server.',
    "Lightroom Classic plugin is not connected.",
    "The server refused the call: create_mask is unavailable in read-only mode",
  ]) {
    const step = evaluateStep({
      ...base,
      answer: answerOf({ outcome: "failed", error }),
      before: raw([]),
      after: raw([]),
    });
    assert.equal(step.passed, false);
    assert.match(step.problem, /refused for another reason/);
  }
});

test("masks read back with their keys in another order count as the same masks", () => {
  const before = [{ CorrectionID: "a", CorrectionAmount: 1, CorrectionMasks: [{ What: "Mask/Image", MaskValue: 1 }] }];
  const after = [{ CorrectionMasks: [{ MaskValue: 1, What: "Mask/Image" }], CorrectionAmount: 1, CorrectionID: "a" }];

  assert.equal(
    evaluateStep({
      name: "people refused with cleanup",
      added: 0,
      expectRefusal: true,
      admission: admitted(),
      answer: refused,
      before: raw(before),
      after: raw(after),
    }).passed,
    true,
  );
});

test("a nothing-found refusal passes as failed or as unknown naming Update AI Settings, only with the masks back exactly, and says which", () => {
  const kept = [{ CorrectionID: "a", CorrectionAmount: 1 }];
  const base = {
    name: "nothing found refused with nothing left",
    added: 0,
    expectRefusal: true,
    admission: admitted(),
    before: raw(kept),
    after: raw(kept),
  };
  const voided = answerOf({
    outcome: "unknown",
    error:
      "Lightroom found nothing for Subject on photo 9; the new masks were removed; Update AI Settings changed FilterList",
  });

  assert.deepEqual(
    [evaluateStep({ ...base, answer: refused }).passed, evaluateStep({ ...base, answer: refused }).refusal],
    [true, "failed"],
  );
  assert.deepEqual(
    [evaluateStep({ ...base, answer: voided }).passed, evaluateStep({ ...base, answer: voided }).refusal],
    [true, "unknown"],
  );
  assert.match(
    evaluateStep({ ...base, answer: voided, after: raw([{ CorrectionID: "a", CorrectionAmount: 0.5 }]) }).problem,
    /masks are not back exactly/,
  );
  const record = buildCertificationRecord(status, [evaluateStep({ ...base, answer: voided })], new Date());
  assert.deepEqual(record.refusals, { "nothing found refused with nothing left": "unknown" });
});

test("a batch accepts a named photo's nothing-found answer in unknown when it names Update AI Settings", () => {
  const partial = answerOf({
    outcome: "partial",
    failed: [],
    unknown: [
      {
        photo_id: "14",
        reason:
          "Lightroom found nothing for Sky on photo 14; the new masks were removed; Update AI Settings changed Look",
      },
    ],
  });
  const base = {
    name: "sky batch",
    added: 1,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    nothingFoundAllowed: ["14"],
  };

  assert.equal(evaluateStep({ ...base, answer: partial }).passed, true);
  assert.match(evaluateStep({ ...base, nothingFoundAllowed: [], answer: partial }).problem, /tool failed/);
});

test("an expected refusal fails when the tool answered unknown without naming Update AI Settings", () => {
  const unknown = answerOf({ outcome: "unknown", error: "Lightroom may have changed the photo" });
  const step = evaluateStep({
    name: "people refused with cleanup",
    added: 0,
    expectRefusal: true,
    admission: admitted(),
    answer: unknown,
    before: raw([]),
    after: raw([]),
  });

  assert.equal(
    step.problem,
    "expected a refusal with nothing changed (outcome failed, or unknown naming Update AI Settings), got unknown: Lightroom may have changed the photo",
  );
});

const versionTable = { major: 16, minor: 0, revision: 0, build: 1234567 };
const status = { running: { version: "16.0", build: "16.0.0 build 1234567", version_table: versionTable } };

for (const [name, phases, problem] of [
  ["depth range", ["photo_open", "view_restore"], null],
  ["luminance range", [], null],
  ["depth range", [], /photo_open/],
  ["luminance range", ["photo_open", "view_restore"], /photo_open/],
  ["depth range", ["photo_open"], /view_restore/],
  ["luminance range", null, /handler/],
]) {
  test(`${name} checks the current call's Develop phases: ${JSON.stringify(phases)}`, async (t) => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "range-log-"));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    const rangeLog = path.join(dir, "LightroomAgent.log");
    const line = (phase) => `[info] Phase id=1 action=create_range_mask phase=${phase} ms=5\n`;
    fs.writeFileSync(rangeLog, line("photo_open") + line("handler"));
    const calls = [];
    const session = {
      toolOrThrow: async (tool, args) => {
        calls.push(tool);
        assert.deepEqual(args, { offset: 0 });
        return { data: { photos: [{ photo_id: "8" }] } };
      },
    };
    const observed = await observeCall(
      session,
      "7",
      async () => {
        calls.push("write");
        if (phases) {
          fs.appendFileSync(rangeLog, line("task_wait") + phases.map(line).join(""));
          if (phases.length) fs.renameSync(rangeLog, rangeLog + ".1");
          fs.appendFileSync(rangeLog, line("handler"));
        }
        return ok;
      },
      {
        rangeLog,
        showModule: async (module) => {
          calls.push(`show ${module}`);
          return { switched: false };
        },
      },
    );
    const step = { name, ...observed, added: 1, before: raw([]), after: raw([{}]), admission: admitted() };
    const result = evaluateStep(step);
    if (problem) assert.match(result.problem ?? "", problem);
    else assert.equal(result.passed, true);
    assert.deepEqual(calls, ["show Library", "get_selected_photos", "write", "show Library", "get_selected_photos"]);
    assert.deepEqual(observed.rangeView.before, ["8"]);
    assert.deepEqual(observed.rangeView.after, ["8"]);
  });
}

test("a range write that leaves Lightroom outside Library fails its step", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "range-log-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const rangeLog = path.join(dir, "LightroomAgent.log");
  fs.writeFileSync(rangeLog, "");
  const shown = [false, true];
  const observed = await observeCall(
    { toolOrThrow: async () => ({ data: { photos: [{ photo_id: "8" }] } }) },
    "7",
    async () => {
      fs.appendFileSync(rangeLog, "[info] Phase id=1 action=create_range_mask phase=handler ms=5\n");
      return ok;
    },
    { rangeLog, showModule: async () => ({ switched: shown.shift() }) },
  );
  const step = {
    name: "luminance range",
    ...observed,
    added: 1,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };
  assert.equal(evaluateStep(step).problem, "the range write did not return to Library");
});

for (const [damage, problem] of [
  [{ switched: true }, /Library/],
  [{ after: ["9"] }, /selection/],
  [{ warning: "create_range_mask could not restore the view: the previous source was not reopened" }, /source/],
]) {
  test(`a depth refusal cannot hide a view restoration failure: ${JSON.stringify(damage)}`, () => {
    const answer = answerOf({ outcome: "failed", error: "no depth map " + (damage.warning ?? "") });
    const rangeView = {
      before: ["8"],
      after: damage.after ?? ["8"],
      switched: damage.switched ?? false,
      phases: ["photo_open", "view_restore", "handler"],
    };
    const step = evaluateStep({ name: "depth range", answer, rangeView });
    assert.match(step.problem ?? "", problem);
  });
}

test("depth range counts as exercised only when a depth photo was supplied and Lightroom read its depth map", () => {
  const depthStep = (answer, after = raw([{}])) => ({
    name: "depth range",
    added: 1,
    answer,
    before: raw([]),
    after,
    admission: admitted(),
  });
  const judged = (evidence) => {
    const { steps, notExercised } = judgeRun(evidence);
    return {
      steps: steps.map((step) => [step.name, step.passed]),
      notExercised: notExercised.filter((entry) => entry.startsWith("depth range")),
    };
  };

  assert.deepEqual(judged([]), { steps: [], notExercised: NOT_EXERCISED });
  assert.deepEqual(judged([depthStep(ok)]), { steps: [["depth range", true]], notExercised: [] });
  assert.deepEqual(judged([depthStep(ok, raw([]))]), { steps: [["depth range", false]], notExercised: [] });
  for (const error of [
    "Lightroom read no depth map for this photo, so a depth range would select nothing; it reads one only from a depth photo such as an iPhone Portrait HEIC",
    "Lightroom found no depth map on this photo, so a depth range would select nothing; depth range needs device depth such as an iPhone Portrait HEIC",
    "Lightroom did not keep the mask data that was written, so the photo's previous masks were restored: Lightroom read no depth map for this photo, so a depth range would select nothing; it reads one only from a depth photo such as an iPhone Portrait HEIC, and only once the photo has been open in Develop: open it there as the active photo and retry",
  ]) {
    const missing = depthStep(answerOf({ outcome: "failed", error }), raw([]));
    assert.deepEqual(judged([missing]), {
      steps: [],
      notExercised: ["depth range (Lightroom found no depth map in the supplied depth photo)"],
    });
    assert.deepEqual(judged([{ ...missing, failure: "the step threw: busy" }]), {
      steps: [["depth range", false]],
      notExercised: [],
    });
    assert.equal(
      evaluateStep(missing).notExercised,
      "depth range (Lightroom found no depth map in the supplied depth photo)",
    );
    assert.deepEqual(judged([depthStep(answerOf({ outcome: "unknown", error }), raw([]))]), {
      steps: [["depth range", false]],
      notExercised: [],
    });
  }
  assert.deepEqual(judged([depthStep(refused, raw([]))]), { steps: [["depth range", false]], notExercised: [] });
});

test("the record names the running build, the exercised process versions, the time, the checks and what it does not exercise", () => {
  const steps = [
    { name: "linear create", passed: true, rendered: true, process_version: "15.4" },
    { name: "sky batch", passed: true, rendered: false, process_version: "15.4" },
  ];

  assert.deepEqual(
    buildCertificationRecord(status, steps, new Date("2026-11-12T10:00:00Z"), { kitCommit: "abc1234" }),
    {
      lightroom: { version: "16.0", build: "16.0.0 build 1234567", version_table: versionTable },
      process_versions: ["15.4"],
      certified_at: "2026-11-12T10:00:00.000Z",
      checks: ["linear create", "sky batch"],
      rendered_checks: ["linear create"],
      not_exercised: [
        "local slider stored scales (written and checked through the plug-in's own LOCAL_KEYS formula, so not observed independently)",
        ...NOT_EXERCISED,
      ],
      kit_commit: "abc1234",
      thresholds: THRESHOLDS,
    },
  );
  assert.equal(
    buildCertificationRecord(status, steps, new Date(), { judgedFrom: "/runs/a.json" }).judged_from,
    "/runs/a.json",
  );
});

const derivedOf = (spot) => ({
  spotType: spot.SpotType,
  centerX: spot.Masks[0].X,
  centerY: spot.Masks[0].Y,
  radius: spot.Masks[0].SizeX,
});
const spotsRead = (spots, processVersion = "15.4", derived = spots?.map(derivedOf)) => ({
  settings: { ProcessVersion: processVersion, ...(spots ? { RetouchAreas: spots, RetouchInfo: derived } : {}) },
});
const spotRendered = (changed = 0.02, share = 0.9) => ({
  check: "changes_within",
  measured: { changed, share_in_region: share },
});
const ellipse = (MaskID, X) => [{ MaskID, X, Y: 0.76, SizeX: 0.054 }];
const clicked = { SpotType: "heal", Seed: 2, Masks: ellipse("A", 0.2) };
const healed = { SpotType: "heal", Seed: 0, Masks: ellipse("B", 0.42) };
const removed = { SpotType: "heal_patchmatch", pm_patch: "P", Masks: ellipse("C", 0.42) };
const historyOf = (names, exported = 0) => ({
  history: names.map((name, index) => ({ id: index + 1, name })),
  last_export_timestamp: exported,
});
const PATH_STEPS = {
  "spot heal": ["Create Heal Spot"],
  "spot remove": ["Create Remove Spot", "Update AI Settings"],
  "spot stroke": ["Create Remove Spot"],
};
const catalogAfter = (steps, exported = 0) => ({
  before: historyOf(["Import"]),
  after: historyOf(["Import", ...steps], exported),
});
const unprocessedHeal = { ...healed, Masks: [{ ...healed.Masks[0], MaskID: undefined }] };
const spotStep = (name, after, overrides = {}) => ({
  name,
  answer: ok,
  before: spotsRead([clicked]),
  answered: spotsRead([clicked, after]),
  after: spotsRead([clicked, after]),
  catalog: catalogAfter(PATH_STEPS[name]),
  rendered: spotRendered(),
  ...overrides,
});

test("a stroke needs one native history step, the same processed paint on both reads and no derived row", () => {
  const paint = {
    What: "Mask/Paint",
    MaskID: "S",
    Radius: 0.04,
    Dabs: ["d 0.360000 0.760000", "d 0.380000 0.760000"],
  };
  const entry = { ...removed, Masks: [paint] };
  const read = (mask, rows = [derivedOf(clicked)]) => spotsRead([clicked, { ...entry, Masks: [mask] }], "15.4", rows);
  const step = spotStep("spot stroke", entry, {
    data: { spot_id: "S", params: entry },
    answered: read(paint),
    after: read(paint),
  });
  const judged = evaluateStep(step);
  assert.equal(judged.passed, true, judged.problem);
  assert.equal(judged.spot, true);
  for (const [override, problem] of [
    [{ answered: read({ ...paint, MaskID: "other" }) }, /MaskID/],
    [{ after: read({ ...paint, Dabs: ["d 0.1 0.2", "d 0.3 0.4"] }) }, /Dabs/],
    [{ after: read({ ...paint, Radius: 0.08 }) }, /Radius/],
    [{ answered: read({ ...paint, What: "Mask/Ellipse" }) }, /Mask\/Paint/],
    [{ after: read(paint, [derivedOf(clicked), derivedOf(removed)]) }, /RetouchInfo/],
    [{ after: spotsRead([clicked, { ...entry, pm_patch: "" }]) }, /patch/],
    [{ rendered: spotRendered(0) }, /changes_within/],
    [{ catalog: catalogAfter([]) }, /history/],
    [{ catalog: catalogAfter(["Create Heal Spot"]) }, /history/],
    [{ catalog: catalogAfter(["Create Remove Spot", "Update AI Settings"]) }, /history/],
  ]) {
    assert.match(evaluateStep({ ...step, ...override }).problem, problem);
  }
});

test("spot_steps_use_the_new_paths: a Heal is one native history step, a circular Remove its write and one Update AI Settings, nothing exported and the spot processed, and only then does the record admit circles", () => {
  assert.equal(evaluateStep(spotStep("spot heal", healed)).passed, true);
  assert.equal(evaluateStep(spotStep("spot remove", removed)).passed, true);
  const exportedHeal = { catalog: catalogAfter(["Create Heal Spot", "Export"], 1796558702) };
  for (const [step, problem] of [
    [spotStep("spot heal", healed, exportedHeal), /Export/],
    [spotStep("spot heal", healed, { catalog: catalogAfter(["Create Heal Spot"], 1796558702) }), /exported/],
    [spotStep("spot heal", healed, { catalog: catalogAfter(PATH_STEPS["spot remove"]) }), /history/],
    [spotStep("spot remove", removed, { catalog: catalogAfter(["Create Remove Spot"]) }), /Update AI Settings/],
    [
      spotStep("spot remove", removed, {
        catalog: catalogAfter(["Create Remove Spot", "Export", "Update AI Settings"]),
      }),
      /Export/,
    ],
    [
      spotStep("spot remove", removed, { catalog: catalogAfter(["Create Remove Spot", "Export"], 1796558702) }),
      /Export/,
    ],
    [spotStep("spot heal", healed, { catalog: catalogAfter([]) }), /history/],
    [spotStep("spot heal", healed, { catalog: catalogAfter(["Create Remove Spot"]) }), /history/],
    [
      spotStep("spot remove", removed, { catalog: catalogAfter(["Create Heal Spot", "Update AI Settings"]) }),
      /history/,
    ],
    [spotStep("spot heal", healed, { catalog: catalogAfter(["Export"]) }), /Export/],
    [spotStep("spot remove", removed, { catalog: catalogAfter(["Export", "Update AI Settings"]) }), /Export/],
    [spotStep("spot heal", healed, { catalog: undefined }), /history/],
    [spotStep("spot heal", unprocessedHeal), /MaskID/],
    [
      spotStep("spot heal", healed, { answered: spotsRead([clicked, healed], "15.4", [derivedOf(clicked)]) }),
      /RetouchInfo/,
    ],
    [
      spotStep("spot heal", healed, {
        answered: spotsRead([clicked, healed], "15.4", [derivedOf(clicked), derivedOf(healed), derivedOf(healed)]),
      }),
      /RetouchInfo/,
    ],
    [
      spotStep("spot heal", healed, {
        answered: spotsRead([clicked, healed], "15.4", [derivedOf(clicked), { ...derivedOf(healed), radius: 0.06 }]),
      }),
      /RetouchInfo/,
    ],
    [
      spotStep("spot heal", healed, {
        answered: spotsRead([clicked, healed], "15.4", [{ ...derivedOf(clicked), centerX: 0.3 }, derivedOf(healed)]),
      }),
      /RetouchInfo/,
    ],
  ]) {
    const judged = evaluateStep(step);
    assert.equal(judged.passed, false);
    assert.match(judged.problem, problem);
  }

  const withoutMark = (trace) => ({ history: trace.history });
  const catalog = catalogAfter(PATH_STEPS["spot heal"]);
  for (const traces of [
    { before: withoutMark(catalog.before), after: catalog.after },
    { before: catalog.before, after: withoutMark(catalog.after) },
    { before: withoutMark(catalog.before), after: withoutMark(catalog.after) },
    {
      before: { ...catalog.before, last_export_timestamp: "1796558702" },
      after: { ...catalog.after, last_export_timestamp: "1796558702" },
    },
  ]) {
    const judged = evaluateStep(spotStep("spot heal", healed, { catalog: traces }));
    assert.equal(judged.passed, false);
    assert.match(judged.problem, /exported mark/);
  }
  const neverExported = {
    before: { ...catalog.before, last_export_timestamp: null },
    after: { ...catalog.after, last_export_timestamp: null },
  };
  assert.equal(evaluateStep(spotStep("spot heal", healed, { catalog: neverExported })).passed, true);

  const mask = {
    name: "linear create",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };
  const recordOf = (heal) =>
    certificationResult(status, judgeRun([mask, heal, spotStep("spot remove", removed)]).steps, new Date()).record;
  assert.deepEqual(recordOf(spotStep("spot heal", healed)).spots, {
    process_versions: ["15.4"],
    checks: ["spot heal", "spot remove"],
  });
  const onTheRenderPath = recordOf(
    spotStep("spot heal", unprocessedHeal, {
      answered: spotsRead([clicked, unprocessedHeal], "15.4", [derivedOf(clicked)]),
      ...exportedHeal,
    }),
  );
  assert.equal(onTheRenderPath.spots, undefined);
  assert.match(onTheRenderPath.spot_failures.join("; "), /spot heal: /);
});

test("spot_steps_use_the_new_paths: a spot is judged on the read taken when create_spot answered, before any preview, so one that lands during the render wait fails", async () => {
  const flat = (level) => ({ w: 4, h: 4, L: new Float32Array(16).fill(level) });
  const observe = async (landsOnAnswer) => {
    let answered = false;
    let fetchedAfterAnswer = false;
    const processed = () => landsOnAnswer || fetchedAfterAnswer;
    const read = async () =>
      spotsRead(
        [clicked, processed() ? healed : unprocessedHeal],
        "15.4",
        processed() ? undefined : [derivedOf(clicked)],
      );
    const fetch = async () => {
      if (answered) fetchedAfterAnswer = true;
      return flat(answered ? 0.8 : 0.2);
    };
    const observed = await observeCall(
      {},
      "7",
      async () => {
        answered = true;
        return ok;
      },
      { readOnAnswer: read, measure: { settleMs: 200, pauseMs: 5, fetch } },
    );
    return evaluateStep(
      spotStep("spot heal", healed, { answer: observed.answer, answered: observed.answered, after: await read() }),
    );
  };

  assert.equal((await observe(true)).passed, true);
  const late = await observe(false);
  assert.equal(late.passed, false);
  assert.match(late.problem, /MaskID/);
});

test("spot_steps_use_the_new_paths: a spot processed when create_spot answered must still read so after the previews settled, or the record admits no spots", () => {
  const lost = [
    spotsRead([clicked], "15.4", [derivedOf(clicked)]),
    spotsRead([clicked, unprocessedHeal], "15.4", [derivedOf(clicked), derivedOf(healed)]),
    spotsRead([{ ...clicked, Seed: 0 }, healed]),
    spotsRead([clicked, healed], "15.4", [derivedOf(clicked)]),
  ];
  const remove = spotStep("spot remove", removed);
  const mask = {
    name: "linear create",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };
  assert.notEqual(
    certificationResult(status, judgeRun([mask, spotStep("spot heal", healed), remove]).steps, new Date()).record.spots,
    undefined,
  );
  for (const after of lost) {
    const heal = spotStep("spot heal", healed, { after });
    assert.equal(evaluateStep(heal).passed, false);
    const { record } = certificationResult(status, judgeRun([mask, heal, remove]).steps, new Date());
    assert.equal(record.spots, undefined);
  }
});

test("a spot step passes only with one new spot of its kind, a Remove's patch, the old spots kept and its render", () => {
  assert.equal(evaluateStep(spotStep("spot heal", healed)).passed, true);
  assert.equal(evaluateStep(spotStep("spot remove", removed)).passed, true);
  for (const [step, problem] of [
    [spotStep("spot heal", healed, { answered: spotsRead([clicked]) }), /expected 1 spot added, found 0/],
    [spotStep("spot remove", { ...removed, pm_patch: undefined }), /holds no computed patch/],
    [spotStep("spot remove", { ...removed, pm_patch: "" }), /holds no computed patch/],
    [spotStep("spot heal", removed), /expected a heal spot/],
    [
      spotStep("spot heal", healed, { answered: spotsRead([{ ...clicked, Seed: 0 }, healed]) }),
      /already there changed/,
    ],
    [spotStep("spot heal", healed, { rendered: spotRendered(0.001) }), /changes_within failed/],
    [spotStep("spot heal", healed, { rendered: undefined }), /no changes_within render check/],
  ]) {
    const judged = evaluateStep(step);
    assert.equal(judged.passed, false);
    assert.match(judged.problem, problem);
  }
});

test("a spot step with incomplete evidence is a failed step that says what is missing", () => {
  const read = (overrides) => evaluateStep(spotStep("spot heal", healed, overrides));
  for (const [overrides, problem] of [
    [{ before: undefined }, /recorded no read before the call/],
    [{ after: undefined }, /recorded no read after the call/],
    [{ answered: undefined }, /recorded no read when the call answered/],
    [{ answer: undefined }, /recorded no answer/],
    [
      { after: { settings: { ...spotsRead([clicked, healed]).settings, ProcessVersion: undefined } } },
      /holds no ProcessVersion/,
    ],
    [
      { rendered: { check: "region_means_kept", measured: { region_mean_change: 0, rest_mean_change: 0 } } },
      /recorded no changes_within render check \(it recorded region_means_kept\)/,
    ],
  ]) {
    const judged = read(overrides);
    assert.equal(judged.passed, false);
    assert.match(judged.problem, problem);
  }
});

test("a spot step whose evidence cannot be judged is a failed step with a reason, never a pass or a throw", () => {
  const read = (overrides, after = healed) => evaluateStep(spotStep("spot heal", after, overrides));
  for (const [judged, problem] of [
    [read({ rendered: { check: "changes_within" } }), /changes_within render check holds no numeric measurements/],
    [
      read({ answered: { settings: { ProcessVersion: "15.4", RetouchAreas: [clicked, null] } } }),
      /the read when the call answered holds a spot that is not an entry/,
    ],
    [read({ answer: {} }), /recorded no successful answer/],
    [
      read({ before: { settings: { ProcessVersion: "15.4", RetouchAreas: { a: 1 } } } }),
      /RetouchAreas before the call is not a list/,
    ],
  ]) {
    assert.equal(judged.passed, false);
    assert.match(judged.problem, problem);
  }
});

test("a spot step passes only on a done answer and readable settings rows", () => {
  const read = (overrides, after = healed) => evaluateStep(spotStep("spot heal", after, overrides));
  for (const [judged, problem] of [
    [
      read({
        answer: { isError: false, outcome: "failed", envelope: { outcome: "failed", error: "reply unavailable" } },
      }),
      /the answer's outcome was failed, not done/,
    ],
    [read({ answer: { isError: false } }), /the answer's outcome was missing, not done/],
    [read({ before: { settings: "unavailable" } }), /the read before the call holds no settings/],
    [read({ after: { settings: ["15.4"] } }), /the read after the call holds no settings/],
    [read({ answered: { settings: ["15.4"] } }), /the read when the call answered holds no settings/],
  ]) {
    assert.equal(judged.passed, false);
    assert.match(judged.problem, problem);
  }
  assert.equal(
    read({ before: spotsRead(undefined), answered: spotsRead([healed]), after: spotsRead([healed]) }).passed,
    true,
  );
});

test("an error the spot judge did not foresee is its failed step, naming the error", () => {
  const unreadable = {
    settings: {
      ProcessVersion: "15.4",
      get RetouchAreas() {
        throw new Error("the row cannot be read");
      },
    },
  };

  const judged = evaluateStep(spotStep("spot heal", healed, { answered: unreadable }));

  assert.equal(judged.passed, false);
  assert.match(judged.problem, /the spot step could not be judged: the row cannot be read/);
});

test("a malformed spot step leaves the mask record written", () => {
  const mask = {
    name: "linear create",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
  };
  const { steps } = judgeRun([
    mask,
    spotStep("spot heal", healed, { rendered: { check: "changes_within" } }),
    spotStep("spot remove", removed),
  ]);
  const result = certificationResult(status, steps, new Date("2026-11-12T10:00:00Z"));

  assert.deepEqual(result.record.checks, ["linear create"]);
  assert.match(result.record.spot_failures.join("; "), /spot heal: /);
});

test("a mask step whose read after the call holds no ProcessVersion is a failed step", () => {
  const judged = evaluateStep({
    name: "radial update",
    added: 1,
    answer: ok,
    before: raw([]),
    after: { settings: { MaskGroupBasedCorrections: [{}] } },
    admission: admitted(),
  });

  assert.equal(judged.passed, false);
  assert.match(judged.problem, /the read after the call holds no ProcessVersion/);
});

test("the record admits spots only when both spot steps passed on one process version and keeps masks either way", () => {
  const masks = [{ name: "linear create", passed: true, rendered: true, process_version: "15.4" }];
  const passed = (name, processVersion = "15.4") => ({
    name,
    passed: true,
    process_version: processVersion,
    spot: true,
  });
  const record = (steps) => certificationResult(status, steps, new Date("2026-11-12T10:00:00Z"));

  const both = record([...masks, passed("spot heal"), passed("spot remove")]);
  assert.deepEqual(both.record.spots, { process_versions: ["15.4"], checks: ["spot heal", "spot remove"] });
  assert.deepEqual([both.record.checks, both.record.process_versions, both.exitCode], [["linear create"], ["15.4"], 0]);

  const circles = [passed("spot heal"), passed("spot remove")];
  const full = record([...masks, ...circles, passed("spot stroke")]);
  assert.deepEqual(full.record.spots, {
    process_versions: ["15.4"],
    stroke_process_versions: ["15.4"],
    checks: ["spot heal", "spot remove", "spot stroke"],
  });
  assert.equal(full.exitCode, 0);
  const failedStroke = record([
    ...masks,
    ...circles,
    { name: "spot stroke", spot: true, passed: false, problem: "no patch" },
  ]);
  assert.deepEqual(failedStroke.record.spots, both.record.spots);
  assert.equal(failedStroke.exitCode, 1);
  assert.match(failedStroke.lines.join("\n"), /spot stroke: no patch/);
  const onlyStroke = record([...masks, passed("spot heal"), passed("spot stroke", "15.3")]);
  assert.deepEqual(onlyStroke.record.spots, { stroke_process_versions: ["15.3"], checks: ["spot stroke"] });
  assert.match(onlyStroke.lines.join("\n"), /spot remove: did not run/);

  const old = record(masks);
  assert.deepEqual([old.record.spots, old.record.spot_failures, old.exitCode], [undefined, undefined, 0]);

  for (const [steps, failure] of [
    [[passed("spot heal")], /spot remove: did not run/],
    [[passed("spot heal"), { name: "spot remove", passed: false, problem: "x", spot: true }], /spot remove: x/],
    [[passed("spot heal", "15.4"), passed("spot remove", "15.3")], /different process versions \(15.4, 15.3\)/],
    [
      [passed("spot heal"), passed("spot remove"), { name: "spot heal", passed: false, problem: "y", spot: true }],
      /spot heal: y/,
    ],
  ]) {
    const result = record([...masks, ...steps]);
    assert.equal(result.record.spots, undefined);
    assert.deepEqual(result.record.checks, ["linear create"]);
    assert.match(result.record.spot_failures.join("; "), failure);
    assert.equal(result.exitCode, 1);
    assert.match(result.lines.join("\n"), /admits no spot writes/);
  }
  assert.equal(
    judgeRun([spotStep("spot heal", healed), spotStep("spot remove", removed)]).steps.every((step) => step.spot),
    true,
  );
});

test("a stale static range keeps the mask record and fails the run, naming the key with both ranges", () => {
  const steps = [{ name: "linear create", passed: true, rendered: true, process_version: "15.4" }];
  const ranges = {
    compared: ["Contrast2012"],
    stale_ranges: [{ key: "Contrast2012", table: [-100, 100], live: [-100, 150] }],
    not_compared: [{ key: "Temperature", reason: "range depends on the photo", live: [1500, 50000] }],
  };

  const result = certificationResult(status, steps, new Date("2026-11-12T10:00:00Z"), { kitCommit: "abc1234", ranges });

  assert.deepEqual(result.record.checks, ["linear create"]);
  assert.deepEqual(result.record.ranges, { build: "16.0.0 build 1234567", ...ranges });
  assert.equal(result.exitCode, 1);
  assert.match(result.lines.join("\n"), /Contrast2012: table \[-100,100\], Lightroom \[-100,150\]/);
});

test("a run whose compared ranges all match exits cleanly", () => {
  const steps = [{ name: "linear create", passed: true, rendered: true, process_version: "15.4" }];

  const result = certificationResult(status, steps, new Date(), {
    ranges: { compared: ["Exposure2012"], stale_ranges: [], not_compared: [] },
  });

  assert.equal(result.exitCode, 0);
  assert.deepEqual(result.lines, []);
});

test("no record is built when any check failed or none ran", () => {
  const steps = [
    { name: "linear create", passed: true, process_version: "15.4" },
    { name: "sky batch", passed: false, problem: "tool failed: x" },
  ];

  assert.throws(() => buildCertificationRecord(status, steps, new Date()), /sky batch: tool failed: x/);
  assert.throws(() => buildCertificationRecord(status, [], new Date()), /no checks ran/);
  assert.throws(
    () => buildCertificationRecord({ running: { version: "16.0", build: null } }, steps.slice(0, 1), new Date()),
    /reports no build number/,
  );
});

test("--rejudge writes the record from a run file alone, with a corrected threshold, without Lightroom", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-rejudge-"));
  const certificationFile = path.join(directory, "mask-certification.json");
  const runFile = path.join(directory, "run.json");
  const step = {
    name: "Background created",
    added: 1,
    answer: ok,
    before: raw([]),
    after: raw([{}]),
    admission: admitted(),
    rendered: { check: "darkens_within", measured: { darkened: 0.2, share_in_region: 0.65, brightened: 0 } },
  };
  fs.writeFileSync(
    runFile,
    JSON.stringify({
      status: { ...status, certification_file: certificationFile },
      kit_commit: "abc1234",
      thresholds: THRESHOLDS,
      steps: [step],
      ranges: { compared: [], stale_ranges: [], not_compared: [] },
    }),
  );
  const script = path.join(REPO_ROOT, "tests", "e2e", "live", "certify-mask-writes.mjs");
  try {
    assert.equal(spawnSync(process.execPath, [script, "--rejudge", runFile], { encoding: "utf8" }).status, 1);
    assert.equal(fs.existsSync(certificationFile), false);

    const relaxed = spawnSync(
      process.execPath,
      [script, "--rejudge", runFile, "--threshold", "min_share_in_region=0.6"],
      { encoding: "utf8" },
    );
    assert.equal(relaxed.status, 0, relaxed.stderr);
    const record = JSON.parse(fs.readFileSync(certificationFile, "utf8"));
    assert.deepEqual(
      [record.checks, record.thresholds.min_share_in_region, record.judged_from, record.kit_commit],
      [["Background created"], 0.6, runFile, "abc1234"],
    );
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("the record replaces the file whole and leaves no temporary file", () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-cert-"));
  const file = path.join(directory, "nested", "mask-certification.json");
  try {
    writeCertification(file, { a: 1 });
    writeCertification(file, { a: 2 });

    assert.deepEqual(JSON.parse(fs.readFileSync(file, "utf8")), { a: 2 });
    assert.deepEqual(fs.readdirSync(path.dirname(file)), ["mask-certification.json"]);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
});

test("the plug-in admits the catalog the kit marks, by the same marker file name", () => {
  const admission = fs.readFileSync(
    path.join(REPO_ROOT, "plugin", "LightroomAgent.lrplugin", "masks", "MaskWriteAdmission.lua"),
    "utf8",
  );

  assert.equal(admission.match(/THROWAWAY_MARKER_FILE = "([^"]+)"/)?.[1], THROWAWAY_MARKER_FILE);
});

const fixtureSettings = (overrides = {}) => ({
  MaskGroupBasedCorrections: [],
  RetouchAreas: [],
  FilterList: { Filters: [] },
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
  ...overrides,
});

test("a fixture in the certified state, read with its lists and keys or with them absent, has no problems", () => {
  assert.deepEqual(fixtureStateProblems(fixtureSettings()), []);
  assert.deepEqual(fixtureStateProblems({}), []);
});

test("a fixture's baseline adds its profile: a raw on Adobe Standard with the Adobe Color Look, a non-raw with no Look", () => {
  const raw = fixtureSettings({ CameraProfile: "Adobe Standard", Look: { Name: "Adobe Color" } });
  assert.deepEqual(fixtureBaselineProblems(raw, true), []);
  assert.deepEqual(
    fixtureBaselineProblems({ ...raw, ConvertToGrayscale: true, Look: { Name: "Adobe Monochrome" } }, true),
    ["ConvertToGrayscale", "Look"],
  );
  assert.deepEqual(fixtureBaselineProblems({ ...raw, CameraProfile: "Camera Standard" }, true), ["CameraProfile"]);
  assert.deepEqual(fixtureBaselineProblems(fixtureSettings({ CameraProfile: "Embedded" }), false), []);
  assert.deepEqual(fixtureBaselineProblems(fixtureSettings({ Look: { Name: "Adobe Color" } }), false), ["Look"]);
  assert.deepEqual(
    [isRawFixture("_DSC0009.ARW"), isRawFixture("IMG_1.cr3"), isRawFixture("wide_plain.jpg"), isRawFixture(undefined)],
    [true, true, false, false],
  );
});

const editedFixtures = [
  ["a mask", { MaskGroupBasedCorrections: [{ CorrectionID: "A" }] }, ["MaskGroupBasedCorrections"]],
  ["a spot", { RetouchAreas: [{}] }, ["RetouchAreas"]],
  ["an Enhance filter", { FilterList: { Filters: [{}] } }, ["FilterList"]],
  ["a crop", { CropRight: 0.8, CropAngle: 2 }, ["CropRight", "CropAngle"]],
  ["a slider", { Exposure2012: 0.5 }, ["Exposure2012"]],
  ["a white balance", { WhiteBalance: "Custom" }, ["WhiteBalance"]],
  ["black and white", { ConvertToGrayscale: true }, ["ConvertToGrayscale"]],
  [
    "a Transform",
    { PerspectiveVertical: 10, PerspectiveScale: 90, PerspectiveUpright: 1 },
    ["PerspectiveVertical", "PerspectiveScale", "PerspectiveUpright"],
  ],
  [
    "an HSL adjustment",
    { HueAdjustmentRed: 5, LuminanceAdjustmentBlue: -20 },
    ["HueAdjustmentRed", "LuminanceAdjustmentBlue"],
  ],
];
for (const [what, overrides, keys] of editedFixtures) {
  test(`a fixture that still carries ${what} names the keys that differ`, () => {
    assert.deepEqual(fixtureStateProblems(fixtureSettings(overrides)), keys);
  });
}

test("only fixtures the reset answered as reset are proven; unknown and missing ones need a read", () => {
  const answer = {
    data: {
      results: [
        { photo_id: "1", status: "reset" },
        { photo_id: "2", status: "unknown" },
      ],
    },
    envelope: { unknown: [{ photo_id: "3" }] },
  };
  assert.deepEqual(fixturesNotProvenReset(answer, ["1", "2", "3", "4"]), ["2", "3", "4"]);
  assert.deepEqual(fixturesNotProvenReset({ data: { results: [{ photo_id: "1", status: "reset" }] } }, ["1"]), []);
});

test("a fixture the state read did not return, or returned edited, keeps certification from running", () => {
  const read = {
    photos: [
      { photo_id: "2", settings: fixtureSettings() },
      { photo_id: "3", settings: fixtureSettings({ Exposure2012: 1 }) },
    ],
  };
  assert.deepEqual(uncertifiedFixtures(read, ["2", "3", "4"]), [
    { photo_id: "3", keys: ["Exposure2012"] },
    { photo_id: "4", keys: ["not returned by the read"] },
  ]);
  assert.deepEqual(uncertifiedFixtures(read, ["2"]), []);
});

const W = 200,
  H = 120;
const frame = (luminance) => {
  const L = new Float64Array(W * H);
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) L[y * W + x] = luminance(x / W, y / H);
  return { w: W, h: H, L };
};
const sceneLuminance = (fx, fy) => (fy < 0.3 ? 0.9 : fy > 0.88 ? 0.85 : 0.4);
const skyStep = REGION_RENDERS["sky batch"];
const judgeSky = (after) =>
  renderPasses(regionRender(skyStep, regionDeltas(frame(sceneLuminance), frame(after), skyStep.regions)));

test("the sky batch passes a Sky that darkens the sky and also bright non-sky surfaces near the bottom", () => {
  assert.equal(
    judgeSky((fx, fy) => sceneLuminance(fx, fy) - (fy < 0.3 || fy > 0.88 ? 0.05 : 0)),
    true,
  );
});

test("the sky batch fails a darkening of the whole frame and an unchanged frame", () => {
  assert.equal(
    judgeSky((fx, fy) => sceneLuminance(fx, fy) - 0.1),
    false,
  );
  assert.equal(judgeSky(sceneLuminance), false);
});

test("clearMasks deletes the masks of each photo that holds some and names those photos", async () => {
  const counts = { 1: 3, 2: 0, 3: 1 };
  const calls = [];
  const toolData = async (name, args) => {
    calls.push([name, args]);
    return name === "list_masks" ? { count: counts[args.photo_ids[0]] } : {};
  };

  const cleared = await clearMasks(toolData, ["1", "2", "3"]);

  assert.deepEqual(cleared, ["1", "3"]);
  assert.deepEqual(
    calls.filter(([name]) => name === "delete_masks"),
    [
      ["delete_masks", { photo_ids: ["1"], all: true }],
      ["delete_masks", { photo_ids: ["3"], all: true }],
    ],
  );
});
