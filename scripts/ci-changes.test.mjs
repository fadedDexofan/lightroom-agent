import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const script = path.join(path.dirname(fileURLToPath(import.meta.url)), "ci-changes.mjs");

const classify = (...files) =>
  spawnSync(process.execPath, [script], { input: files.join("\n"), encoding: "utf8" }).stdout;

test("a change made only of documentation needs no build or test", () => {
  assert.equal(
    classify(
      "README.md",
      "README.ru.md",
      "RELEASE_NOTES.md",
      "CLAUDE.md",
      "plugin/LightroomAgent.lrplugin/masks/CLAUDE.md",
      "server/src/bridge/AGENTS.md",
      "GLOSSARY.md",
      "docs/reference.md",
      "docs/adr/0001-one-result-envelope.md",
      "docs/assets/demo-after.jpg",
      ".github/ISSUE_TEMPLATE/bug.yml",
      ".github/pull_request_template.md",
    ),
    "code=false\n",
  );
});

test("any file outside the documentation needs the build and tests", () => {
  for (const file of [
    "skills/lightroom-agent/SKILL.md",
    "server/README.md",
    "plugin/LightroomAgent.lrplugin/Info.lua",
    "codex/skills/lightroom-agent/SKILL.md",
    ".github/workflows/ci.yml",
    "scripts/ci-changes.mjs",
    ".mise.toml",
    "LICENSE",
  ]) {
    assert.equal(classify("README.md", file), "code=true\n", file);
  }
});

test("a file renamed into the documentation still counts under its old path", () => {
  assert.equal(classify("docs/moved.md", "server/src/moved.ts"), "code=true\n");
});

test("an empty or unreadable file list needs the build and tests", () => {
  assert.equal(classify(), "code=true\n");
  assert.equal(classify("", "  "), "code=true\n");
});

const all = "build format server lua scripts live orientation measure focus";
for (const [expected, ...files] of [
  ["none", "README.md", "docs/guide.md", "plugin/LightroomAgent.lrplugin/CLAUDE.md"],
  [
    "build format server",
    "docs/reference.md",
    "server/tests/tools/toolsets.test.ts",
    "server/tests/fixtures/published-tools.json",
  ],
  ["build format server lua", "server/tests/fixtures/copy-replies.json", "server/tests/fixtures/profiles/listed.json"],
  ["build format server lua measure", "server/tests/fixtures/srgb-transfer.json"],
  [
    "build format server measure",
    "server/tests/fixtures/icc/sRGB_v4_ICC_preference.icc",
    "measure-image/fixtures/lines.jpg",
  ],
  [
    "build format server lua scripts",
    "plugin/LightroomAgent.lrplugin/Contract.lua",
    "plugin/LightroomAgent.lrplugin/Info.lua",
    "server/src/bridge/contract-lua.ts",
    "server/src/tools/contracts/masks.ts",
    "server/scripts/generate-contract.mjs",
  ],
  [
    "build format server lua scripts live",
    "plugin/LightroomAgent.lrplugin/masks/MaskWriteAdmission.lua",
    "server/src/install/agent-docs.ts",
  ],
  ["format lua", "plugin/spec/Log_spec.lua", "plugin/spec/fixtures/mask-inversions.json"],
  [
    "build format server scripts",
    "skills/lightroom-agent/SKILL.md",
    "codex/skills/lightroom-agent/SKILL.md",
    "mcpb/manifest.json",
    "server.json",
    "mcp.json",
    "server/dist/measure-image.wasm",
  ],
  ["format scripts", "scripts/ci-changes.mjs", "scripts/mutants-task.sh", "manual-test.mjs", "docs/installation.ru.md"],
  ["build format live", "tests/e2e/live/unit/helpers.test.mjs"],
  ["build format server live", "tests/e2e/live/lib/plugin-bundle.mjs", "tests/e2e/mcp-runner.mjs"],
  ["format scripts focus", "focus-worker/src/metric.rs"],
  ["format focus", "focus-worker/tests/stdio.rs"],
  ["build format server scripts focus", "focus-worker/models/models.json", "focus-worker/release-assets.json"],
  ["build format server scripts measure", "measure-image/src/grid.rs", "measure-image/fixtures/progressive.jpg"],
  ["format measure", "measure-image/tests/protocol.rs"],
  ["build format server scripts orientation measure focus", "image-orientation/src/lib.rs"],
  [
    all,
    "docs/mystery.exe",
    "server/tests/package.json",
    "server/tests/fixtures/.eslintrc.json",
    "unknown/file",
    "server/other.bin",
    "server/package-lock.json",
    "measure-image/Cargo.lock",
    "focus-worker/rust-toolchain.toml",
    "server/vitest.config.ts",
    "image-orientation/.config/nextest.toml",
    "scripts/tool.config.mjs",
    ".github/workflows/ci.yml",
    ".mise.toml",
  ],
]) {
  for (const file of files) {
    test(`local checks for ${file}`, () => {
      assert.equal(select(file), expected);
    });
  }
}

function select(...files) {
  const result = spawnSync(process.execPath, [script, "--select"], { input: files.join("\n"), encoding: "utf8" });
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.trim();
}

test("local checks combine readers once, build first and default to all without a reliable scope", () => {
  assert.equal(
    select(
      "README.md",
      "plugin/spec/Log_spec.lua",
      "server/tests/tools/toolsets.test.ts",
      "focus-worker/src/metric.rs",
    ),
    "build format server lua scripts focus",
  );
  assert.equal(select("server/tests/tools/toolsets.test.ts", "unknown"), all);
  assert.equal(select(), all);
});

for (const [file, state] of [
  ["server.json", "tracked"],
  ["codex/skills/lightroom-agent/extra.md", "untracked"],
  ["server/src/focus/focus-release.ts", "staged deletion"],
]) {
  test(`--run rejects generated drift in ${file} (${state}) immediately after the build`, (t) => {
    const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "ci-changes-"));
    t.after(() => fs.rmSync(cwd, { recursive: true, force: true }));
    const git = (...args) => execFileSync("git", args, { cwd });
    git("init", "-q");
    const tracked = state === "staged deletion" ? file : "server.json";
    const directory = path.dirname(path.join(cwd, file));
    fs.mkdirSync(directory, { recursive: true });
    fs.writeFileSync(path.join(cwd, tracked), "{}");
    git("add", tracked);
    git("-c", "user.name=Test", "-c", "user.email=test@example.org", "commit", "--no-gpg-sign", "-qm", "fixture");
    if (state === "staged deletion") {
      git("rm", file);
      fs.mkdirSync(directory, { recursive: true });
    }
    fs.writeFileSync(
      path.join(cwd, "mise"),
      `#!/bin/sh
echo "$2"
if [ "$2" = build ]; then echo changed > "${file}"; fi
`,
      { mode: 0o755 },
    );
    const result = spawnSync(process.execPath, [script, "--run"], {
      cwd,
      encoding: "utf8",
      env: { ...process.env, PATH: `${cwd}:${process.env.PATH}` },
    });
    assert.notEqual(result.status, 0, result.stdout);
    assert.match(result.stdout, /^build$/m);
    assert.ok((result.stdout + result.stderr).includes(file));
    assert.doesNotMatch(result.stdout, /^server:check$/m);
  });
}
