#!/usr/bin/env node
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline/promises";
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";
import { DETAIL_RENDER_FOLDER } from "../../../server/dist/tools/tool-result.js";
import { DETAIL_RENDER_STALE_MS } from "../../../server/dist/tools/tool-durations.js";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

const COCOA_EPOCH_MS = 978_307_200_000;
const STALE_AGE_MS = 60 * 60_000;
const CENTRE = { x: 0.45, y: 0.45, width: 0.1, height: 0.1 };
const FIRST_RENDER_MS = 300_000;
const RENDER_AFTER_RESTART_MS = 60_000;

export const lightroomMs = (unixMs) => unixMs - COCOA_EPOCH_MS;

export function plantedEntries(base, unixMs, tag) {
  const now = lightroomMs(unixMs);
  return {
    stale: path.join(base, `${now - STALE_AGE_MS}-${tag}`),
    young: path.join(base, `${now}-${tag}`),
    foreign: path.join(base, `lragent-kit-${tag}`),
    file: path.join(base, `${now - STALE_AGE_MS}-${tag + 1}`),
  };
}

function plant(planted) {
  const created = [];
  for (const [name, entry] of Object.entries(planted)) {
    try {
      if (name === "file") {
        fs.writeFileSync(entry, "planted", { flag: "wx" });
        created.push(entry);
      } else {
        fs.mkdirSync(entry);
        created.push(entry);
        fs.writeFileSync(path.join(entry, "render.jpg"), "planted", { flag: "wx" });
      }
    } catch (error) {
      return { created, collision: `${name} ${entry}: ${error.message}` };
    }
  }
  return { created };
}

async function detailRender(session, photoId, timeoutMs) {
  try {
    const answer = await session.tool("get_photo_detail", { photo_ids: [photoId], regions: [CENTRE] }, { timeoutMs });
    return { outcome: answer.outcome, regions: answer.data?.regions?.length ?? 0, error: answer.envelope?.error };
  } catch (error) {
    return { outcome: "no answer", regions: 0, error: error.message };
  }
}

export async function checkDetailSweep(session, report, { photoId, temp, restart, now = Date.now, tag = process.pid }) {
  const base = path.join(temp, DETAIL_RENDER_FOLDER);
  const before = await detailRender(session, photoId, FIRST_RENDER_MS);
  const baseFound = fs.existsSync(base);
  if (
    !report.check(`get_photo_detail renders and leaves its folder ${base}`, before.outcome === "done" && baseFound, {
      before,
      baseFound,
    })
  )
    return { planted: [] };

  const plantedAt = now();
  const planted = plantedEntries(base, plantedAt, tag);
  const { created, collision } = plant(planted);
  const kept = () => ({ planted: created.filter((entry) => fs.existsSync(entry)) });
  if (!report.check("plants its entries under names nothing holds", !collision, { collision, planted })) return kept();
  await restart();

  let unanswered = null;
  try {
    await session.waitUntilPluginAnswers();
  } catch (error) {
    unanswered = error.message;
  }
  const elapsedMs = now() - plantedAt;
  if (!report.check("the plug-in answers a catalog read after the restart", !unanswered, { unanswered, elapsedMs }))
    return kept();

  const present = Object.fromEntries(Object.entries(planted).map(([name, entry]) => [name, fs.existsSync(entry)]));
  const problems = [];
  if (present.stale) problems.push(`the stale subfolder ${planted.stale} is still there`);
  if (elapsedMs >= DETAIL_RENDER_STALE_MS)
    problems.push(
      `the restart took ${elapsedMs / 1000} s, at least the ${DETAIL_RENDER_STALE_MS / 1000} s after which the young entry counts as stale: rerun`,
    );
  else if (!present.young) problems.push(`the young entry ${planted.young} was removed`);
  for (const name of ["foreign", "file"])
    if (!present[name]) problems.push(`the ${name} entry ${planted[name]} was removed`);
  report.check("Start Server removes only the stale subfolder it named", !problems.length, {
    problems,
    planted,
    present,
    elapsedMs,
  });

  const after = await detailRender(session, photoId, RENDER_AFTER_RESTART_MS);
  report.check(
    "get_photo_detail renders once within a minute after the restart",
    after.outcome === "done" && after.regions === 1,
    { after },
  );
  return kept();
}

async function startServerByHand() {
  const prompt = readline.createInterface({ input: process.stdin, output: process.stdout });
  await prompt.question(
    "In Lightroom's Plug-in Manager, click Stop Server, then Start Server for Lightroom Agent, then press Enter. ",
  );
  prompt.close();
}

export function cliOf(argv) {
  const { values } = parseArgs({
    args: argv.slice(2),
    options: { photo: { type: "string" }, temp: { type: "string" }, evidence: { type: "string" } },
  });
  return {
    values,
    report: createReport("the plug-in removes stale detail render folders when its server starts", argv),
  };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values, report } = cliOf(process.argv);
  const { session, marker } = await openLiveSession();
  try {
    const photoId = values.photo ?? requireFixtureId(marker, "checkerboard");
    const { planted } = await checkDetailSweep(session, report, {
      photoId,
      temp: values.temp ?? os.tmpdir(),
      restart: startServerByHand,
    });
    const summary = report.finish({ values });
    if (summary.passed) for (const entry of planted) fs.rmSync(entry, { recursive: true, force: true });
    else if (planted.length) console.log(`Kept the planted entries: ${planted.join(", ")}`);
  } finally {
    await session.stop();
  }
}
