#!/usr/bin/env node
import { FIXTURE_BASELINE_KEYS, fixtureBaselineProblems, requireThrowaway, THRESHOLDS } from "./lib/certification.mjs";
import { openLiveSession, requireFixtureId } from "./lib/live-catalog.mjs";
import { classifyOrientation, sampleCorners } from "./lib/patterns.mjs";
import {
  changedShare,
  changeCentroid,
  ellipseInside,
  fetchStablePixels,
  intersectionOverUnion,
  measureChange,
  patchDeltas,
} from "./lib/preview.mjs";
import { createReport } from "./lib/proof.mjs";

const report = createReport("Displayed positions on a cropped, turned and mirrored copy");
const rectangle = { left: 0.05, top: 0.02, right: 0.95, bottom: 0.98 };
const adjustments = { local_Exposure: 2 };
const size = 1200;
const { session, marker } = await openLiveSession();
const data = async (name, args) => (await session.toolOrThrow(name, args, { timeoutMs: 300_000 })).data;

function glyphTop(pixels, x) {
  const column = Math.floor(x * pixels.w);
  for (let y = Math.floor(0.15 * pixels.h); y < 0.45 * pixels.h; y++) {
    if (pixels.L[y * pixels.w + column] > 0.75) return y / pixels.h;
  }
  return NaN;
}

async function exercise(master, label, run) {
  let copy;
  try {
    const created = await data("create_virtual_copies", { photo_ids: [master], copy_name: `LRAGENT frame ${label}` });
    copy = created.copies[0].copy_photo_id;
    await data("set_crop", { photo_ids: [copy], rectangle });
    const initial = await fetchStablePixels(session, copy, { size });
    const orientation = classifyOrientation(sampleCorners(initial)).orientation;
    const top = glyphTop(initial, 0.4);
    if (
      !report.check(
        `${label} frame`,
        orientation === 5 && Math.abs(initial.w / initial.h - 0.5625) < 0.003 && Math.abs(top - 0.29167) < 0.004,
        {
          copy,
          orientation,
          top,
          width: initial.w,
          height: initial.h,
          preview: report.preview(label, initial),
        },
      )
    )
      return;

    await run(copy, async (name, args, judge) => {
      let result;
      const { before, after } = await measureChange(
        session,
        copy,
        async () => {
          result = await data(name, args);
        },
        { size },
      );
      const { ok, ...measurements } = judge(before, after, result);
      const step = `${label} ${name}`;
      if (
        !report.check(step, ok, {
          copy,
          args,
          result,
          ...measurements,
          before: report.preview(`${step} before`, before),
          after: report.preview(`${step} after`, after),
        })
      )
        throw new Error(`Render check failed for ${step}`);
      return result;
    });
    await data("remove_photos_from_catalog", { photo_ids: [copy], confirm: true });
  } catch (error) {
    report.check(label, false, { copy, error: error.message });
  }
}

function painted(point) {
  return (before, after) => {
    const center = changeCentroid(before, after);
    const distance = center && Math.hypot(center.x - point.x, center.y - point.y);
    return { ok: center && distance < 0.01, center, distance };
  };
}

function gradient(center, previous) {
  return (before, after) => {
    const iou = intersectionOverUnion(before, after, ellipseInside({ center, width: 0.25, height: 0.14 }));
    const removed =
      previous &&
      intersectionOverUnion(before, after, ellipseInside({ center: previous, width: 0.25, height: 0.14 }), {
        direction: "darker",
      });
    return {
      ok: iou >= THRESHOLDS.min_radial_iou && (!previous || removed >= THRESHOLDS.min_radial_iou),
      iou,
      removed,
    };
  };
}

