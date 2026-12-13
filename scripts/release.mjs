#!/usr/bin/env node
import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const NOTES_TITLE = "lightroom-agent";
const UNRELEASED = `# ${NOTES_TITLE} (unreleased)`;
const FOCUS_WORKER = path.join(repoRoot, "focus-worker");
const focusRelease = () => JSON.parse(fs.readFileSync(path.join(FOCUS_WORKER, "release-assets.json"), "utf8"));

function fail(message) {
  console.error(`[release] ${message}`);
  process.exit(1);
}

const packageVersion = () => JSON.parse(fs.readFileSync(path.join(repoRoot, "server", "package.json"), "utf8")).version;

const focusModels = () => JSON.parse(fs.readFileSync(path.join(FOCUS_WORKER, "models", "models.json"), "utf8")).models;

function info(tag) {
  const version = packageVersion();
  if (tag !== undefined && tag !== `v${version}`) fail(`tag ${tag} does not match the package version ${version}`);
  const prerelease = version.includes("-");
  process.stdout.write(
    `version=${version}\ntag=v${version}\nprerelease=${prerelease}\nnpm_tag=${prerelease ? "next" : "latest"}\n`,
  );
}

function section(lines, heading) {
  const start = lines.indexOf(heading);
  if (start === -1) return null;
  const end = lines.findIndex((line, index) => index > start && line.startsWith("# "));
  return lines
    .slice(start + 1, end === -1 ? lines.length : end)
    .join("\n")
    .trim();
}

function notes(version, allowUnreleased) {
  if (!version) fail("usage: release.mjs notes <version> [--allow-unreleased]");
  const lines = fs.readFileSync(path.join(repoRoot, "RELEASE_NOTES.md"), "utf8").replace(/\r\n/g, "\n").split("\n");
  const heading = `# ${NOTES_TITLE} ${version}`;
  let body = section(lines, heading);
  if (body === null && allowUnreleased) {
    body = section(lines, UNRELEASED);
    if (body !== null) console.error(`[release] no section "${heading}"; using "${UNRELEASED}" for a dry run`);
  }
  if (body === null) fail(`RELEASE_NOTES.md has no section "${heading}"`);
  process.stdout.write(`${body}\n`);
}

function sourceNotice({ licences }, models, source) {
  const rows = models.map(
    ({ asset, repository, file, revision, sha256 }) =>
      `| \`${asset}\` | [${repository} \`${file}\` at ${revision}](https://huggingface.co/${repository}/blob/${revision}/${file}) | \`${sha256}\` |`,
  );
  return [
    "# Focus worker and models",
    "",
    "## Worker",
    "",
    `The focus worker's own code is MIT. Its binaries statically link rawler, licensed under the GNU Lesser General Public License version 2.1 (LGPL-2.1), whose text is \`${licences.worker}\`. The worker's source, ${source}/focus-worker together with the orientation crate it depends on, ${source}/image-orientation, builds the binary again with a modified rawler.`,
    "",
    "## Models",
    "",
    `The two bird models are conversions of the synthet bird-detect and eye-pose weights, licensed under the GNU Affero General Public License version 3 (AGPL-3.0), whose text is \`${licences.models}\`. OpenCV’s YuNet face detector is MIT licensed (\`${licences.yunet}\`). The models are separate assets outside the MIT packages.`,
    "",
    `Their corresponding source is the original weights below and the conversion script, ${source}/focus-worker/models/convert.py, which reads the pins in ${source}/focus-worker/models/models.json and pins the converter.`,
    "",
    "| Model | Original weights | SHA-256 of the weights |",
    "|---|---|---|",
    ...rows,
    "",
  ].join("\n");
}

function focusMatrix() {
  process.stdout.write(`focus_platforms=${JSON.stringify(focusRelease().platforms)}\n`);
}

function requireInventory(dir, { platforms }, models) {
  const expected = [...platforms.map(({ asset }) => asset), ...models.map(({ asset }) => asset)];
  const present = fs.readdirSync(dir);
  const missing = expected.filter((name) => !present.includes(name));
  const unexpected = present.filter((name) => !expected.includes(name));
  if (missing.length > 0 || unexpected.length > 0) {
    fail(
      `the focus assets are not the expected set: missing [${missing.join(", ")}], unexpected [${unexpected.join(", ")}]`,
    );
  }
}

