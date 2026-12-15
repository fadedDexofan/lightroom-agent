import { isDeepStrictEqual, parseArgs } from "node:util";
import { MASK_CURVE_CHANNELS } from "../../../server/dist/tools/lightroom-tables.js";
import { sqliteRows } from "./lib/catalog-db.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";
import { createReport } from "./lib/proof.mjs";

const {
  values,
  positionals: [photoId, maskId],
} = parseArgs({
  options: { evidence: { type: "string" } },
  allowPositionals: true,
});
if (!photoId || !maskId || !values.evidence)
  throw new Error("Usage: mask-stored-forms.mjs UI_PHOTO_ID UI_MASK_ID --evidence FILE");

function curvePoints(pairs) {
  if (!Array.isArray(pairs) || pairs.length < 2) return;
  const points = [];
  for (const pair of pairs) {
    const tokens = typeof pair === "string" ? pair.split(",") : [];
    if (tokens.length !== 2 || tokens.some((token) => !token.trim() || !Number.isFinite(Number(token)))) return;
    points.push(...tokens.map(Number));
  }
  return points;
}

function formOf(models) {
  if (models === undefined) return "absent";
  if (!Array.isArray(models)) return "other";
  return models.length ? "populated" : "empty";
}

const report = createReport("Saved mask curves and colour samples");
const { session, catalogPath } = await openLiveSession();
const masks = async (id) =>
  (await session.developSettings(id, ["MaskGroupBasedCorrections"])).settings.MaskGroupBasedCorrections ?? [];

async function observe(label, detail, read) {
  try {
    const passed = await read(detail);
    report.check(label, passed, detail);
  } catch (error) {
    report.check(label, false, { ...detail, error: error.message });
  }
}

try {
  await observe(
    "O4: get_mask reads the UI-edited curve",
    { photo_id: photoId, mask_id: maskId, channels: {} },
    async (detail) => {
      const ui = (await masks(photoId)).find((entry) => entry.CorrectionID === maskId);
      for (const { name, stored, extended } of MASK_CURVE_CHANNELS) {
        if (ui?.[stored] === undefined && ui?.[extended] === undefined) continue;
        const points = curvePoints(ui[extended] ?? ui[stored]);
        detail.channels[name] = {
          plain: ui[stored],
          extended: ui[extended],
          points,
          fractional_extended: ui[extended] !== undefined && points?.some((value) => !Number.isInteger(value)),
        };
      }
      const { envelope } = await session.tool("get_mask", { photo_ids: [photoId], mask_id: maskId, kinds: ["curves"] });
      detail.reply = envelope;
      const channels = Object.entries(detail.channels);
      return (
        envelope.outcome === "done" &&
        envelope.data?.mask_id === maskId &&
        envelope.data.photo_id === photoId &&
        channels.length > 0 &&
        channels.every(([name, { points }]) => points && isDeepStrictEqual(points, envelope.data.curves?.[name]))
      );
    },
  );

  await observe("Look for empty PointModels in saved colour ranges", { ranges: [], errors: [] }, async (detail) => {
    const candidates = sqliteRows(
      catalogPath,
      "select distinct image from Adobe_imageDevelopSettings where text like '%CorrectionRangeMask%' or hasBigData = 1",
    );
    detail.photos = candidates.length;
    for (const [id] of candidates) {
      try {
        for (const entry of await masks(id)) {
          for (const tool of entry.CorrectionMasks ?? []) {
            const range = tool.CorrectionRangeMask;
            if (tool.What === "Mask/RangeMask" && range?.Type === 1)
              detail.ranges.push({
                photo_id: id,
                mask_id: entry.CorrectionID,
                tool_id: tool.MaskID,
                range,
                form: formOf(range.PointModels),
              });
          }
        }
      } catch (error) {
        detail.errors.push({ photo_id: id, error: error.message });
      }
    }
    return detail.ranges.length > 0 && detail.errors.length === 0;
  });
  report.finish({ catalogPath });
} finally {
  await session.stop();
}