try {
  requireThrowaway(await data("get_mask_write_admission", {}));
  const master = String(requireFixtureId(marker, "orient_5"));
  const baseline = await session.developSettings(master, FIXTURE_BASELINE_KEYS);
  const drift = fixtureBaselineProblems(baseline.settings, false);
  if (drift.length) throw new Error(`orient_5 is off its baseline: ${drift.join(", ")}`);

  await exercise(master, "brush", async (copy, tool) => {
    const first = { x: 0.25, y: 0.72 };
    const next = { x: 0.69, y: 0.59 };
    const stroke = (point) => ({ points: [point], radius: 0.055 });
    const brush = await tool(
      "create_brush_mask",
      { photo_ids: [copy], strokes: [stroke(first)], adjustments },
      painted(first),
    );
    await tool(
      "add_brush_strokes",
      { photo_ids: [copy], tool_id: brush.tool_id, strokes: [stroke(next)] },
      painted(next),
    );
  });

  await exercise(master, "linear", async (copy, tool) => {
    const start = { x: 0.3, y: 0.65 };
    const end = { x: 0.6, y: 0.65 };
    const linear = await tool(
      "create_gradient_mask",
      { photo_ids: [copy], shape: "linear", start, end, adjustments },
      (before, after) => {
        const [full, beyond] = patchDeltas(before, after, [start, end], 0.01);
        return {
          ok: full.deltaL > THRESHOLDS.min_change && Math.abs(beyond.deltaL) < THRESHOLDS.max_untouched_change,
          full,
          beyond,
        };
      },
    );
    await tool(
      "update_gradient_mask",
      { photo_ids: [copy], tool_id: linear.tool_id, start: end, end: start },
      (before, after) => {
        const [left, right] = patchDeltas(before, after, [start, end]);
        return { ok: left.deltaL < -THRESHOLDS.min_change && right.deltaL > THRESHOLDS.min_change, left, right };
      },
    );
  });

  await exercise(master, "radial", async (copy, tool) => {
    const center = { x: 0.28, y: 0.7 };
    const moved = { x: 0.7, y: 0.59 };
    const radial = await tool(
      "create_gradient_mask",
      { photo_ids: [copy], shape: "radial", center, width: 0.25, height: 0.14, feather: 0, adjustments },
      gradient(center),
    );
    await tool(
      "update_gradient_mask",
      { photo_ids: [copy], tool_id: radial.tool_id, center: moved },
      gradient(moved, center),
    );
  });

  await exercise(master, "green corner", async (copy, tool) => {
    const point = { x: 0.08, y: 0.95 };
    await tool(
      "create_range_mask",
      {
        photo_ids: [copy],
        type: "color",
        color: { sample_point: point, amount: 0.2 },
        adjustments: { local_Exposure: -2 },
      },
      (before, after) => {
        const [green, gray, red] = patchDeltas(before, after, [point, { x: 0.5, y: 0.7 }, { x: 0.08, y: 0.05 }]);
        return {
          ok:
            green.deltaL < -THRESHOLDS.min_change &&
            [gray, red].every((p) => Math.abs(p.deltaL) < THRESHOLDS.max_untouched_change),
          green,
          gray,
          red,
        };
      },
    );
  });

  await exercise(master, "heal", async (copy, tool) => {
    const position = { x: 0.57, y: 0.71 };
    await tool(
      "create_spot",
      { photo_ids: [copy], type: "heal", position, size: 0.08, source: { x: 0.65, y: 0.292 } },
      (before, after) => {
        const change = changedShare(before, after, ellipseInside({ center: position, width: 0.32, height: 0.18 }));
        return {
          ok: change.changed >= THRESHOLDS.min_changed_share && change.inside >= THRESHOLDS.min_share_in_region,
          change,
        };
      },
    );
  });

  await exercise(master, "guided", async (copy, tool) => {
    const guides = [
      { start: { x: 0.15, y: 0.26 }, end: { x: 0.85, y: 0.3 } },
      { start: { x: 0.15, y: 0.65 }, end: { x: 0.85, y: 0.69 } },
    ];
    await tool("apply_guided_upright", { photo_ids: [copy], guides }, (before, after, result) => {
      const expected = [0.2696, 0.185, 0.308, 0.815, 0.644, 0.185, 0.6824, 0.815];
      const stored = result.stored_guides.flatMap((line) => line.split(",").map(Number));
      const rise = (pixels) => glyphTop(pixels, 0.68) - glyphTop(pixels, 0.32);
      const initial = rise(before);
      const corrected = rise(after);
      return {
        ok:
          stored.length === expected.length &&
          expected.every((value, i) => Math.abs(value - stored[i]) < 0.0001) &&
          Math.abs(initial) < 0.004 &&
          Math.abs(corrected + 0.02057) < 0.006,
        stored,
        initial,
        corrected,
      };
    });
  });
  report.finish({ master });
} finally {
  await session.stop();
}
