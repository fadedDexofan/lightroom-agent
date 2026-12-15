import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { LIGHTROOM_PROCESS_NAME, LIVE_DIR, THROWAWAY_MARKER_FILE } from "../lib/paths.mjs";
import { fakeServerBin } from "./fake-server.mjs";

const extended = ["0,0", "128.5,150", "255,255"];
const plain = ["0,0", "255,255"];
const range = (MaskID, fields) => ({
  What: "Mask/RangeMask",
  MaskID,
  CorrectionRangeMask: { Type: 1, ...fields },
});

function run(t, curve, main, tools) {
  const { root, bin } = fakeServerBin(t, {
    ps: `#!/bin/sh\necho "4242 /Applications/X.app/Contents/MacOS/${LIGHTROOM_PROCESS_NAME}"\n`,
    lsof: '#!/bin/sh\necho "n$HOME/Throwaway.lrcat"\n',
    sqlite3: '#!/bin/sh\n[ "$1" = "-readonly" ] || exit 1\necho 2\n',
  });
  fs.writeFileSync(path.join(root, THROWAWAY_MARKER_FILE), "{}");
  const evidence = path.join(root, "evidence.json");
  const calls = path.join(root, "calls");
  const saved = (photo_id, entries) => ({ photos: [{ photo_id, settings: { MaskGroupBasedCorrections: entries } }] });
  const result = spawnSync(
    process.execPath,
    [path.join(LIVE_DIR, "mask-stored-forms.mjs"), "1", "ui", "--evidence", evidence],
    {
      encoding: "utf8",
      timeout: 20000,
      env: {
        HOME: root,
        PATH: bin,
        FAKE_SERVER_CALLS: calls,
        FAKE_SERVER_BEHAVIOUR: "accepts",
        FAKE_SERVER_REPLIES: JSON.stringify({
          get_develop_settings: [
            saved("1", [
              { CorrectionID: "other", MainCurve: plain },
              { CorrectionID: "ui", ...curve },
            ]),
            tools ? saved("2", [{ CorrectionID: "r", CorrectionMasks: tools }]) : { photos: [] },
          ],
          get_mask: [{ photo_id: "1", mask_id: "ui", curves: { main } }],
        }),
      },
    },
  );
  assert.equal(result.stderr, "");
  assert.deepEqual(fs.readFileSync(calls, "utf8").trim().split("\n"), [
    "started",
    "list_collections",
    "get_develop_settings",
    "get_mask",
    "get_develop_settings",
  ]);
  const report = JSON.parse(fs.readFileSync(evidence, "utf8"));
  assert.equal(result.status, report.passed ? 0 : 1);
  return report.checks;
}

test("reads fractional extended points and distinguishes empty, absent and populated PointModels", (t) => {
  const [curve, samples] = run(
    t,
    { MainCurve: plain, ExtendedMainCurve: extended },
    [0, 0, 128.5, 150, 255, 255],
    [
      range("empty", { PointModels: [] }),
      range("absent", {}),
      range("one", { PointModels: ["0 0 0 0 0 0"] }),
      { What: "Mask/RangeMask", CorrectionRangeMask: { Type: 2 } },
    ],
  );
  assert.equal(curve.passed, true);
  assert.equal(samples.passed, true);
  assert.deepEqual(
    samples.detail.ranges.map(({ tool_id, form }) => [tool_id, form]),
    [
      ["empty", "empty"],
      ["absent", "absent"],
      ["one", "populated"],
    ],
  );
  assert.equal(curve.detail.channels.main.fractional_extended, true);
});

test("keeps both the raw curve and the wrong reply on fallback and still reports a populated range", (t) => {
  const [curve, samples] = run(
    t,
    { MainCurve: plain, ExtendedMainCurve: extended },
    [0, 0, 255, 255],
    [range("one", { PointModels: ["0 0 0 0 0 0"] })],
  );
  assert.equal(curve.passed, false);
  assert.deepEqual(curve.detail.channels.main.extended, extended);
  assert.deepEqual(curve.detail.reply.data.curves.main, [0, 0, 255, 255]);
  assert.equal(samples.passed, true);
  assert.equal(samples.detail.ranges[0].form, "populated");
});

test("neither a different mask's curve nor a photo without colour ranges proves the observation", (t) => {
  const [curve, samples] = run(t, {}, [0, 0, 255, 255], []);
  assert.equal(curve.passed, false);
  assert.equal(samples.passed, false);
});

test("a failed candidate read leaves its photo id and reason beside the completed curve", (t) => {
  const [curve, samples] = run(t, { MainCurve: plain }, [0, 0, 255, 255]);
  assert.equal(curve.passed, true);
  assert.equal(samples.passed, false);
  assert.deepEqual(samples.detail.errors, [{ photo_id: "2", error: "get_develop_settings: photo 2 not found" }]);
});
