#!/usr/bin/env node
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";
import { isDeepStrictEqual, parseArgs } from "node:util";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

const RENDER_TIMEOUT_MS = 300_000;

function expectedFailure(failing, cause) {
  if (cause.unavailable) {
    const reason = `${cause.unavailable} is unavailable for photo ${failing}`;
    return { names: `its unavailable ${cause.unavailable}`, shown: reason, holds: (given) => given === reason };
  }
  if (cause.breaks) {
    return { names: "a broken develop rule", shown: cause.breaks, holds: (given) => given === cause.breaks };
  }
  const prefix = `No profile of that name is listed for photo ${failing} (`;
  return {
    names: "a profile that does not fit it",
    shown: `${prefix}…`,
    holds: (reason) => typeof reason === "string" && reason.startsWith(prefix),
  };
}

export async function checkPreparedAlone(session, report, { photos, failing, develop, cause }) {
  const options = { timeoutMs: RENDER_TIMEOUT_MS };
  const reply = await session.tool("render_photo", { photo_ids: photos, size: 256, develop }, options);
  const envelope = reply.envelope ?? {};
  const failed = envelope.failed ?? [];
  const results = envelope.data?.results ?? [];
  const others = photos.filter((id) => id !== failing);
  const expected = expectedFailure(failing, cause);
  const rendered = results.map((result) => String(result.photo_id));
  const problems = [];
  if (envelope.outcome !== "partial") problems.push(`render_photo answered ${envelope.outcome}`);
  if (failed.length !== 1 || String(failed[0].photo_id) !== failing)
    problems.push(`failed names ${failed.map((item) => item.photo_id).join(", ") || "no photo"}, not ${failing}`);
  else if (!expected.holds(failed[0].reason))
    problems.push(`photo ${failing} failed for "${failed[0].reason}", not "${expected.shown}"`);
  if (!isDeepStrictEqual(rendered, others))
    problems.push(`rendered ${rendered.join(", ") || "nothing"}, not ${others.join(", ")}`);
  if (reply.images.length !== others.length || results.some((result) => result.image_index === undefined))
    problems.push(`${reply.images.length} images for ${others.length} rendered photos`);
  if (envelope.remaining?.length) problems.push(`remaining ${envelope.remaining.join(", ")}`);
  report.check(
    `render_photo fails photo ${failing} alone at preparation for ${expected.names} and renders ${others.join(" and ")}`,
    !problems.length,
    {
      problems,
      outcome: envelope.outcome,
      failed,
      results: results.map(({ photo_id, route, width, height, left_on_photo }) => ({
        photo_id,
        route,
        width,
        height,
        left_on_photo,
      })),
      warnings: envelope.warnings,
      error: envelope.error,
    },
  );
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const { values } = parseArgs({
    options: {
      photo: { type: "string", multiple: true },
      failing: { type: "string" },
      unavailable: { type: "string" },
      breaks: { type: "string" },
      misfit: { type: "boolean" },
      develop: { type: "string" },
      evidence: { type: "string" },
    },
  });
  const photos = values.photo ?? [];
  assert.equal(photos.length, 3, "give --photo three times");
  for (const id of photos) assert.match(id, /^\d+$/, "photo");
  assert.ok(photos.includes(values.failing), "--failing must be one of the --photo ids");
  assert.ok(values.develop, "give --develop the development as JSON");
  const develop = JSON.parse(values.develop);
  assert.equal(
    [values.unavailable, values.breaks, values.misfit].filter(Boolean).length,
    1,
    "give exactly one of --unavailable <key>, --breaks <reason> and --misfit",
  );
  if (values.misfit) assert.ok(develop.profile, "--misfit needs a profile in --develop");
  const cause = values.misfit
    ? { misfit: true }
    : values.breaks
      ? { breaks: values.breaks }
      : { unavailable: values.unavailable };
  const report = createReport("render_photo prepare per photo");
  const { session } = await openLiveSession();
  try {
    await checkPreparedAlone(session, report, { photos, failing: values.failing, develop, cause });
    report.finish({ values });
  } finally {
    await session.stop();
  }
}
