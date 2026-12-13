import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { DEFAULT_REQUEST_PORT, DEFAULT_RESPONSE_PORT } from "../server/src/bridge/ports.ts";
import { DEFAULT_READ_ONLY } from "../server/src/cli/settings.ts";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const VERSIONED_FILES = [
  "scripts/bump-version.mjs",
  "server/package.json",
  "server/package-lock.json",
  "server/src/version.ts",
  "server.json",
  "mcpb/manifest.json",
  "plugin.json",
  "mcp.json",
  ".claude-plugin/plugin.json",
  ".claude-plugin/marketplace.json",
  ".agents/plugins/marketplace.json",
  "codex/.codex-plugin/plugin.json",
  "codex/.mcp.json",
  "plugin/LightroomAgent.lrplugin/Info.lua",
  "focus-worker/Cargo.toml",
  "focus-worker/Cargo.lock",
];

const roots = [];
after(() => {
  for (const root of roots) fs.rmSync(root, { recursive: true, force: true });
});

function copyOfRepo() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bump-version-"));
  roots.push(root);
  for (const file of VERSIONED_FILES) {
    fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true });
    fs.copyFileSync(path.join(repoRoot, file), path.join(root, file));
  }
  return root;
}

const run = (root, ...args) =>
  spawnSync(process.execPath, [path.join(root, "scripts", "bump-version.mjs"), ...args], { encoding: "utf8" });
const readJson = (root, file) => JSON.parse(fs.readFileSync(path.join(root, file), "utf8"));
const editJson = (root, file, change) => {
  const json = readJson(root, file);
  change(json);
  fs.writeFileSync(path.join(root, file), JSON.stringify(json, null, 2) + "\n");
};

test("the repository's version sources and launch lines agree", () => {
  const result = run(copyOfRepo(), "--check");
  assert.equal(result.status, 0, result.stdout + result.stderr);
});

const crateVersionLine = /(name = "focus-worker"\r?\nversion = )"[^"]+"/;
const editCrateVersion = (root, file) => {
  const full = path.join(root, file);
  fs.writeFileSync(full, fs.readFileSync(full, "utf8").replace(crateVersionLine, '$1"9.9.9"'));
};

const drifts = [
  ["the focus worker's crate version", "focus-worker/Cargo.toml", editCrateVersion],
  ["the focus worker's locked version", "focus-worker/Cargo.lock", editCrateVersion],
  [
    "a manifest version",
    ".claude-plugin/plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.version = "9.9.9";
      }),
  ],
  [
    "the Agent Plugins manifest version",
    "plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.version = "9.9.9";
      }),
  ],
  [
    "a package version in the registry entry",
    "server.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.packages[0].version = "9.9.9";
      }),
  ],
  [
    "the root package version in the lock file",
    "server/package-lock.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.packages[""].version = "9.9.9";
      }),
  ],
  [
    "the pinned package in mcp.json",
    "mcp.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.mcpServers.lightroom.args = ["-y", "lightroom-agent@9.9.9"];
      }),
  ],
  [
    "the launch environment in the Claude Code manifest",
    ".claude-plugin/plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.mcpServers.lightroom.env = {};
      }),
  ],
  [
    "the launch command in the Claude Code manifest",
    ".claude-plugin/plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.mcpServers.lightroom.command = "node";
      }),
  ],
  [
    "a version on a marketplace entry",
    ".agents/plugins/marketplace.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.plugins[0].version = "9.9.9";
      }),
  ],
  [
    "the Agent Plugins manifest description",
    "plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.description = "stale";
      }),
  ],
  [
    "the Claude Desktop bundle description",
    "mcpb/manifest.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.description = "stale";
      }),
  ],
  [
    "the Claude marketplace description",
    ".claude-plugin/marketplace.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.description = "stale";
      }),
  ],
  [
    "the Claude marketplace entry description",
    ".claude-plugin/marketplace.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.plugins[0].description = "stale";
      }),
  ],
  [
    "the Claude Code manifest author",
    ".claude-plugin/plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.author = { name: "Someone Else" };
      }),
  ],
  [
    "the Claude Desktop bundle author",
    "mcpb/manifest.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.author = { name: "Someone Else" };
      }),
  ],
  [
    "the Codex manifest version",
    "codex/.codex-plugin/plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.version = "9.9.9";
      }),
  ],
  [
    "the Codex manifest description",
    "codex/.codex-plugin/plugin.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.description = "stale";
      }),
  ],
  [
    "the pinned package in the Codex launch",
    "codex/.mcp.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.mcpServers.lightroom.args = ["-y", "lightroom-agent@9.9.9"];
      }),
  ],
  [
    "the Codex launch environment",
    "codex/.mcp.json",
    (root, file) =>
      editJson(root, file, (json) => {
        json.mcpServers.lightroom.env = {};
      }),
  ],
];
for (const [what, file, change] of drifts) {
  test(`--check fails naming ${file} when ${what} differs`, () => {
    const root = copyOfRepo();
    change(root, file);
    const result = run(root, "--check");
    assert.equal(result.status, 1);
    assert.match(result.stderr, new RegExp(file.replaceAll(".", "\\.")));
  });
}

