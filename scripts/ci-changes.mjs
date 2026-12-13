#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import fs from "node:fs";

const isDocs = (file) =>
  file.startsWith("docs/") ||
  (!file.includes("/") && file.endsWith(".md")) ||
  /(^|\/)(CLAUDE|AGENTS)\.md$/.test(file) ||
  file.startsWith(".github/ISSUE_TEMPLATE/") ||
  file === ".github/pull_request_template.md";

const checks = {
  build: ["build"],
  format: ["format:check"],
  server: ["server:check", "test"],
  lua: ["lua:lint", "lua:test"],
  scripts: ["scripts:test"],
  live: ["live:unit"],
  orientation: ["orientation:lint", "orientation:test"],
  measure: ["measure:lint", "measure:test"],
  focus: ["focus:lint", "focus:test"],
};

const all = Object.keys(checks);
const readers = [
  [/^docs\/reference\.md$/, ["server"]],
  [/^docs\/installation(?:\.[^.]+)?\.md$/, ["scripts"]],
  [/^server\/tests\/fixtures\/srgb-transfer\.json$/, ["server", "lua", "measure"]],
  [/^server\/tests\/fixtures\/(copy-replies|profiles\/listed)\.json$/, ["server", "lua"]],
  [/^server\/tests\/fixtures\/icc\/.+\.icc$/, ["server", "measure"]],
  [
    /^server\/tests\/(.+\.ts|fixtures\/(codec-golden|published-tools)\.json|fixtures\/profiles\/.+\.(xmp|dcp))$/,
    ["server"],
  ],
  [/^server\/src\/install\/agent-docs\.ts$/, ["server", "lua", "scripts", "live"]],
  [/^server\/(src\/.+\.ts|scripts\/.+\.mjs)$/, ["server", "lua", "scripts"]],
  [/^plugin\/LightroomAgent\.lrplugin\/masks\/MaskWriteAdmission\.lua$/, ["server", "lua", "scripts", "live"]],
  [/^plugin\/LightroomAgent\.lrplugin\/.+\.lua$/, ["server", "lua", "scripts"]],
  [/^plugin\/spec\/.+\.(lua|json)$/, ["lua"]],
  [/^(codex\/)?skills\/lightroom-agent\/.+\.(md|yaml)$/, ["server", "scripts"]],
  [
    /^(mcpb\/(manifest\.json|icon\.png)|server\.json|mcp\.json|server\/dist\/measure-image\.wasm)$/,
    ["server", "scripts"],
  ],
  [/^(scripts\/[^/]+\.(mjs|sh)|manual-test\.mjs)$/, ["scripts"]],
  [/^tests\/e2e\/live\/(unit\/.+\.mjs|fixtures\/.+\.(jpg|heic)|manifest\.json)$/, ["live"]],
  [/^tests\/e2e\/.+\.mjs$/, ["server", "live"]],
  [/^focus-worker\/src\/.+\.rs$/, ["scripts", "focus"]],
  [/^focus-worker\/(tests\/.+\.rs|fixtures\/.+\.onnx)$/, ["focus"]],
  [/^focus-worker\/(models\/models|release-assets)\.json$/, ["server", "scripts", "focus"]],
  [/^measure-image\/(src\/.+\.rs|fixtures\/progressive\.jpg)$/, ["server", "scripts", "measure"]],
  [/^measure-image\/fixtures\/.+\.(jpg|png|json)$/, ["server", "measure"]],
  [/^measure-image\/(tests\/.+\.rs|wasi-test-runner\.mjs)$/, ["measure"]],
  [/^image-orientation\/src\/.+\.rs$/, ["server", "scripts", "orientation", "measure", "focus"]],
];

function select(files) {
  if (!files.length) return all;
  const selected = new Set();
  for (const file of files) {
    if (/(^|\/)([^/]*\.)?(config|lock|rust-toolchain|package-lock|tsconfig)(\.|\/|$)/.test(file)) return all;
    const match = readers.find(([pattern]) => pattern.test(file));
    if (!match) {
      if (isDocs(file) && /\.(md|png|jpg|yml)$/.test(file)) continue;
      return all;
    }
    for (const check of match[1]) selected.add(check);
  }
  if (selected.size) selected.add("format");
  if (selected.has("server") || selected.has("live")) selected.add("build");
  return all.filter((check) => selected.has(check));
}

const git = (...args) => execFileSync("git", args, { encoding: "utf8" });

function checkGenerated() {
  const paths = [
    "plugin/LightroomAgent.lrplugin/Contract.lua",
    "mcpb/manifest.json",
    "server.json",
    "server/src/cli/skill-content.ts",
    "server/src/focus/focus-release.ts",
    "codex/skills",
  ];
  execFileSync("git", ["--no-pager", "diff", "--exit-code", "--", ...paths], { stdio: "inherit" });
  const untracked = git("ls-files", "--others", "--exclude-standard", "--", ...paths);
  if (untracked) throw new Error(`Untracked generated files:\n${untracked}`);
}

function changedFiles(base) {
  const start = git("merge-base", "HEAD", base).trim();
  const tracked = git("diff", "--no-renames", "--name-only", "-z", start, "--");
  const added = git("ls-files", "--others", "--exclude-standard", "-z");
  return (tracked + added).split("\0").filter(Boolean);
}

const [mode, base] = process.argv.slice(2);
const stdinFiles = () =>
  fs
    .readFileSync(0, "utf8")
    .split("\n")
    .map((line) => line.trim())
    .filter(Boolean);

if (mode === "--check-generated") {
  checkGenerated();
} else if (!mode) {
  const files = stdinFiles();
  process.stdout.write(`code=${files.length === 0 || !files.every(isDocs)}\n`);
} else {
  const selection = select(mode === "--run" || base ? changedFiles(base ?? "HEAD") : stdinFiles());
  console.log(selection.join(" ") || "none");
  if (mode === "--run") {
    for (const check of selection) {
      for (const task of checks[check]) {
        execFileSync("mise", ["run", task], { stdio: "inherit" });
        if (task === "build") checkGenerated();
      }
    }
  }
}
