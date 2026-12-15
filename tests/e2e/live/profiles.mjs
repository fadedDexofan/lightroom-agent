#!/usr/bin/env node
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

const CAMERA_MATCHING = "Camera Matching";
const UNMATCHED = "no camera-specific profiles matched";

export async function checkCameraMatching(session, report, ids) {
  for (const id of ids) {
    const reply = await session.tool("list_profiles", { photo_ids: [id] });
    const data = reply.envelope?.data;
    const matching = data?.groups?.find((group) => group.group === CAMERA_MATCHING)?.profiles ?? [];
    const warnings = reply.envelope?.warnings ?? [];
    report.check(
      `list_profiles lists Camera Matching profiles for photo ${id}`,
      matching.length > 0 && !warnings.some((text) => text.startsWith(UNMATCHED)),
      {
        outcome: reply.outcome,
        camera: data?.camera,
        camera_matching: matching.map((profile) => profile.name),
        warnings,
        error: reply.envelope?.error,
      },
    );
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values } = parseArgs({
    options: { raw: { type: "string", multiple: true }, evidence: { type: "string" } },
  });
  const ids = values.raw ?? [];
  assert.ok(ids.length > 0, "give --raw at least one raw photo id");
  for (const id of ids) assert.match(id, /^\d+$/, "raw");
  const report = createReport("Profiles", ["--evidence", values.evidence]);
  const { session } = await openLiveSession();
  try {
    await checkCameraMatching(session, report, ids);
    report.finish({ values });
  } finally {
    await session.stop();
  }
}