test("a bump writes the version, the package's description and author, and the plug-in's numeric core to every source", () => {
  const root = copyOfRepo();
  editJson(root, "server/package.json", (json) => {
    json.description = "A new description.";
    json.author = "someone-new";
  });
  const bumped = run(root, "9.8.7-rc.1");
  assert.equal(bumped.status, 0, bumped.stderr);
  assert.equal(run(root, "--check").status, 0);
  for (const file of [
    "server/package.json",
    "server.json",
    "server/package-lock.json",
    "plugin.json",
    ".claude-plugin/plugin.json",
    "mcpb/manifest.json",
    "codex/.codex-plugin/plugin.json",
  ]) {
    assert.equal(readJson(root, file).version, "9.8.7-rc.1", file);
  }
  assert.deepEqual(
    readJson(root, "server.json").packages.map((pkg) => pkg.version),
    ["9.8.7-rc.1"],
  );
  assert.equal(readJson(root, "server/package-lock.json").packages[""].version, "9.8.7-rc.1");
  for (const file of ["mcp.json", ".claude-plugin/plugin.json", "codex/.mcp.json"]) {
    assert.deepEqual(readJson(root, file).mcpServers.lightroom.args, ["-y", "lightroom-agent@9.8.7-rc.1"], file);
  }
  assert.match(
    fs.readFileSync(path.join(root, "server/src/version.ts"), "utf8"),
    /export const VERSION = "9\.8\.7-rc\.1";/,
  );
  for (const file of ["focus-worker/Cargo.toml", "focus-worker/Cargo.lock"]) {
    assert.match(
      fs.readFileSync(path.join(root, file), "utf8"),
      /name = "focus-worker"\nversion = "9\.8\.7-rc\.1"/,
      file,
    );
  }
  assert.match(
    fs.readFileSync(path.join(root, "plugin/LightroomAgent.lrplugin/Info.lua"), "utf8"),
    /VERSION = \{ major = 9, minor = 8, revision = 7, build = 0 \}/,
  );
  for (const file of [
    "plugin.json",
    ".claude-plugin/plugin.json",
    "mcpb/manifest.json",
    ".claude-plugin/marketplace.json",
    "codex/.codex-plugin/plugin.json",
  ]) {
    assert.equal(readJson(root, file).description, "A new description.", file);
  }
  assert.equal(readJson(root, ".claude-plugin/marketplace.json").plugins[0].description, "A new description.");
  for (const file of ["plugin.json", ".claude-plugin/plugin.json", "mcpb/manifest.json"]) {
    assert.deepEqual(readJson(root, file).author, { name: "someone-new" }, file);
  }
});

