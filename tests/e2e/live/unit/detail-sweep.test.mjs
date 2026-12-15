import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { checkDetailSweep, cliOf, lightroomMs, plantedEntries } from "../detail-sweep.mjs";

const NOW = Date.UTC(2026, 11, 14, 12, 0, 0);
const STALE_MS = 360_000;

async function swept({
  sweep = (planted) => fs.rmSync(planted.stale, { recursive: true }),
  sweepOnRender = () => {},
  restartMs = 20_000,
  ready = true,
  renderAfter = "done",
  base = true,
  existing = () => {},
} = {}) {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "detail-sweep-unit-"));
  const detail = path.join(temp, "lightroom-agent-detail");
  const planted = plantedEntries(detail, NOW, 7);
  const events = [];
  let clock = NOW;
  let restarted = false;
  const session = {
    async tool(name, args) {
      events.push([name, args.photo_ids]);
      if (base) fs.mkdirSync(detail, { recursive: true });
      if (restarted) sweepOnRender(planted);
      const outcome = restarted ? renderAfter : "done";
      return { outcome, data: outcome === "done" ? { regions: [{}] } : undefined, envelope: {} };
    },
    async waitUntilPluginAnswers() {
      events.push(["ready"]);
      if (!ready) throw new Error("plugin did not answer within 30s");
    },
  };
  if (base) fs.mkdirSync(detail);
  existing(planted);
  const checks = [];
  try {
    const result = await checkDetailSweep(
      session,
      { check: (label, passed, detail) => (checks.push({ label, passed, detail }), passed) },
      {
        photoId: "12",
        temp,
        now: () => clock,
        tag: 7,
        restart: async () => {
          restarted = true;
          clock += restartMs;
          sweep(planted);
        },
      },
    );
    const contents = fs.existsSync(planted.file) ? fs.readFileSync(planted.file, "utf8") : null;
    return { checks, events, result, planted, contents };
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
}

const failedRows = (checks) => checks.filter(({ passed }) => !passed);

test("names the planted entries on Lightroom's clock, an hour old and new", () => {
  const planted = plantedEntries("/t/lightroom-agent-detail", NOW, 7);
  const now = NOW - 978307200000;
  assert.deepEqual(planted, {
    stale: `/t/lightroom-agent-detail/${now - 3600000}-7`,
    young: `/t/lightroom-agent-detail/${now}-7`,
    foreign: "/t/lightroom-agent-detail/lragent-kit-7",
    file: `/t/lightroom-agent-detail/${now - 3600000}-8`,
  });
  assert.equal(lightroomMs(NOW), now);
});

test("passes when the restart removes only the stale subfolder and one render follows", async () => {
  const { checks, events, result, planted } = await swept();
  assert.deepEqual(failedRows(checks), []);
  assert.deepEqual(events, [["get_photo_detail", ["12"]], ["ready"], ["get_photo_detail", ["12"]]]);
  assert.deepEqual(result.planted, [planted.young, planted.foreign, planted.file]);
});

for (const [name, options, problem] of [
  ["the restart removes nothing", { sweep: () => {} }, /stale subfolder .* is still there/],
  [
    "the stale subfolder goes only with the render after the restart",
    { sweep: () => {}, sweepOnRender: (planted) => fs.rmSync(planted.stale, { recursive: true, force: true }) },
    /stale subfolder .* is still there/,
  ],
  [
    "the restart also removes the young subfolder",
    { sweep: (planted) => [planted.stale, planted.young].forEach((entry) => fs.rmSync(entry, { recursive: true })) },
    /young entry .* was removed/,
  ],
  [
    "the restart removes the file in the parent",
    { sweep: (planted) => [planted.stale, planted.file].forEach((entry) => fs.rmSync(entry, { recursive: true })) },
    /file entry .* was removed/,
  ],
  [
    "the restart took longer than the stale threshold",
    {
      restartMs: STALE_MS,
      sweep: (planted) => [planted.stale, planted.young].forEach((entry) => fs.rmSync(entry, { recursive: true })),
    },
    /restart took 360 s.*rerun/,
  ],
]) {
  test(`fails the sweep row when ${name}`, async () => {
    const { checks } = await swept(options);
    const failed = failedRows(checks);
    assert.deepEqual(
      failed.map(({ label }) => label),
      ["Start Server removes only the stale subfolder it named"],
    );
    assert.match(failed[0].detail.problems.join("\n"), problem);
  });
}

test("asks for one render after the restart and keeps its failure", async () => {
  const { checks, events } = await swept({ renderAfter: "unknown" });
  assert.deepEqual(events, [["get_photo_detail", ["12"]], ["ready"], ["get_photo_detail", ["12"]]]);
  const failed = failedRows(checks);
  assert.deepEqual(
    failed.map(({ label }) => label),
    ["get_photo_detail renders once within a minute after the restart"],
  );
  assert.equal(failed[0].detail.after.outcome, "unknown");
});

test("stops and keeps the planted entries when the plug-in does not answer after the restart", async () => {
  const { checks, events, result, planted } = await swept({ ready: false });
  assert.deepEqual(events, [["get_photo_detail", ["12"]], ["ready"]]);
  assert.deepEqual(
    failedRows(checks).map(({ label }) => label),
    ["the plug-in answers a catalog read after the restart"],
  );
  assert.deepEqual(result.planted, [planted.young, planted.foreign, planted.file]);
});

test("stops before the restart and leaves an entry it did not plant when a planted name is taken", async () => {
  const { checks, events, result, planted, contents } = await swept({
    existing: (planted) => fs.writeFileSync(planted.file, "sentinel"),
  });
  assert.deepEqual(events, [["get_photo_detail", ["12"]]]);
  assert.deepEqual(
    failedRows(checks).map(({ label }) => label),
    ["plants its entries under names nothing holds"],
  );
  assert.equal(contents, "sentinel");
  assert.deepEqual(result.planted, [planted.stale, planted.young, planted.foreign]);
});

test("stops before planting when the render leaves no detail folder under the given temp folder", async () => {
  const { checks, result } = await swept({ base: false });
  assert.deepEqual(
    checks.map(({ passed }) => passed),
    [false],
  );
  assert.deepEqual(result.planted, []);
});

test("builds its report with and without --evidence", () => {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "detail-sweep-cli-"));
  try {
    assert.equal(cliOf(["node", "detail-sweep.mjs"]).report.check("ran", true), true);
    const file = path.join(folder, "evidence.json");
    const { values, report } = cliOf(["node", "detail-sweep.mjs", "--photo", "12", "--evidence", file]);
    report.check("ran", true);
    assert.equal(values.photo, "12");
    assert.equal(JSON.parse(fs.readFileSync(file, "utf8")).checks[0].label, "ran");
  } finally {
    fs.rmSync(folder, { recursive: true, force: true });
  }
});
