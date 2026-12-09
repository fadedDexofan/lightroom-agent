#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { execSync, spawnSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(here, "..");
const stage = path.join(repoRoot, "build", "mcpb-stage");
const outDir = path.join(repoRoot, "build");
const outFile = path.join(outDir, "lightroom-agent.mcpb");

const log = (m) => console.log(`[build-mcpb] ${m}`);

function run(cmd, cwd) {
  log(`$ ${cmd} (cwd=${path.relative(repoRoot, cwd)})`);
  execSync(cmd, { cwd, stdio: "inherit" });
}

log("cleaning previous stage");
fs.rmSync(stage, { recursive: true, force: true });
fs.mkdirSync(stage, { recursive: true });
fs.mkdirSync(outDir, { recursive: true });

log("staging server runtime");
const srcServer = path.join(repoRoot, "server");
const dstServer = path.join(stage, "server");
fs.cpSync(path.join(srcServer, "dist"), path.join(dstServer, "dist"), { recursive: true });
fs.copyFileSync(path.join(srcServer, "package.json"), path.join(dstServer, "package.json"));
fs.copyFileSync(path.join(srcServer, "package-lock.json"), path.join(dstServer, "package-lock.json"));

log("installing production node_modules into stage");
run("npm ci --omit=dev --ignore-scripts", dstServer);

log("staging Lightroom plugin");
const { AGENT_DOCS } = await import(pathToFileURL(path.join(srcServer, "dist", "install", "agent-docs.js")).href);
fs.cpSync(path.join(repoRoot, "plugin", "LightroomAgent.lrplugin"), path.join(stage, "LightroomAgent.lrplugin"), {
  recursive: true,
  filter: (source) => !AGENT_DOCS.includes(path.basename(source)),
});

log("copying manifest");
fs.copyFileSync(path.join(repoRoot, "mcpb", "manifest.json"), path.join(stage, "manifest.json"));
fs.copyFileSync(path.join(repoRoot, "mcpb", "icon.png"), path.join(stage, "icon.png"));

const MCPB_CLI = "@anthropic-ai/mcpb@2.1.2";
for (const args of [
  ["validate", stage],
  ["pack", stage, outFile],
]) {
  log(`${args[0]} via ${MCPB_CLI}`);
  const result = spawnSync("npx", ["--yes", MCPB_CLI, ...args], {
    stdio: "inherit",
    cwd: repoRoot,
    shell: process.platform === "win32",
  });
  if (result.status !== 0) {
    process.exit(result.status ?? 1);
  }
}

const stat = fs.statSync(outFile);
log(`wrote ${path.relative(repoRoot, outFile)} (${(stat.size / 1024).toFixed(1)} KB)`);
