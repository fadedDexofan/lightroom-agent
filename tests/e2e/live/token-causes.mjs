import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import { SERVER_BIN } from "./lib/paths.mjs";
import { createReport } from "./lib/proof.mjs";

function refusedWith(stdout, expected) {
  try {
    const reply = JSON.parse(stdout);
    const envelope = JSON.parse(reply.content[0].text);
    return reply.isError === true && envelope.outcome === "failed" && envelope.error === expected;
  } catch {
    return false;
  }
}

requireThrowawayCatalog();
const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-token-"));
const report = createReport(
  "token-causes",
  process.argv.includes("--evidence")
    ? process.argv
    : [...process.argv, "--evidence", path.join(directory, "report.json")],
);
for (const cause of ["wrong", "missing"]) {
  const file = path.join(directory, cause);
  if (cause === "wrong") fs.writeFileSync(file, "wrong-token-deadbeef");
  const { status, stdout, stderr, error } = spawnSync("node", [SERVER_BIN, "call", "get_catalog_info"], {
    encoding: "utf8",
    env: { ...process.env, LIGHTROOM_AGENT_TOKEN_PATH: file },
    timeout: 30_000,
  });
  const expected =
    cause === "wrong"
      ? "The Lightroom Agent token does not match the running plug-in. Click Stop Server, then Start Server in Plug-in Manager, and check LIGHTROOM_AGENT_TOKEN_PATH if it is set."
      : `Lightroom Agent token file not found at ${file}. Open Lightroom and click 'Start Server' in Plug-in Manager to generate one.`;
  const passed = status === 1 && refusedWith(stdout, expected);
  if (report.check(cause, passed, { file, status, stdout, stderr, error: error?.message }) && cause === "wrong") {
    fs.unlinkSync(file);
  }
}
if (report.finish().passed && process.argv.includes("--evidence")) fs.rmdirSync(directory);
