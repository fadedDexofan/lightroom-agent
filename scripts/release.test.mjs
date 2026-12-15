import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");

const trees = [];
after(() => {
  for (const root of trees) fs.rmSync(root, { recursive: true, force: true });
});

function tree({ version, notes }) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "release-"));
  trees.push(root);
  fs.mkdirSync(path.join(root, "scripts"));
  fs.mkdirSync(path.join(root, "server"));
  fs.copyFileSync(path.join(repoRoot, "scripts", "release.mjs"), path.join(root, "scripts", "release.mjs"));
  fs.writeFileSync(path.join(root, "server", "package.json"), JSON.stringify({ name: "lightroom-agent", version }));
  fs.writeFileSync(path.join(root, "RELEASE_NOTES.md"), notes);
  return root;
}

const run = (root, ...args) =>
  spawnSync(process.execPath, [path.join(root, "scripts", "release.mjs"), ...args], { encoding: "utf8" });

const NOTES = [
  "# lightroom-agent 0.2.0",
  "",
  "- Later change.",
  "",
  "# lightroom-agent 0.1.0",
  "",
  "- First release.",
  "  Details on a second line.",
  "",
  "# Upstream history",
  "",
  "- Not ours.",
  "",
].join("\n");

test("info names the version, whether it is a prerelease and its npm dist-tag", () => {
  assert.equal(
    run(tree({ version: "0.1.0", notes: NOTES }), "info").stdout,
    "version=0.1.0\ntag=v0.1.0\nprerelease=false\nnpm_tag=latest\n",
  );
  assert.equal(
    run(tree({ version: "0.1.0-rc.1", notes: NOTES }), "info").stdout,
    "version=0.1.0-rc.1\ntag=v0.1.0-rc.1\nprerelease=true\nnpm_tag=next\n",
  );
});

test("info refuses a tag that is not v and the package version", () => {
  const root = tree({ version: "0.1.0", notes: NOTES });
  assert.equal(run(root, "info", "--tag", "v0.1.0").status, 0);
  const mismatched = run(root, "info", "--tag", "v0.1.1");
  assert.equal(mismatched.status, 1);
  assert.match(mismatched.stderr, /tag v0\.1\.1 does not match the package version 0\.1\.0/);
  assert.equal(run(root, "info", "--tag", "0.1.0").status, 1);
});

test("notes prints the version's section without its heading", () => {
  const notes = run(tree({ version: "0.1.0", notes: NOTES }), "notes", "0.1.0");
  assert.equal(notes.status, 0, notes.stderr);
  assert.equal(notes.stdout, "- First release.\n  Details on a second line.\n");
});

test("notes refuses a version without a section, and falls back to the unreleased one only when allowed", () => {
  const root = tree({ version: "0.3.0", notes: `# lightroom-agent (unreleased)\n\n- Pending.\n\n${NOTES}` });
  const missing = run(root, "notes", "0.3.0");
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /no section "# lightroom-agent 0\.3\.0"/);
  const fallback = run(root, "notes", "0.3.0", "--allow-unreleased");
  assert.equal(fallback.status, 0);
  assert.equal(fallback.stdout, "- Pending.\n");
  assert.match(fallback.stderr, /# lightroom-agent \(unreleased\)/);
});

const jobOf = (workflow, job) => {
  const start = workflow.indexOf(`\n  ${job}:\n`);
  assert.notEqual(start, -1, `job ${job} is missing`);
  const rest = workflow.slice(start + job.length + 5);
  const end = rest.search(/^ {2}[a-z-]+:$/m);
  return end === -1 ? rest : rest.slice(0, end);
};

const FOCUS_WORKERS = ["focus-worker-darwin-arm64", "focus-worker-win32-x64.exe"];
const FOCUS_MODELS = ["bird_detect_v1_dyn.onnx", "eye_pose_v0_dyn.onnx", "yunet_2023mar_dyn.onnx"];
const HOST_WORKER = { "darwin-arm64": "focus-worker-darwin-arm64" }[`${process.platform}-${process.arch}`];

const NO_RUNNABLE_WORKER = HOST_WORKER === undefined && "no shell-script worker fixture runs on this host";

