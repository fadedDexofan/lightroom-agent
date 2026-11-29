import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";

const RUNNER = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "mcp-runner.mjs");

function runWrongToken(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-runner-token-"));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const bin = path.join(root, "bin");
  const temporary = path.join(root, "tmp");
  const record = path.join(root, "record.json");
  fs.mkdirSync(bin);
  fs.mkdirSync(temporary);
  fs.writeFileSync(
    path.join(bin, "node"),
    `#!${process.execPath}
const fs = require("node:fs");
const path = require("node:path");
const token = process.env.LIGHTROOM_AGENT_TOKEN_PATH;
const directory = path.dirname(token);
fs.writeFileSync(${JSON.stringify(record)}, JSON.stringify({
  token,
  content: fs.readFileSync(token, "utf8"),
  siblings: fs.readdirSync(directory),
  directoryMode: fs.statSync(directory).mode & 0o777,
}));
process.exit(1);
`,
    { mode: 0o755 },
  );
  const { status } = spawnSync(process.execPath, [RUNNER, "wrong-token"], {
    timeout: 20_000,
    env: { PATH: bin, HOME: root, TMPDIR: temporary },
  });
  return { status, temporary, handed: JSON.parse(fs.readFileSync(record, "utf8")) };
}

test("wrong_token_file_in_private_directory: the server gets a token alone in a new user-only directory", (t) => {
  const { temporary, handed } = runWrongToken(t);
  assert.equal(path.dirname(path.dirname(handed.token)), temporary);
  assert.deepEqual(handed.siblings, [path.basename(handed.token)]);
  assert.equal(handed.directoryMode, 0o700);
  assert.equal(handed.content, "wrong-token-deadbeef");
});

test("wrong_token_directory_removed_after_failed_start: nothing is left when the server exits at once", (t) => {
  const { status, temporary, handed } = runWrongToken(t);
  assert.equal(status, 1);
  assert.equal(fs.existsSync(handed.token), false);
  assert.equal(fs.existsSync(path.dirname(handed.token)), false);
  assert.deepEqual(fs.readdirSync(temporary), []);
});
