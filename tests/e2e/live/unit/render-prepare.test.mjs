import assert from "node:assert/strict";
import test from "node:test";
import { checkPreparedAlone } from "../render-prepare.mjs";

const DEVELOP = { settings: { GlowStyle: 2 } };
const PROFILE = { profile: "Camera Standard" };
const REASON = "Glow is unavailable for photo 8";
const MISFIT =
  "No profile of that name is listed for photo 8 (an unknown camera): Camera Standard in Camera Matching (Other Camera): made for another camera";
const MIXER = { settings: { GrayMixerRed: 10 } };
const BROKEN =
  "GrayMixer keys need ConvertToGrayscale true (Lightroom keeps them only on a black and white photo): set_treatment black_and_white first";
const AI_REFUSAL =
  "Lightroom reports that this photo's AI settings are out of date. Exporting it could wait on Lightroom's AI Updates Recommended dialog, so this export was not started: run update_ai_settings on the photo, then call again";
const rendered = (id, index) => ({ photo_id: id, route: "private", width: 256, height: 170, image_index: index });
const reply = ({ outcome = "partial", failed = [{ photo_id: "8", reason: REASON }], results, images, remaining }) => ({
  outcome,
  envelope: {
    outcome,
    failed,
    data: { results: results ?? [rendered("7", 1), rendered("9", 2)] },
    ...(remaining && { remaining }),
  },
  images: Array.from({ length: images ?? 2 }, () => ({ type: "image" })),
});

async function checked(answer, { cause = { unavailable: "Glow" }, develop = DEVELOP } = {}) {
  const checks = [];
  const calls = [];
  const session = {
    async tool(name, args) {
      calls.push({ name, args });
      return answer;
    },
  };
  await checkPreparedAlone(
    session,
    { check: (label, passed, detail) => checks.push({ label, passed, detail }) },
    {
      photos: ["7", "8", "9"],
      failing: "8",
      develop,
      cause,
    },
  );
  assert.deepEqual(calls, [{ name: "render_photo", args: { photo_ids: ["7", "8", "9"], size: 256, develop } }]);
  return checks;
}

for (const [name, cause, develop, reason, label] of [
  [
    "its unavailable companion",
    { unavailable: "Glow" },
    DEVELOP,
    REASON,
    "render_photo fails photo 8 alone at preparation for its unavailable Glow and renders 7 and 9",
  ],
  [
    "a profile that does not fit it",
    { misfit: true },
    PROFILE,
    MISFIT,
    "render_photo fails photo 8 alone at preparation for a profile that does not fit it and renders 7 and 9",
  ],
  [
    "a develop rule its companion breaks",
    { breaks: BROKEN },
    MIXER,
    BROKEN,
    "render_photo fails photo 8 alone at preparation for a broken develop rule and renders 7 and 9",
  ],
]) {
  test(`passes when the failing photo alone is failed for ${name} and the other two render`, async () => {
    const [check] = await checked(reply({ failed: [{ photo_id: "8", reason }] }), { cause, develop });
    assert.equal(check.label, label);
    assert.equal(check.passed, true, check.detail.problems.join("; "));
    assert.deepEqual(check.detail.failed, [{ photo_id: "8", reason }]);
  });
}

for (const [name, cause, develop, reason, problem] of [
  [
    "an AI refusal stands in for the unavailable companion",
    { unavailable: "Glow" },
    DEVELOP,
    AI_REFUSAL,
    `photo 8 failed for "${AI_REFUSAL}", not "${REASON}"`,
  ],
  [
    "another key is the unavailable one",
    { unavailable: "Glow" },
    DEVELOP,
    "Tint is unavailable for photo 8",
    `photo 8 failed for "Tint is unavailable for photo 8", not "${REASON}"`,
  ],
  [
    "the unavailable companion names another photo",
    { unavailable: "Glow" },
    DEVELOP,
    "Glow is unavailable for photo 7",
    `photo 8 failed for "Glow is unavailable for photo 7", not "${REASON}"`,
  ],
  [
    "a profile misfit stands in for the unavailable companion",
    { unavailable: "Glow" },
    DEVELOP,
    MISFIT,
    `photo 8 failed for "${MISFIT}", not "${REASON}"`,
  ],
  [
    "an unavailable companion stands in for the broken rule",
    { breaks: BROKEN },
    MIXER,
    "ConvertToGrayscale is unavailable for photo 8",
    `photo 8 failed for "ConvertToGrayscale is unavailable for photo 8", not "${BROKEN}"`,
  ],
  [
    "an unavailable companion stands in for the profile misfit",
    { misfit: true },
    PROFILE,
    REASON,
    `photo 8 failed for "${REASON}", not "No profile of that name is listed for photo 8 (…"`,
  ],
]) {
  test("fails the row when " + name, async () => {
    const [check] = await checked(reply({ failed: [{ photo_id: "8", reason }] }), { cause, develop });
    assert.equal(check.passed, false);
    assert.deepEqual(check.detail.problems, [problem]);
  });
}

for (const [name, answer, problem] of [
  [
    "the whole call failed",
    { outcome: "failed", envelope: { outcome: "failed", error: REASON }, images: [] },
    "render_photo answered failed",
  ],
  ["another photo failed", reply({ failed: [{ photo_id: "7", reason: REASON }] }), "failed names 7, not 8"],
  ["the failing photo rendered", reply({ failed: [], outcome: "done" }), "failed names no photo, not 8"],
  ["a photo is missing from the renders", reply({ results: [rendered("7", 1)], images: 1 }), "rendered 7, not 7, 9"],
  ["a render carries no image", reply({ images: 1 }), "1 images for 2 rendered photos"],
  ["a photo stayed remaining", reply({ remaining: ["9"] }), "remaining 9"],
]) {
  test("fails the row when " + name, async () => {
    const [check] = await checked(answer);
    assert.equal(check.passed, false);
    assert.ok(check.detail.problems.includes(problem), check.detail.problems.join("; "));
  });
}
