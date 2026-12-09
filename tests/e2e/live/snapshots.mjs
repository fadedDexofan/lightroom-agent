#!/usr/bin/env node
import assert from "node:assert/strict";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";

const { session, marker } = await openLiveSession();
const photo_id = requireFixtureId(marker, "wide_plain");
const otherId = requireFixtureId(marker, "orient_6");
const prefix = `lragent-snapshots-${Date.now()}`;
const created = new Set();
const tool = async (name, args) => (await session.toolOrThrow(name, args)).data;
const createSnapshot = async (args) => {
  const data = await tool("create_develop_snapshot", { photo_ids: [photo_id], ...args });
  const row = data.results?.find((result) => result.photo_id === String(photo_id));
  if (row?.snapshot?.id !== undefined) created.add(row.snapshot.id);
  assert.ok(row, `create_develop_snapshot returned no row for photo ${photo_id}`);
  assert.equal(typeof row.snapshot.id, "string");
  assert.equal(row.snapshot.name, args.name);
  return row.snapshot;
};
const exposureOf = async () => (await session.developSettings(photo_id, ["Exposure2012"])).settings.Exposure2012;
const initial = await exposureOf();
const before = await tool("list_develop_snapshots", { photo_ids: [photo_id] });
const metadata = await session.photoMetadata(photo_id);
let failure;
try {
  await tool("set_develop_settings", { photo_ids: [photo_id], settings: { Exposure2012: 1 } });
  const first = await createSnapshot({ name: `${prefix}-a` });
  const second = await createSnapshot({ name: `${prefix}-b` });
  await tool("set_develop_settings", { photo_ids: [photo_id], settings: { Exposure2012: -1 } });
  assert.equal(
    (await session.tool("create_develop_snapshot", { photo_ids: [photo_id], name: first.name })).isError,
    true,
  );
  await tool("apply_develop_snapshot", { photo_ids: [photo_id], snapshot_id: first.id });
  assert.equal(await exposureOf(), 1);
  const restored = await session.photoMetadata(photo_id);
  for (const key of ["rating", "flag", "keywords", "title", "caption"]) {
    assert.deepEqual(restored[key], metadata[key], `snapshot changed ${key}`);
  }
  await tool("set_develop_settings", { photo_ids: [photo_id], settings: { Exposure2012: -1 } });
  const replacement = await createSnapshot({ name: second.name, replace: true });
  if (replacement.id !== second.id) created.delete(second.id);
  await tool("apply_develop_snapshot", { photo_ids: [photo_id], snapshot_id: replacement.id });
  assert.equal(await exposureOf(), -1);
  for (const action of ["apply", "delete"]) {
    for (const args of [
      { photo_ids: [photo_id], snapshot_id: "missing-snapshot" },
      { photo_ids: [otherId], snapshot_id: first.id },
      { photo_ids: ["999999999"], snapshot_id: first.id },
    ])
      assert.equal((await session.tool(`${action}_develop_snapshot`, args)).isError, true);
  }
  await tool("delete_develop_snapshot", { photo_ids: [photo_id], snapshot_id: first.id });
  created.delete(first.id);
  const listed = (await tool("list_develop_snapshots", { photo_ids: [photo_id] })).snapshots;
  assert.equal(
    listed.some((snapshot) => snapshot.id === first.id),
    false,
  );
  assert.equal(
    listed.some((snapshot) => snapshot.id === replacement.id),
    true,
  );
  console.log("PASS snapshot creation, duplicate rejection, replacement, exposure restore, ownership and deletion");
} catch (error) {
  failure = error;
} finally {
  try {
    for (const snapshot_id of created) await tool("delete_develop_snapshot", { photo_ids: [photo_id], snapshot_id });
    await tool("set_develop_settings", { photo_ids: [photo_id], settings: { Exposure2012: initial } });
    assert.deepEqual((await tool("list_develop_snapshots", { photo_ids: [photo_id] })).snapshots, before.snapshots);
  } catch (cleanupError) {
    failure = failure ? new AggregateError([failure, cleanupError], "Snapshot test and cleanup failed") : cleanupError;
  } finally {
    await session.stop();
  }
}
if (failure) throw failure;
