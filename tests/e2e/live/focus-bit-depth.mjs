#!/usr/bin/env node
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

export function checkFocus(report, envelope, references, extra) {
  report.check("assess_focus finished", envelope.outcome === "done", { envelope });
  const bursts = envelope.data?.bursts ?? [];
  const ranked = bursts.flatMap((burst) => burst.ranked);
  const unranked = bursts.flatMap((burst) => burst.not_assessed);
  for (const expected of references) {
    const actual = ranked.find((row) => row.photo_id === expected.photo_id);
    report.check(
      `reference ${expected.photo_id}`,
      actual?.reading === "eye" &&
        actual.subject.kind === expected.kind &&
        Math.abs(actual.subject.eye?.x - expected.eye.x) < 1e-10 &&
        Math.abs(actual.subject.eye?.y - expected.eye.y) < 1e-10 &&
        Math.abs(actual.blur_on_edges - expected.blur_on_edges) < 1e-10 &&
        actual.rank === expected.rank &&
        actual.size === expected.size,
      { expected, actual },
    );
  }
  for (const id of extra) {
    const row = ranked.find((item) => item.photo_id === id);
    const skipped = unranked.find((item) => item.photo_id === id);
    report.check(
      `fixture ${id}`,
      row ? row.blur_on_edges > 0 && row.blur_on_edges <= 1 : ["no_subject", "undecodable"].includes(skipped?.reason),
      { row, skipped },
    );
  }
  report.check("one answer per original", ranked.length + unranked.length === references.length + extra.length);
}

async function main() {
  const { positionals } = parseArgs({ options: { evidence: { type: "string" } }, allowPositionals: true });
  if (positionals.length !== 5)
    throw new Error("Pass the photo IDs of f80-g01, f80-g02, f80-g03, f80-person and _3160529, in that order");
  const [first, second, third, portrait, highResolution] = positionals;
  const references = [
    {
      photo_id: first,
      kind: "bird",
      eye: { x: 0.4443247126436782, y: 0.5274784482758621 },
      blur_on_edges: 0.7088465573930164,
      rank: 2,
      size: 3,
    },
    {
      photo_id: second,
      kind: "bird",
      eye: { x: 0.46242816091954025, y: 0.5330818965517241 },
      blur_on_edges: 0.6391627592324689,
      rank: 3,
      size: 3,
    },
    {
      photo_id: third,
      kind: "bird",
      eye: { x: 0.43670977011494255, y: 0.5063577586206897 },
      blur_on_edges: 0.733300819910609,
      rank: 1,
      size: 3,
    },
    {
      photo_id: portrait,
      kind: "person",
      eye: { x: 0.31025, y: 0.458875 },
      blur_on_edges: 0.7752390513376339,
      rank: 1,
      size: 1,
    },
  ];
  const report = createReport("Focus across raw bit depths");
  const { session, marker } = await openLiveSession();
  try {
    const extra = [highResolution, String(requireFixtureId(marker, "arw_12bit"))];
    const photo_ids = [...references.map((row) => row.photo_id), ...extra];
    if (new Set(photo_ids).size !== photo_ids.length) throw new Error("Use distinct originals for the focus check");
    const { envelope } = await session.tool("assess_focus", { photo_ids });
    checkFocus(report, envelope, references, extra);
  } catch (error) {
    report.check("run focus check", false, { error: String(error), positionals });
  } finally {
    report.finish();
    await session.stop();
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