function requireWorkerStarts(dir, { platforms }, models) {
  const host = `${process.platform}-${process.arch}`;
  const worker = platforms.find(({ platform }) => platform === host);
  if (worker === undefined) fail(`no focus worker is built for ${host}, so none can be started here`);
  const binary = path.join(dir, worker.asset);
  fs.chmodSync(binary, 0o755);
  const started = spawnSync(
    binary,
    models.map(({ asset }) => path.join(dir, asset)),
    { input: "", encoding: "utf8", timeout: 60_000 },
  );
  const first = started.stdout?.split("\n")[0] ?? "";
  const expected = JSON.stringify({ kind: "ready", version: packageVersion() });
  if (first !== expected || started.status !== 0) {
    const ended = started.error
      ? `could not run: ${started.error.message}`
      : started.signal
        ? `ended by signal ${started.signal}`
        : `ended with exit status ${started.status}`;
    fail(
      `${worker.asset} did not start cleanly with the models: expected ${expected} and exit status 0, got ${JSON.stringify(first)} and it ${ended}` +
        `${started.stderr ? `\n${started.stderr}` : ""}`,
    );
  }
}

function focusAssets(dir, source) {
  if (!dir || !source) fail("usage: release.mjs focus-assets <dir> <source-url>");
  const release = focusRelease();
  const models = focusModels();
  requireInventory(dir, release, models);
  requireWorkerStarts(dir, release, models);
  fs.copyFileSync(path.join(FOCUS_WORKER, "models", "LICENSE-AGPL-3.0.txt"), path.join(dir, release.licences.models));
  fs.copyFileSync(path.join(FOCUS_WORKER, "LICENSE-LGPL-2.1.txt"), path.join(dir, release.licences.worker));
  fs.copyFileSync(path.join(FOCUS_WORKER, "models", "LICENSE-YuNet-MIT.txt"), path.join(dir, release.licences.yunet));
  fs.writeFileSync(path.join(dir, release.source), sourceNotice(release, models, source));
  const sums = fs
    .readdirSync(dir)
    .filter((name) => name !== release.checksums)
    .sort()
    .map(
      (name) =>
        `${createHash("sha256")
          .update(fs.readFileSync(path.join(dir, name)))
          .digest("hex")}  ${name}\n`,
    );
  fs.writeFileSync(path.join(dir, release.checksums), sums.join(""));
}

function entriesOf(archive) {
  const [command, args] = archive.endsWith(".tgz") ? ["tar", ["-tzf", archive]] : ["unzip", ["-Z1", archive]];
  return execFileSync(command, args, { encoding: "utf8" })
    .split("\n")
    .filter((entry) => entry !== "" && !entry.endsWith("/"));
}

const agentDocs = async () =>
  (await import(pathToFileURL(path.join(repoRoot, "server", "dist", "install", "agent-docs.js")).href)).AGENT_DOCS;

async function checkPackages(archives) {
  if (archives.length === 0) fail("usage: release.mjs check-packages <archive>...");
  const docs = new Set(await agentDocs());
  const focusFiles = new Set([
    ...focusRelease().platforms.flatMap(({ binary, asset }) => [binary, asset]),
    ...focusModels().flatMap(({ asset, file }) => [asset, file]),
  ]);
  const carried = archives.flatMap((archive) =>
    entriesOf(archive)
      .filter((entry) => {
        const name = path.posix.basename(entry);
        const inPlugin = `/${entry}`.includes("/LightroomAgent.lrplugin/");
        return name.endsWith(".onnx") || focusFiles.has(name) || (inPlugin && docs.has(name));
      })
      .map((entry) => `${path.basename(archive)}: ${entry}`),
  );
  if (carried.length > 0)
    fail(`a package carries the focus worker, a model or an agent instruction file:\n${carried.join("\n")}`);
}

async function pluginZip(archive) {
  if (archive === undefined) fail("usage: release.mjs plugin-zip <archive>");
  const excludes = (await agentDocs()).flatMap((name) => ["-x", `*/${name}`]);
  const destination = path.resolve(archive);
  const fresh = `${destination}.${process.pid}.tmp`;
  fs.rmSync(fresh, { force: true });
  try {
    execFileSync("zip", ["-r", "-X", "-q", fresh, "LightroomAgent.lrplugin", ...excludes], {
      cwd: path.join(repoRoot, "plugin"),
      stdio: "inherit",
    });
    fs.renameSync(fresh, destination);
  } finally {
    fs.rmSync(fresh, { force: true });
  }
}

const [command, ...rest] = process.argv.slice(2);
const option = (name) => {
  const at = rest.indexOf(name);
  return at === -1 ? undefined : rest[at + 1];
};

if (command === "info") info(option("--tag"));
else if (command === "notes")
  notes(
    rest.find((arg) => !arg.startsWith("--")),
    rest.includes("--allow-unreleased"),
  );
else if (command === "focus-matrix") focusMatrix();
else if (command === "focus-assets") focusAssets(rest[0], rest[1]);
else if (command === "check-packages") await checkPackages(rest);
else if (command === "plugin-zip") await pluginZip(rest[0]);
else
  fail(
    "usage: release.mjs info [--tag <tag>] | notes <version> [--allow-unreleased] | focus-matrix | focus-assets <dir> <source-url> | check-packages <archive>... | plugin-zip <archive>",
  );
