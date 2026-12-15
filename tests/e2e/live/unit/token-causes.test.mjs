import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { fakeServerBin } from "./fake-server.mjs";

const script = fileURLToPath(new URL("../token-causes.mjs", import.meta.url));
const cli = `#!${process.execPath}
const fs = require("node:fs");
const file = process.env.LIGHTROOM_AGENT_TOKEN_PATH;
const present = fs.existsSync(file);
if (process.argv.slice(3).join(" ") !== "call get_catalog_info") process.exit(2);
if (present && !fs.readFileSync(file, "utf8").trim()) process.exit(2);
const error = present
  ? "The Lightroom Agent token does not match the running plug-in. Click Stop Server, then Start Server in Plug-in Manager, and check LIGHTROOM_AGENT_TOKEN_PATH if it is set."
  : "Lightroom Agent token file not found at " + file + ". Open Lightroom and click 'Start Server' in Plug-in Manager to generate one.";
const wrong = process.env.FAIL === (present ? "wrong" : "missing");
const text = JSON.stringify({outcome: "failed", error: wrong ? "different plug-in build" : error});
console.log(JSON.stringify({isError: true, content: [{type: "text", text}]}));
process.exitCode = 1;
`;

for (const fail of ["neither", "wrong", "missing"]) {
  test(`one-shot CLI token checks with an incorrect reply for ${fail}`, (t) => {
    const { root, bin } = fakeServerBin(t, {
      node: cli,
      ps: '#!/bin/sh\necho "4242 /Applications/X.app/Contents/MacOS/Adobe Lightroom Classic"\n',
      lsof: '#!/bin/sh\necho "n$LRAGENT_LIVE_THROWAWAY_CATALOG"\n',
    });
    const evidence = path.join(root, "report.json");
    const run = spawnSync(process.execPath, [script, "--evidence", evidence], {
      encoding: "utf8",
      env: {
        HOME: root,
        TMPDIR: root,
        PATH: bin,
        FAIL: fail,
        LRAGENT_LIVE_THROWAWAY_CATALOG: path.join(root, "kit.lrcat"),
      },
    });
    assert.equal(run.status, fail === "neither" ? 0 : 1, run.stdout + run.stderr);
    const { checks } = JSON.parse(fs.readFileSync(evidence, "utf8"));
    assert.deepEqual(
      checks.map((check) => check.passed),
      [fail !== "wrong", fail !== "missing"],
    );
    assert.equal(fs.existsSync(checks[0].detail.file), fail === "wrong");
    if (fail !== "neither")
      assert.match(checks.find((check) => !check.passed).detail.stdout, /different plug-in build/);
  });
}
