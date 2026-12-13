import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const read = (...parts) => fs.readFileSync(path.join(repoRoot, ...parts), "utf8").replaceAll("\r\n", "\n");

const PERMISSIVE = new Set([
  "MIT",
  "Apache-2.0",
  "BSD-2-Clause",
  "BSD-3-Clause",
  "ISC",
  "Zlib",
  "Unicode-3.0",
  "CDLA-Permissive-2.0",
  "IJG",
]);

const section = (toml, header) => {
  const start = toml.indexOf(`${header}\n`);
  assert.notEqual(start, -1, `${header} is missing`);
  const rest = toml.slice(start + header.length + 1);
  const end = rest.search(/^\[/m);
  return end === -1 ? rest : rest.slice(0, end);
};

const stringsOf = (text) => [...text.matchAll(/"([^"]*)"/g)].map((match) => match[1]);

const sourcesOf = (folder) =>
  fs.readdirSync(folder, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(folder, entry.name);
    if (entry.isDirectory()) return sourcesOf(full);
    return entry.name.endsWith(".rs") ? [full] : [];
  });

const RUST_CRATES = [
  {
    crate: "focus-worker",
    workflow: "focus-worker.yml",
    tasks: "focus",
    lint: ["cargo fmt --check", "cargo clippy --all-targets --locked -- -D warnings", "cargo deny --locked check"],
    test: ["cargo nextest run --locked"],
    tools: "aqua:EmbarkStudios/cargo-deny",
    exceptions: ["rawler", "LGPL-2.1"],
  },
  {
    crate: "measure-image",
    workflow: "measure-image.yml",
    tasks: "measure",
    lint: [
      "cargo fmt --check",
      "cargo clippy --all-targets --locked -- -D warnings",
      "cargo clippy --target wasm32-wasip1 --locked -- -D warnings",
      "cargo deny --locked check",
    ],
    test: ["cargo nextest run --locked", "cargo test --locked --target wasm32-wasip1"],
    tools: "node aqua:EmbarkStudios/cargo-deny",
    exceptions: [],
  },
  {
    crate: "image-orientation",
    workflow: "image-orientation.yml",
    tasks: "orientation",
    lint: [
      "cargo fmt --check",
      "cargo clippy --all-targets --locked -- -D warnings",
      "cargo clippy --target wasm32-wasip1 --locked -- -D warnings",
      "cargo deny --locked check",
    ],
    test: ["cargo nextest run --locked"],
    tools: "aqua:EmbarkStudios/cargo-deny",
    exceptions: [],
  },
];

for (const { crate, workflow: workflowFile, tasks, lint: lintRuns, test: testRuns, tools, exceptions } of RUST_CRATES) {
  test(`rust_crate_job_runs_clippy_fmt_and_deny: CI lints, formats, vets and tests ${crate} without suppressions`, () => {
    const workflow = read(".github", "workflows", workflowFile);
    assert.match(workflow, /^ {2}push:\n {4}branches: \[main\]$/m);
    assert.match(workflow, /^ {2}pull_request:\n {4}branches: \[main\]$/m);
    const mise = read(".mise.toml");
    const nextest = section(mise, "[tools]").match(/^cargo-nextest = "(\d+\.\d+\.\d+)"$/m);
    assert.ok(nextest, "mise pins cargo-nextest");
    const install = `${tools} cargo-nextest@${nextest[1]}`;
    assert.ok(workflow.includes(`\n          install_args: ${install}\n`), install);
    assert.ok(workflow.includes(`          NEXTEST_PROFILE: ci\n        run: mise run ${tasks}:test`));
    const runs = [...workflow.matchAll(/^\s+run: (.+)$/gm)].map((match) => match[1].trim());
    assert.deepEqual(runs, [`mise run ${tasks}:lint`, `mise run ${tasks}:test`]);

    assert.match(section(mise, "[tools]"), /^"aqua:EmbarkStudios\/cargo-deny" = "\d+\.\d+\.\d+"$/m);
    const lint = section(mise, `[tasks."${tasks}:lint"]`);
    assert.match(lint, new RegExp(`^dir = "${crate}"$`, "m"));
    assert.deepEqual(stringsOf(lint.match(/^run = \[([^\]]*)\]$/m)?.[1] ?? ""), lintRuns);
    const tests = section(mise, `[tasks."${tasks}:test"]`);
    assert.match(tests, new RegExp(`^dir = "${crate}"$`, "m"));
    const testRun = tests.match(/^run = (?:\[([^\]]*)\]|("[^"]*"))$/m);
    assert.deepEqual(stringsOf(testRun?.[1] ?? testRun?.[2] ?? ""), testRuns);

    const manifest = read(crate, "Cargo.toml");
    const clippy = section(manifest, "[lints.clippy]");
    for (const group of ["all", "pedantic"]) {
      assert.match(clippy, new RegExp(`^${group} = \\{ level = "deny", priority = -1 \\}$`, "m"), group);
    }
    for (const rule of ["unwrap_used", "expect_used", "panic", "indexing_slicing", "cast_possible_truncation"]) {
      assert.match(clippy, new RegExp(`^${rule} = "deny"$`, "m"), rule);
    }
    assert.doesNotMatch(manifest, /"(allow|warn|expect)"/);
    assert.match(section(manifest, "[lints.rust]"), /^unsafe_code = "forbid"$/m);
    assert.equal(fs.existsSync(path.join(repoRoot, crate, "clippy.toml")), false);
    for (const file of sourcesOf(path.join(repoRoot, crate, "src"))) {
      assert.doesNotMatch(fs.readFileSync(file, "utf8"), /#!?\[(allow|expect)\(/, file);
    }

    const deny = read(crate, "deny.toml");
    const licences = section(deny, "[licenses]");
    const allowed = stringsOf(licences.match(/^allow = \[(.*)\]$/m)?.[1] ?? "");
    assert.notEqual(allowed.length, 0);
    assert.deepEqual(
      allowed.filter((licence) => !PERMISSIVE.has(licence)),
      [],
    );
    assert.deepEqual(stringsOf(licences.match(/^exceptions = \[(.*)\]$/m)?.[1] ?? ""), exceptions);
    assert.doesNotMatch(deny, /^ignore\s*=/m);
  });
}

test("release_repeats_no_ci_check_on_a_pull_request: the release build runs CI's checks only outside pull requests", () => {
  const ci = read(".github", "workflows", "ci.yml");
  const release = read(".github", "workflows", "release.yml");
  const build = release.slice(release.indexOf("\n  build:\n"), release.indexOf("\n  focus-worker:\n"));
  const steps = build.split(/\n(?= {6}- )/).slice(1);
  const checks = [
    "npm run check",
    "npm run lint",
    "npm run test:coverage",
    "node scripts/ci-changes.mjs --check-generated",
    'node --test "tests/e2e/live/unit/*.test.mjs"',
    'node --test "scripts/*.test.mjs"',
  ];
  for (const check of checks) {
    assert.ok(ci.includes(check), `ci.yml runs ${check}`);
    const running = steps.filter((step) => step.includes(check));
    assert.notEqual(running.length, 0, `the release build runs ${check}`);
    for (const step of running) assert.match(step, /^ {8}if: github\.event_name != 'pull_request'$/m, check);
  }
});
