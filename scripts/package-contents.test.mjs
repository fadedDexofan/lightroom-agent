import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EDITED_LUA = "shared/PathForms.lua";
const EDIT = `\n-- packed edit ${process.pid}\n`;
const STALE_DIST = path.join("dist", "tools", "retired-module.js");
const AGENT_DOCS = ["CLAUDE.md", "AGENTS.md", "masks/CLAUDE.md", "masks/AGENTS.md"];
const isAgentDoc = (entry) => /(^|\/)(CLAUDE|AGENTS)\.md$/.test(entry);

const root = fs.mkdtempSync(path.join(os.tmpdir(), "package-contents-"));
const copy = path.join(root, "repo");
const unpacked = path.join(root, "unpacked");
let packed;

const cargoTarget = path.join(root, "cargo-target");
const npm = (cwd, ...args) =>
  execFileSync(process.platform === "win32" ? "npm.cmd" : "npm", args, {
    cwd,
    encoding: "utf8",
    shell: process.platform === "win32",
    env: { ...process.env, CARGO_TARGET_DIR: cargoTarget },
  });

before(() => {
  const tracked = execFileSync("git", ["ls-files", "-z"], { cwd: repoRoot, encoding: "utf8" })
    .split("\0")
    .filter(Boolean);
  for (const file of tracked) {
    const source = path.join(repoRoot, file);
    if (!fs.lstatSync(source, { throwIfNoEntry: false })?.isFile()) continue;
    fs.mkdirSync(path.dirname(path.join(copy, file)), { recursive: true });
    fs.copyFileSync(source, path.join(copy, file));
  }
  fs.symlinkSync(path.join(repoRoot, "server", "node_modules"), path.join(copy, "server", "node_modules"), "junction");
  fs.appendFileSync(path.join(copy, "plugin", "LightroomAgent.lrplugin", EDITED_LUA), EDIT);
  for (const doc of AGENT_DOCS) {
    const target = path.join(copy, "plugin", "LightroomAgent.lrplugin", doc);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    if (doc.endsWith("AGENTS.md")) fs.symlinkSync("CLAUDE.md", target);
    else fs.writeFileSync(target, "# agent notes\n");
  }
  fs.mkdirSync(path.dirname(path.join(copy, "server", STALE_DIST)), { recursive: true });
  fs.writeFileSync(path.join(copy, "server", STALE_DIST), "export const retired = true;\n");
  [packed] = JSON.parse(npm(path.join(copy, "server"), "pack", "--json", "--pack-destination", root));
  fs.mkdirSync(unpacked);
  execFileSync("tar", ["-xzf", path.join(root, packed.filename), "-C", unpacked]);
});

after(() => {
  fs.rmSync(root, { recursive: true, force: true });
});

test("the npm package carries the Lightroom plug-in and the bundled skill, declares the skill for pi, leaves out the agent instruction files, and leaves no staged copy behind", () => {
  const files = new Set(packed.files.map((entry) => entry.path));
  const skill = path.join(copy, "skills", "lightroom-agent");
  const skillFiles = fs
    .readdirSync(skill, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) =>
      path.posix.join(
        "skills/lightroom-agent",
        path.relative(skill, path.join(entry.parentPath, entry.name)).split(path.sep).join("/"),
      ),
    );

  assert.ok(files.has("LightroomAgent.lrplugin/Info.lua"));
  assert.deepEqual([...files].filter(isAgentDoc), []);
  assert.ok(files.has("dist/plugin-build.json"));
  assert.ok(files.has("dist/measure-image.wasm"));
  assert.ok(files.has("dist/measure-image-licenses.txt"));
  assert.ok(files.has("dist/measure-image-rust-library.html"));
  assert.ok(files.has("dist/measure-image-wasi-libc.txt"));
  for (const file of skillFiles) assert.ok(files.has(file), `${file} is not in the package`);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(unpacked, "package", "package.json"), "utf8")).pi, {
    skills: ["./skills"],
  });
  for (const staged of ["LightroomAgent.lrplugin", "skills"]) {
    assert.equal(fs.existsSync(path.join(copy, "server", staged)), false, `server/${staged} is left behind`);
  }
});