function focusTree({ ready = '{"kind":"ready","version":"0.4.0"}', exit = 0, leaveOut = [] } = {}) {
  const root = tree({ version: "0.4.0", notes: NOTES });
  const worker = path.join(repoRoot, "focus-worker");
  fs.cpSync(path.join(worker, "models"), path.join(root, "focus-worker", "models"), { recursive: true });
  for (const name of fs
    .readdirSync(worker)
    .filter((entry) => entry.startsWith("LICENSE") || entry === "release-assets.json")) {
    fs.copyFileSync(path.join(worker, name), path.join(root, "focus-worker", name));
  }
  const assetsDir = path.join(root, "build", "focus");
  fs.mkdirSync(assetsDir, { recursive: true });
  for (const name of [...FOCUS_WORKERS, ...FOCUS_MODELS].filter((entry) => !leaveOut.includes(entry))) {
    const content = name === HOST_WORKER ? `#!/bin/sh\nprintf '%s\\n' '${ready}'\nexit ${exit}\n` : `built ${name}`;
    fs.writeFileSync(path.join(assetsDir, name), content);
  }
  return { root, assetsDir };
}

test("focus_assets_are_attached_separately: the release attaches the worker binaries, the models, their licences and sources, and checksums as their own assets", () => {
  const workflow = fs.readFileSync(path.join(repoRoot, ".github", "workflows", "release.yml"), "utf8");
  const release = jobOf(workflow, "github-release");
  assert.match(release, /^ {4}needs: \[verify, approved, focus-assets\]$/m);
  assert.match(release, /name: focus-assets\n {10}path: focus\n/);
  assert.match(release, /"LightroomAgent\.lrplugin-\$VERSION\.zip" "lightroom-agent-\$VERSION\.mcpb" focus\/\*$/m);
  assert.match(jobOf(workflow, "npm"), /^ {4}needs: \[verify, build, focus-assets\]$/m);
  const assets = jobOf(workflow, "focus-assets");
  assert.match(assets, /^ {4}needs: \[focus-worker, focus-models\]$/m);
  assert.match(assets, /^ {4}runs-on: macos-15$/m);
  assert.match(assets, /pattern: focus-worker-\*\n {10}path: build\/focus\n {10}merge-multiple: true\n/);
  assert.match(assets, /name: \$\{\{ env\.MODELS_ARTIFACT \}\}\n {10}path: build\/focus\n/);
  assert.doesNotMatch(assets, /pattern: focus-\*/);
  assert.match(assets, /node scripts\/release\.mjs focus-assets build\/focus "/);
  assert.match(jobOf(workflow, "verify"), /run: node scripts\/release\.mjs focus-matrix >> "\$GITHUB_OUTPUT"$/m);
  const worker = jobOf(workflow, "focus-worker");
  assert.match(worker, /^ {8}include: \$\{\{ fromJSON\(needs\.verify\.outputs\.focus_platforms\) \}\}$/m);
  assert.match(worker, /cargo build --release --locked/);
  assert.match(worker, /"build\/focus\/\$\{\{ matrix\.asset \}\}"/);
});

test(
  "focus_assets_carry_their_licences_and_checksums: on a host with a runnable worker, the assets get their licences, sources and checksums",
  { skip: NO_RUNNABLE_WORKER },
  () => {
    const { root, assetsDir } = focusTree();
    const result = run(root, "focus-assets", assetsDir, "https://github.com/owner/repo/blob/abc123");
    assert.equal(result.status, 0, result.stderr);

    const attached = fs.readdirSync(assetsDir).sort();
    assert.deepEqual(
      attached,
      [
        ...FOCUS_MODELS,
        ...FOCUS_WORKERS,
        "focus-SHA256SUMS",
        "focus-SOURCE.md",
        "focus-models-LICENSE-AGPL-3.0.txt",
        "focus-worker-LICENSE-LGPL-2.1.txt",
        "focus-yunet-LICENSE-MIT.txt",
      ].sort(),
    );
    const agpl = fs.readFileSync(path.join(assetsDir, "focus-models-LICENSE-AGPL-3.0.txt"), "utf8");
    assert.match(agpl, /^ +GNU AFFERO GENERAL PUBLIC LICENSE\n +Version 3, 19 November 2007\n/);
    const lgpl = fs.readFileSync(path.join(assetsDir, "focus-worker-LICENSE-LGPL-2.1.txt"), "utf8");
    assert.match(lgpl, /^ *GNU LESSER GENERAL PUBLIC LICENSE\n +Version 2\.1, February 1999\n/);
    const source = fs.readFileSync(path.join(assetsDir, "focus-SOURCE.md"), "utf8");
    assert.match(source, /AGPL-3\.0/);
    assert.match(source, /`focus-models-LICENSE-AGPL-3\.0\.txt`/);
    assert.match(source, /YuNet.*MIT.*focus-yunet-LICENSE-MIT/);
    assert.match(
      fs.readFileSync(path.join(assetsDir, "focus-yunet-LICENSE-MIT.txt"), "utf8"),
      /Copyright \(c\) 2020 Shiqi Yu/,
    );
    assert.match(source, /rawler/);
    assert.match(source, /LGPL-2\.1/);
    assert.match(source, /`focus-worker-LICENSE-LGPL-2\.1\.txt`/);
    assert.doesNotMatch(source, /focus worker (is|are) MIT/);
    for (const link of [
      "https://huggingface.co/synthet/bird-detect-v0/blob/9658a46dcb8490a951b1d92ba27fb4ace7d5c857/bird_detect_v1.pt",
      "https://huggingface.co/synthet/eye-pose-v0/blob/3025db2b961e2e0c611bcb7d13f179a5d5d085f2/eye_pose_v0.pt",
      "https://huggingface.co/opencv/face_detection_yunet/blob/3cc26e7f1014a5ee5d74a42acee58bafc9d0a310/face_detection_yunet_2023mar.onnx",
      "https://github.com/owner/repo/blob/abc123/focus-worker/models/convert.py",
      "https://github.com/owner/repo/blob/abc123/focus-worker",
      "https://github.com/owner/repo/blob/abc123/image-orientation",
    ]) {
      assert.ok(source.includes(link), `${link} is not in the source notice`);
    }
    const sha256 = (name) =>
      createHash("sha256")
        .update(fs.readFileSync(path.join(assetsDir, name)))
        .digest("hex");
    assert.deepEqual(
      fs.readFileSync(path.join(assetsDir, "focus-SHA256SUMS"), "utf8").trimEnd().split("\n"),
      attached.filter((name) => name !== "focus-SHA256SUMS").map((name) => `${sha256(name)}  ${name}`),
    );
  },
);

const refusals = (cases) => {
  for (const [label, options, expected] of cases) {
    const { root, assetsDir } = focusTree(options);
    const before = fs.readdirSync(assetsDir).sort();
    const result = run(root, "focus-assets", assetsDir, "https://github.com/owner/repo/blob/abc123");
    assert.equal(result.status, 1, `${label}: ${result.stderr}`);
    assert.match(result.stderr, expected, label);
    assert.deepEqual(fs.readdirSync(assetsDir).sort(), before, `${label}: metadata was written`);
  }
};

test("focus_assets_refuse_an_incomplete_set: a missing worker or model attaches nothing", () => {
  refusals([
    ["missing macOS worker", { leaveOut: ["focus-worker-darwin-arm64"] }, /focus-worker-darwin-arm64/],
    ["missing Windows worker", { leaveOut: ["focus-worker-win32-x64.exe"] }, /focus-worker-win32-x64\.exe/],
    ["missing model", { leaveOut: ["eye_pose_v0_dyn.onnx"] }, /eye_pose_v0_dyn\.onnx/],
  ]);
});

test(
  "focus_assets_refuse_a_worker_that_fails: a worker that does not start, reports another version or exits with an error attaches nothing",
  { skip: NO_RUNNABLE_WORKER },
  () => {
    refusals([
      [
        "worker that does not start",
        { ready: '{"kind":"startup_failed","version":"0.4.0","message":"bad model"}' },
        /startup_failed/,
      ],
      ["worker of another version", { ready: '{"kind":"ready","version":"0.3.9"}' }, /0\.3\.9/],
      ["worker that exits with an error after its ready line", { exit: 27 }, /exit status 27/],
    ]);
  },
);

test("focus_models_are_converted_only_for_a_release: pull requests stand in the fixture models and download no weights", () => {
  const workflow = fs.readFileSync(path.join(repoRoot, ".github", "workflows", "release.yml"), "utf8");
  const models = jobOf(workflow, "focus-models");
  const steps = models.split(/\n(?= {6}- )/).slice(1);
  const step = (pattern) => {
    const found = steps.filter((text) => pattern.test(text));
    assert.equal(found.length, 1, `${pattern} names ${found.length} steps`);
    return found[0];
  };
  for (const pattern of [/astral-sh\/setup-uv@/, /uv run --script focus-worker\/models\/convert\.py build\/focus$/m]) {
    assert.match(step(pattern), /^ {8}if: github\.event_name != 'pull_request'$/m);
  }
  const standIn = step(/focus-worker\/fixtures\/constant-detector\.onnx/);
  assert.match(standIn, /^ {8}if: github\.event_name == 'pull_request'$/m);
  assert.match(standIn, /focus-worker\/fixtures\/constant-keypoints\.onnx/);
  assert.match(standIn, /focus-worker\/fixtures\/constant-faces\.onnx/);
  assert.match(standIn, /focus-worker\/models\/models\.json/);
  assert.match(
    models,
    /^ {4}runs-on: \$\{\{ github\.event_name == 'pull_request' && 'ubuntu-latest' \|\| 'macos-15' \}\}$/m,
  );
  assert.match(
    workflow,
    /^ {2}MODELS_ARTIFACT: \$\{\{ github\.event_name == 'pull_request' && 'focus-fixture-models' \|\| 'focus-models' \}\}$/m,
  );
  assert.match(step(/actions\/upload-artifact@/), /^ {10}name: \$\{\{ env\.MODELS_ARTIFACT \}\}$/m);
  const assetsUpload = jobOf(workflow, "focus-assets")
    .split(/\n(?= {6}- )/)
    .filter((text) => /actions\/upload-artifact@/.test(text));
  assert.equal(assetsUpload.length, 1);
  assert.match(assetsUpload[0], /^ {8}if: github\.event_name != 'pull_request'$/m);
});

test("converted_models_reject_non_finite_samples: the parity check rejects a NaN or infinite sample, also beside a finite mismatch", () => {
  const cases = {
    equal: [
      [0.5, 600],
      [0.5, 600],
    ],
    "absolute below magnitude 1": [
      [5e-5, 1],
      [0, 1],
    ],
    "absolute beyond tolerance": [
      [2e-4, 1],
      [0, 1],
    ],
    "relative above magnitude 1": [
      [600.03, 1],
      [600, 1],
    ],
    "relative beyond tolerance": [
      [600.12, 1],
      [600, 1],
    ],
    "NaN beside a finite mismatch": [
      [Number.NaN, 101],
      [1, 1],
    ],
    "finite mismatch before a NaN": [
      [101, Number.NaN],
      [1, 1],
    ],
    infinite: [
      [Number.POSITIVE_INFINITY, 1],
      [1, 1],
    ],
    "different lengths": [
      [1, 1, 1],
      [1, 1],
    ],
  };
  const script = [
    "import json, math, sys",
    "sys.path.insert(0, sys.argv[1])",
    "from parity import mismatch",
    "cases = json.loads(sys.argv[2], parse_constant=float)",
    "def judged(pair):",
    "    try:",
    "        return mismatch(*pair) is not None",
    "    except ValueError:",
    "        return 'refused'",
    "print(json.dumps({name: judged(pair) for name, pair in cases.items()}))",
  ].join("\n");
  const encoded = JSON.stringify(cases, (_, value) =>
    Number.isNaN(value) ? "NaN" : value === Number.POSITIVE_INFINITY ? "Infinity" : value,
  ).replace(/"(NaN|Infinity)"/g, "$1");
  const result = spawnSync("python3", ["-I", "-c", script, path.join(repoRoot, "focus-worker", "models"), encoded], {
    encoding: "utf8",
  });
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout), {
    equal: false,
    "absolute below magnitude 1": false,
    "absolute beyond tolerance": true,
    "relative above magnitude 1": false,
    "relative beyond tolerance": true,
    "NaN beside a finite mismatch": true,
    "finite mismatch before a NaN": true,
    infinite: true,
    "different lengths": "refused",
  });
});
