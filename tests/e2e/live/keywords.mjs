#!/usr/bin/env node
import { checkKeywords } from "./lib/keywords.mjs";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

const report = createReport("case-insensitive keyword removal");
const { session, marker } = await openLiveSession();
try {
  await checkKeywords(session, String(requireFixtureId(marker, "wide_plain")), report);
} catch (error) {
  report.check("keyword check completed", false, { error: error.message });
} finally {
  await session.stop();
  report.finish();
}
