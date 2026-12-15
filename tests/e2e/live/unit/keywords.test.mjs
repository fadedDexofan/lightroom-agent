import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { checkKeywords } from "../lib/keywords.mjs";
import { LIGHTROOM_PROCESS_NAME, LIVE_DIR, THROWAWAY_MARKER_FILE } from "../lib/paths.mjs";
import { createReport } from "../lib/proof.mjs";
import { fakeServerBin } from "./fake-server.mjs";

test("direct invocation records removal evidence without import.meta.main", (t) => {
  const { root, bin } = fakeServerBin(t, {
    ps: `#!/bin/sh\necho "4242 /Applications/X.app/Contents/MacOS/${LIGHTROOM_PROCESS_NAME}"\n`,
    lsof: '#!/bin/sh\necho "n$HOME/Throwaway.lrcat"\n',
  });
  fs.writeFileSync(path.join(root, THROWAWAY_MARKER_FILE), JSON.stringify({ fixtures: { wide_plain: { id: "7" } } }));
  fs.symlinkSync(path.join(LIVE_DIR, "lib"), path.join(root, "lib"), "dir");
  const script = path.join(root, "keywords.mjs");
  const source = fs.readFileSync(path.join(LIVE_DIR, "keywords.mjs"), "utf8");
  fs.writeFileSync(script, "delete import.meta.main;\n" + source.replace(/^#!.*\n/, ""));
  const evidence = path.join(root, "evidence.json");
  const result = spawnSync(process.execPath, [script, "--evidence", evidence], {
    encoding: "utf8",
    timeout: 20_000,
    env: {
      PATH: bin,
      HOME: root,
      FAKE_SERVER_BEHAVIOUR: "accepts",
      FAKE_SERVER_REPLIES: JSON.stringify({
        list_keywords: [{ keywords: [{ path: "Heron", name: "Heron" }] }],
        create_virtual_copies: [{ copies: [{ master_photo_id: "7", copy_photo_id: "9" }] }],
        get_photo_metadata: [
          { photos: [{ photo_id: "7", keywords: [] }] },
          { photos: [{ photo_id: "9", keywords: ["Heron"] }] },
          { photos: [{ photo_id: "9", keywords: [] }] },
        ],
        set_keywords: [{ updated: 1 }],
        remove_photos_from_catalog: [{ removed: 1 }],
      }),
    },
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.ok(fs.existsSync(evidence), "direct invocation wrote no evidence");
  const { checks } = JSON.parse(fs.readFileSync(evidence, "utf8"));
  assert.ok(checks.some(({ label, passed }) => passed && label === 'removed "heron" by bare name'));
});

const nested = { path: "Birds|Heron", name: "Heron" };

async function exercise({
  added = ["Heron"],
  after = {},
  catalog = [nested],
  before = [],
  removed = 1,
  copy = "9",
} = {}) {
  const writes = [];
  const reads = [added, after];
  const session = {
    async toolOrThrow(tool, args) {
      if (tool === "list_keywords") {
        const keywords = catalog.slice(args.offset, args.offset + 1);
        return { data: { keywords, has_more: args.offset + 1 < catalog.length } };
      }
      writes.push([tool, args]);
      if (tool === "create_virtual_copies")
        return { data: { copies: [{ master_photo_id: "7", copy_photo_id: copy }] } };
      if (tool === "set_keywords") return { data: { updated: 1 } };
      assert.equal(tool, "remove_photos_from_catalog");
      return { data: { removed } };
    },
    async photoMetadata(photo_id) {
      if (photo_id === "7") return { photo_id, keywords: before };
      assert.equal(photo_id, "9");
      return { photo_id, keywords: reads.shift() };
    },
  };
  const report = createReport("keywords", []);
  const exitCode = process.exitCode;
  try {
    await checkKeywords(session, "7", report);
    return { writes, ...report.finish() };
  } finally {
    process.exitCode = exitCode;
  }
}

test("removes the lower-case bare name on the copy and accepts Lightroom's empty keyword table", async () => {
  const { passed, writes } = await exercise();
  assert.equal(passed, true);
  assert.deepEqual(writes.slice(1), [
    ["set_keywords", { photo_ids: ["9"], add_keywords: ["Birds|Heron"], create_missing: false }],
    ["set_keywords", { photo_ids: ["9"], remove_keywords: ["heron"] }],
    ["remove_photos_from_catalog", { photo_ids: ["9"], confirm: true }],
  ]);
});

for (const [problem, state] of [
  ["add did not land", { added: [] }],
  ["removal reported updated but the keyword stayed", { after: ["Heron"] }],
  ["keyword read-back is unavailable", { after: null }],
]) {
  test(`keeps the copy and the failed read when ${problem}`, async () => {
    const { passed, writes, checks } = await exercise(state);
    assert.equal(
      writes.some(([tool]) => tool === "remove_photos_from_catalog"),
      false,
    );
    assert.equal(passed, false);
    assert.equal(checks.at(-1).detail.copy, "9");
    assert.deepEqual(checks.at(-1).detail.keywords, state.added ?? state.after);
  });
}

const root = { path: "HERON", name: "HERON" };
const parent = { path: "waterbirds", name: "waterbirds" };
test("skips an ambiguous root for a resolvable nested path on a later page", async () => {
  const { passed, writes } = await exercise({ catalog: [root, parent, { path: "waterbirds|Heron", name: "Heron" }] });
  assert.deepEqual(writes[1][1].add_keywords, ["waterbirds|Heron"]);
  assert.equal(passed, true);
});

const lower = { path: "waterbirds|heron", name: "heron" };
for (const [reason, state] of [
  ["an empty catalog", { catalog: [] }],
  ["only lower-case names", { catalog: [parent, lower] }],
  ["an ambiguous root and a lower-case match", { catalog: [root, parent, lower] }],
  ["a name already on the master", { before: ["heron"] }],
]) {
  test(`reports not exercised without writes for ${reason}`, async () => {
    const { passed, writes, checks } = await exercise(state);
    assert.deepEqual(writes, []);
    assert.match(checks.at(-1).label, /not exercised/);
    assert.equal(passed, false);
  });
}

test("never tags or removes the master if copy creation returns its id", async () => {
  const { passed, writes } = await exercise({ copy: "7" });
  assert.deepEqual(
    writes.map(([tool]) => tool),
    ["create_virtual_copies"],
  );
  assert.equal(passed, false);
});

test("unconfirmed cleanup fails the proof", async () => {
  assert.equal((await exercise({ removed: 0 })).passed, false);
});
