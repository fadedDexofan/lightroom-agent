import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const wrapper = fileURLToPath(new URL("./mutants-task.sh", import.meta.url));
const scope = ["--file", "src/lib.rs"];

function sweep(t, env, args = scope) {
  const dir = mkdtempSync(join(tmpdir(), "mutants-task-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const log = join(dir, "calls");
  writeFileSync(log, "");
  writeFileSync(
    join(dir, "cargo"),
    `#!/bin/sh
lockf -kst 0 "$TMPDIR/lightroom-agent-test.lock" true
printf '%s' "$?" >> "$TMPDIR/calls"
printf '\\t%s' "$@" >> "$TMPDIR/calls"
echo >> "$TMPDIR/calls"
case "$2" in
  --version) echo "cargo-mutants $VERSION" ;;
  --list) echo "$INVENTORY" ;;
  --in-place)
    if [ -n "$CARGO_MUTANTS_JOBS" ]; then echo "Inherited parallel jobs" >&2; exit 1; fi
    exit "$RESULT" ;;
esac
`,
    { mode: 0o755 },
  );
  const result = spawnSync("bash", [wrapper, ...args], {
    cwd: new URL("../image-orientation/", import.meta.url),
    encoding: "utf8",
    env: {
      ...process.env,
      PATH: `${dir}:${process.env.PATH}`,
      TMPDIR: dir,
      VERSION: "27.1.0",
      INVENTORY: "src/lib.rs:29:9: replace Orientation::swaps_sides -> bool with true",
      CARGO_MUTANTS_JOBS: "8",
      RESULT: "0",
      ...env,
    },
  });
  const calls = readFileSync(log, "utf8")
    .split("\n")
    .filter(Boolean)
    .map((line) => line.split("\t"));
  return { ...result, calls };
}

const lockBusy = "75";
const version = [lockBusy, "mutants", "--version"];
const list = [lockBusy, "mutants", "--list"];
const NO_LOCKF = process.platform !== "darwin" && "the wrapper takes the shared test lock with macOS lockf";

test("a different cargo-mutants version stops before listing and names the pinned install", { skip: NO_LOCKF }, (t) => {
  const result = sweep(t, { VERSION: "27.1.01" });
  assert.match(result.stderr, /cargo install --locked cargo-mutants@27\.1\.0\b/);
  assert.notEqual(result.status, 0);
  assert.deepEqual(result.calls, [version]);
});

test("an empty inventory stops before mutation", { skip: NO_LOCKF }, (t) => {
  const result = sweep(t, { INVENTORY: "   " });
  assert.match(result.stderr, /no mutants/i);
  assert.notEqual(result.status, 0);
  assert.deepEqual(result.calls, [version, [...list, ...scope]]);
});

test("the lock covers listing and the same in-place scope with twice the baseline timeout", { skip: NO_LOCKF }, (t) => {
  const result = sweep(t, {});
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.calls, [
    version,
    [...list, ...scope],
    [
      lockBusy,
      "mutants",
      "--in-place",
      "--no-shuffle",
      "--timeout-multiplier",
      "2",
      "--minimum-test-timeout",
      "1",
      ...scope,
    ],
  ]);
});

test("combined filters keep their argument boundaries and the sweep exit status", { skip: NO_LOCKF }, (t) => {
  const args = ["--re", "swap|stored size", "--in-diff", "/tmp/my changes.patch"];
  const result = sweep(t, { RESULT: "2" }, args);
  assert.equal(result.status, 2, result.stderr);
  assert.deepEqual(result.calls[1], [...list, ...args]);
  assert.deepEqual(result.calls[2].slice(-4), args);
});

test("the scope cannot enable parallel jobs", (t) => {
  const result = sweep(t, {}, [...scope, "--jobs", "2"]);
  assert.match(result.stderr, /--jobs/);
  assert.notEqual(result.status, 0);
  assert.deepEqual(result.calls, []);
});
