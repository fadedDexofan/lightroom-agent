import assert from "node:assert/strict";
import test from "node:test";
import { checkCameraMatching } from "../profiles.mjs";

const listing = (groups, warnings = []) => ({
  outcome: "done",
  envelope: { outcome: "done", data: { photo_id: "7", camera: "Brand Model", groups }, warnings },
});
const MATCHING = { group: "Camera Matching", profiles: [{ name: "Camera Standard", treatment: "color" }] };
const RAW = { group: "Adobe Raw", profiles: [{ name: "Adobe Color", treatment: "color" }] };

async function checked(reply) {
  const checks = [];
  const calls = [];
  const session = {
    async tool(name, args) {
      calls.push({ name, args });
      return reply;
    },
  };
  await checkCameraMatching(session, { check: (label, passed, detail) => checks.push({ label, passed, detail }) }, [
    "7",
  ]);
  assert.deepEqual(calls, [{ name: "list_profiles", args: { photo_ids: ["7"] } }]);
  return checks;
}

test("passes a raw whose listing holds Camera Matching profiles, recording camera and names", async () => {
  const checks = await checked(listing([RAW, MATCHING]));
  assert.deepEqual(
    checks.map(({ label, passed, detail }) => [label, passed, detail.camera, detail.camera_matching]),
    [["list_profiles lists Camera Matching profiles for photo 7", true, "Brand Model", ["Camera Standard"]]],
  );
});

for (const [name, reply] of [
  ["no Camera Matching group", listing([RAW])],
  ["an empty Camera Matching group", listing([RAW, { group: "Camera Matching", profiles: [] }])],
  ["the no-match warning", listing([RAW, MATCHING], ["no camera-specific profiles matched 'Brand Model'"])],
  ["a failed call", { outcome: "failed", envelope: { outcome: "failed", error: "Lightroom is not running" } }],
]) {
  test("fails the row for " + name, async () => {
    const [check] = await checked(reply);
    assert.equal(check.passed, false);
  });
}