test("a build over an older dist leaves the runtime files a clean build makes", () => {
  const server = path.join(copy, "server");
  const scripts = (folder, extension) =>
    fs
      .readdirSync(path.join(server, folder), { recursive: true })
      .filter((file) => file.endsWith(extension) && !file.endsWith(".d.ts"))
      .map((file) => file.slice(0, -extension.length).split(path.sep).join("/"))
      .sort();

  assert.deepEqual(scripts("dist", ".js"), scripts("src", ".ts"));
  assert.equal(
    packed.files.some((entry) => entry.path === STALE_DIST.split(path.sep).join("/")),
    false,
  );
});

test("the packed server decodes and encodes JPEGs with the codec it carries, not jpeg-js", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(unpacked, "package", "package.json"), "utf8"));

  assert.equal(manifest.dependencies["jpeg-js"], undefined);
  assert.equal(manifest.optionalDependencies?.["jpeg-js"], undefined);
  assert.equal(manifest.peerDependencies?.["jpeg-js"], undefined);
});

test("the packed plug-in is the checkout's Lua with a contract and a build record rendered from it", async () => {
  const bundle = path.join(unpacked, "package", "LightroomAgent.lrplugin");
  const { expectedIdentity } = await import(
    pathToFileURL(path.join(copy, "server", "dist", "bridge", "contract-lua.js")).href
  );
  const build = /\n    BUILD = "([0-9a-f]{16})",\n/.exec(
    fs.readFileSync(path.join(bundle, "Contract.lua"), "utf8"),
  )?.[1];
  const record = JSON.parse(fs.readFileSync(path.join(unpacked, "package", "dist", "plugin-build.json"), "utf8"));

  assert.ok(fs.readFileSync(path.join(bundle, EDITED_LUA), "utf8").endsWith(EDIT));
  assert.equal(build, expectedIdentity(bundle).build);
  assert.deepEqual(record, { build });
});

test("the packed decoder's licence notices name every crate compiled into it, with their texts", () => {
  const notices = fs.readFileSync(path.join(unpacked, "package", "dist", "measure-image-licenses.txt"), "utf8");

  for (const crate of ["jpeg-decoder 0.3.2", "jpeg-encoder 0.7.1", "miniz_oxide", "serde_json", "md-5", "num-traits"]) {
    assert.match(notices, new RegExp(`^${crate.replace(".", "\\.")}`, "m"), crate);
  }
  assert.doesNotMatch(notices, /^serde_derive /m);
  assert.match(notices, /^Rust standard library 1\.100\.1: Apache-2\.0 OR MIT; .* measure-image-rust-library\.html/m);
  assert.doesNotMatch(notices, /<year> <copyright holders>/);
  assert.match(notices, /Permission is hereby granted, free of charge/);
  assert.match(notices, /Apache License\s+Version 2\.0/);
  assert.match(notices, /^jpeg-encoder 0\.7\.1: \(MIT OR Apache-2\.0\) AND IJG$/m);
  assert.match(notices, /^image-orientation 0\.0\.0: MIT$/m);
  assert.match(notices, /^---- .*image-orientation 0\.0\.0 LICENSE.* ----$/m);
  assert.match(notices, /Independent JPEG Group/);
  const library = fs.readFileSync(path.join(unpacked, "package", "dist", "measure-image-rust-library.html"), "utf8");
  assert.match(library, /Copyright notices for The Rust Standard Library/);
  assert.match(library, /<b>Copyright:<\/b> The Rust Project Developers/);
  assert.match(library, /hashbrown-/);
  assert.match(notices, /^wasi-libc, .* measure-image-wasi-libc\.txt$/m);
  const wasiLibc = fs.readFileSync(path.join(unpacked, "package", "dist", "measure-image-wasi-libc.txt"), "utf8");
  assert.match(wasiLibc, /^Source: https:\/\/github\.com\/WebAssembly\/wasi-libc\/tree\/wasi-sdk-34$/m);
  for (const part of [
    "LICENSE-APACHE-LLVM",
    "libc-top-half/musl/COPYRIGHT",
    "libc-bottom-half/cloudlibc/LICENSE",
    "fts/musl-fts/COPYING",
  ]) {
    assert.match(wasiLibc, new RegExp(`^---- ${part} ----$`, "m"), part);
  }
  assert.match(wasiLibc, /Copyright © 2005-2020 Rich Felker/);
  assert.match(wasiLibc, /released to the public domain/);
});

