#!/usr/bin/env node
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { isDeepStrictEqual, parseArgs } from "node:util";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { decodeJpegBase64, previewAtEdge, regionAtEdge } from "./lib/preview.mjs";
import { createReport } from "./lib/proof.mjs";

const LONG_EDGE = { arw_14bit: 6000, wide_plain: 1000 };
const { values } = parseArgs({ options: { "photo-id": { type: "string" }, evidence: { type: "string" } } });
const report = createReport("preview, region, file and render sizes");
const { session, marker } = await openLiveSession();

try {
  for (const key of ["arw_14bit", "wide_plain"]) {
    for (const [size, edge] of [
      ["cull", 864],
      ["review", 1728],
      [1000, 1000],
    ]) {
      const answer = await session.toolOrThrow("get_photo_preview", {
        photo_ids: [requireFixtureId(marker, key)],
        size,
      });
      const pixels = decodeJpegBase64(answer.image.data);
      const expected = Math.min(edge, LONG_EDGE[key]);
      report.check(
        `${key} size ${size} arrives at ${expected}`,
        previewAtEdge(pixels, answer.data, { edge: expected, requested_size: edge }),
        {
          decoded: `${pixels.w}x${pixels.h}`,
          reply: answer.data,
          long_edge: LONG_EDGE[key],
        },
      );
    }
  }
  const ids = ["arw_14bit", "wide_plain"].map((key) => String(requireFixtureId(marker, key)));
  for (const [size, edge] of [
    ["cull", 864],
    ["review", 1728],
  ]) {
    const answer = await session.toolOrThrow("get_photo_previews", { photo_ids: ids, size });
    const edges = answer.images.map((image) => {
      const pixels = decodeJpegBase64(image.data);
      return Math.max(pixels.w, pixels.h);
    });
    const expected = ["arw_14bit", "wide_plain"].map((key) => Math.min(edge, LONG_EDGE[key]));
    report.check(
      `get_photo_previews size ${size} arrives at ${expected.join(" and ")}`,
      isDeepStrictEqual(edges, expected),
      { edges, expected },
    );
  }
  const master = values["photo-id"] ?? requireFixtureId(marker, "arw_14bit");
  const copy = await session.toolOrThrow("create_virtual_copies", {
    photo_ids: [master],
    copy_name: "LRAGENT preview sizes",
  });
  const id = String(copy.data.copies[0].copy_photo_id);
  assert.match(id, /^[1-9]\d*$/);
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-preview-sizes-"));
  console.log("Preview size copy and folder", id, folder);
  const check = (label, row, jpeg, expected, atEdge = previewAtEdge) => {
    const preview = report.preview(label, { jpeg });
    const pixels = decodeJpegBase64(jpeg);
    return report.check(label, row.photo_id === id && atEdge(pixels, row, expected), {
      decoded: [pixels.w, pixels.h],
      row,
      expected,
      preview,
    });
  };
  const region = await session.toolOrThrow("get_photo_preview", {
    photo_ids: [id],
    size: "cull",
    region: { x: 0.3, y: 0.3, width: 0.4, height: 0.4 },
  });
  const cropped = check(
    "get_photo_preview 40% cull crop",
    region.data,
    region.image.data,
    { edge: 864, minEdge: 800, requested_size: 2000 },
    regionAtEdge,
  );
  const expected = { maxEdge: 2000, requested_size: 2000 };
  const batch = await session.toolOrThrow("get_photo_previews", { photo_ids: [id], size: 2000 });
  const inline = check("get_photo_previews at size 2000", batch.data.previews[0], batch.image.data, expected);
  const files = await session.toolOrThrow("get_photo_preview_files", { photo_ids: [id], size: 2000, folder });
  const file = path.join(folder, `${id}.jpg`);
  assert.equal(files.data.files[0].path, file);
  const saved = check(
    "get_photo_preview_files at size 2000",
    files.data.files[0],
    fs.readFileSync(file, "base64"),
    expected,
  );
  const render = await session.toolOrThrow("render_photo", { photo_ids: [id], size: 2048 });
  const rendered = check("render_photo at size 2048", render.data, render.image.data, { edge: 2048 });
  if (cropped && inline && saved && rendered) {
    const removed = await session.toolOrThrow("remove_photos_from_catalog", { photo_ids: [id], confirm: true });
    assert.equal(removed.data.removed, 1);
    fs.unlinkSync(file);
    fs.rmdirSync(folder);
  }
  report.finish();
} finally {
  await session.stop();
}