test("crlf_cargo_files: --check reads and a bump rewrites CRLF Cargo files, keeping their line endings", () => {
  const root = copyOfRepo();
  const cargoFiles = ["focus-worker/Cargo.toml", "focus-worker/Cargo.lock"];
  for (const file of cargoFiles) {
    const full = path.join(root, file);
    fs.writeFileSync(full, fs.readFileSync(full, "utf8").replaceAll("\r\n", "\n").replaceAll("\n", "\r\n"));
  }
  const checked = run(root, "--check");
  assert.equal(checked.status, 0, checked.stdout + checked.stderr);
  assert.equal(run(root, "9.8.7").status, 0);
  for (const file of cargoFiles) {
    const text = fs.readFileSync(path.join(root, file), "utf8");
    assert.match(text, /name = "focus-worker"\r\nversion = "9\.8\.7"\r\n/, file);
    assert.doesNotMatch(text, /[^\r]\n/, file);
  }
});

const CODEX_PASSES_ON = ["LIGHTROOM_AGENT_REQUEST_PORT", "LIGHTROOM_AGENT_RESPONSE_PORT", "LIGHTROOM_AGENT_READ_ONLY"];
for (const locale of ["", ".ja", ".ru", ".zh-TW"]) {
  const file = `docs/installation${locale}.md`;
  test(`${file} passes the Codex launch settings through TOML and the source command`, () => {
    const { env, env_vars } = readJson(repoRoot, "codex/.mcp.json").mcpServers.lightroom;
    const page = fs.readFileSync(path.join(repoRoot, file), "utf8");
    const lists = [...page.matchAll(/^env_vars\s*=\s*(\[.*\])\s*$/gm)];
    assert.deepEqual(
      lists.map((match) => JSON.parse(match[1])),
      [env_vars],
    );
    const defaults = {
      LIGHTROOM_AGENT_REQUEST_PORT: DEFAULT_REQUEST_PORT,
      LIGHTROOM_AGENT_RESPONSE_PORT: DEFAULT_RESPONSE_PORT,
      LIGHTROOM_AGENT_READ_ONLY: DEFAULT_READ_ONLY,
    };
    const command = [
      "codex mcp add lightroom",
      `--env LIGHTROOM_AGENT_TOOLSETS=${env.LIGHTROOM_AGENT_TOOLSETS}`,
      ...env_vars.map((name) => `--env ${name}=${defaults[name]}`),
      '-- node "$PWD/server/dist/index.js"',
    ];
    assert.deepEqual(page.match(/^codex mcp add lightroom .*$/gm), [command.join(" ")]);
  });
}

for (const missing of CODEX_PASSES_ON) {
  test(`codex_launch_passes_settings_on: --check reports a missing ${missing} and a bump restores it`, () => {
    const root = copyOfRepo();
    editJson(root, "codex/.mcp.json", (json) => {
      json.mcpServers.lightroom.env_vars = CODEX_PASSES_ON.filter((name) => name !== missing);
    });
    const checked = run(root, "--check");
    assert.equal(checked.status, 1);
    assert.match(checked.stderr, /codex\/\.mcp\.json/);
    assert.equal(run(root, "9.8.7").status, 0);
    const { env, env_vars } = readJson(root, "codex/.mcp.json").mcpServers.lightroom;
    assert.deepEqual(env_vars, CODEX_PASSES_ON);
    assert.deepEqual(env, { LIGHTROOM_AGENT_TOOLSETS: "all", LIGHTROOM_AGENT_SERVE_SKILL: "false" });
    assert.equal(run(root, "--check").status, 0);
  });
}

test("only_codex_names_settings_to_pass_on: the other launch lines have no env_vars", () => {
  const root = copyOfRepo();
  assert.equal(run(root, "9.8.7").status, 0);
  for (const file of ["mcp.json", ".claude-plugin/plugin.json"]) {
    assert.equal("env_vars" in readJson(root, file).mcpServers.lightroom, false, file);
  }
});

test("a level bump from a prerelease is refused", () => {
  const root = copyOfRepo();
  run(root, "9.8.7-rc.1");
  const result = run(root, "--bump=minor");
  assert.equal(result.status, 1);
  assert.match(result.stderr, /prerelease/);
});
