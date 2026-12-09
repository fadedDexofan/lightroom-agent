import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { fakeServerBin } from "./fake-server.mjs";

const RUNNER = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "mcp-runner.mjs");

async function runMode(t, mode, behaviour) {
  const { root, bin } = fakeServerBin(t);
  const temporary = path.join(root, "tmp");
  fs.mkdirSync(temporary);
  const child = spawn(process.execPath, [RUNNER, mode], {
    env: { PATH: bin, HOME: root, TMPDIR: temporary, FAKE_SERVER_BEHAVIOUR: behaviour },
  });
  let output = "";
  child.stdout.on("data", (chunk) => (output += chunk));
  child.stderr.on("data", (chunk) => (output += chunk));
  const [status] = await once(child, "close");
  return { status, output };
}

test("the refusal modes pass only when the plug-in answers the right settings and not the wrong ones", async (t) => {
  const [closed, acceptsAll, wrongToken, wrongPorts] = await Promise.all([
    runMode(t, "wrong-token", "closed"),
    runMode(t, "wrong-token", "accepts"),
    runMode(t, "wrong-token", "refuses-wrong-settings"),
    runMode(t, "port-mismatch", "refuses-wrong-settings"),
  ]);

  assert.equal(closed.status, 1, closed.output);
  assert.match(closed.output, /no plug-in to test against/);
  assert.equal(acceptsAll.status, 1, acceptsAll.output);
  assert.match(acceptsAll.output, /UNEXPECTED/);
  assert.equal(wrongToken.status, 0, wrongToken.output);
  assert.equal(wrongPorts.status, 0, wrongPorts.output);
});