test("the packed server measures a reference image with the decoder it carries", async () => {
  const pkg = path.join(unpacked, "package");
  fs.symlinkSync(path.join(repoRoot, "server", "node_modules"), path.join(pkg, "node_modules"), "junction");
  const { measureImage } = await import(pathToFileURL(path.join(pkg, "dist", "catalog", "measure-image.js")).href);

  const reply = await measureImage({ path: path.join(copy, "measure-image", "fixtures", "progressive.jpg") });

  assert.equal(reply.error, undefined);
  assert.deepEqual([reply.result.data.width, reply.result.data.height], [1088, 816]);
});

test("packages_carry_no_focus_assets: the npm package, the plug-in zip and the .mcpb carry no focus worker binary or model, and the plug-in zip, rebuilt over an older one, and check-packages refuse an agent instruction file in the plug-in", () => {
  const workflow = fs.readFileSync(path.join(repoRoot, ".github", "workflows", "release.yml"), "utf8");
  assert.match(
    workflow,
    /^ +run: node scripts\/release\.mjs plugin-zip "build\/LightroomAgent\.lrplugin-\$VERSION\.zip"$/m,
  );
  assert.match(
    workflow,
    /^ +run: node scripts\/release\.mjs check-packages "build\/lightroom-agent-\$VERSION\.tgz" "build\/LightroomAgent\.lrplugin-\$VERSION\.zip" "build\/lightroom-agent-\$VERSION\.mcpb"$/m,
  );
  const check = (...archives) =>
    spawnSync(process.execPath, [path.join(copy, "scripts", "release.mjs"), "check-packages", ...archives], {
      encoding: "utf8",
    });
  const pluginZip = path.join(root, "LightroomAgent.lrplugin.zip");
  const stale = path.join(root, "stale");
  fs.mkdirSync(path.join(stale, "LightroomAgent.lrplugin"), { recursive: true });
  fs.writeFileSync(path.join(stale, "LightroomAgent.lrplugin", "CLAUDE.md"), "stale");
  execFileSync("zip", ["-r", "-X", "-q", pluginZip, "LightroomAgent.lrplugin"], { cwd: stale });
  const zipped = spawnSync(process.execPath, [path.join(copy, "scripts", "release.mjs"), "plugin-zip", pluginZip], {
    encoding: "utf8",
  });
  assert.equal(zipped.status, 0, zipped.stderr);
  const zipEntries = execFileSync("unzip", ["-Z1", pluginZip], { encoding: "utf8" }).split("\n");
  assert.ok(zipEntries.includes("LightroomAgent.lrplugin/Info.lua"));
  assert.ok(zipEntries.includes(`LightroomAgent.lrplugin/${EDITED_LUA}`));
  assert.deepEqual(zipEntries.filter(isAgentDoc), []);
  const tarball = path.join(root, packed.filename);
  const clean = check(tarball, pluginZip);
  assert.equal(clean.status, 0, clean.stderr);

  const leaky = path.join(root, "leaky");
  for (const file of [
    "LightroomAgent.lrplugin/Info.lua",
    "models/eye_pose_v0_dyn.onnx",
    "bin/focus-worker-win32-x64.exe",
    "LightroomAgent.lrplugin/models/bird_detect_v1.pt",
    "LightroomAgent.lrplugin/masks/CLAUDE.md",
    "LightroomAgent.lrplugin/AGENTS.md",
    "server/CLAUDE.md",
  ]) {
    fs.mkdirSync(path.dirname(path.join(leaky, file)), { recursive: true });
    fs.writeFileSync(path.join(leaky, file), file);
  }
  const leakyBundle = path.join(root, "leaky.mcpb");
  execFileSync("zip", ["-r", "-X", "-q", leakyBundle, "."], { cwd: leaky });
  const refused = check(tarball, leakyBundle);
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, /^leaky\.mcpb: models\/eye_pose_v0_dyn\.onnx$/m);
  assert.match(refused.stderr, /^leaky\.mcpb: bin\/focus-worker-win32-x64\.exe$/m);
  assert.match(refused.stderr, /^leaky\.mcpb: LightroomAgent\.lrplugin\/models\/bird_detect_v1\.pt$/m);
  assert.match(refused.stderr, /^leaky\.mcpb: LightroomAgent\.lrplugin\/masks\/CLAUDE\.md$/m);
  assert.match(refused.stderr, /^leaky\.mcpb: LightroomAgent\.lrplugin\/AGENTS\.md$/m);
  assert.doesNotMatch(refused.stderr, /Info\.lua|\.tgz:|server\/CLAUDE\.md/);
});
