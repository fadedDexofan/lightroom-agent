import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { cliOf, exercise, keepsAdjustments, matchesAnsweredRange, runRows, samplePath } from "../mask-frames.mjs";
import { createReport } from "../lib/proof.mjs";

test("mask-frames runs its rows in the kit's order unless --first names one", () => {
  assert.deepEqual(cliOf(["node", "mask-frames.mjs"]).order, [
    "brush",
    "linear",
    "radial",
    "green-corner",
    "heal",
    "guided",
  ]);
  assert.deepEqual(cliOf(["node", "mask-frames.mjs", "--first", "green-corner"]).order, [
    "green-corner",
    "brush",
    "linear",
    "radial",
    "heal",
    "guided",
  ]);
  assert.deepEqual(cliOf(["node", "mask-frames.mjs", "--first=guided", "--evidence", "run.json"]).order, [
    "guided",
    "brush",
    "linear",
    "radial",
    "green-corner",
    "heal",
  ]);
});

test("mask-frames refuses a --first that names no row", () => {
  assert.throws(
    () => cliOf(["node", "mask-frames.mjs", "--first", "green corner"]),
    /--first names no row: green corner; the rows are brush, linear, radial, green-corner, heal, guided/,
  );
});

const answer = {
  photo_id: "7",
  mask_id: "M1",
  tool_id: "T1",
  type: "color",
  color: { amount: 0.2, samples: [{ x: 0.08, y: 0.95, l: 0.4, a: 0.3, b: 0.7 }] },
  mode: "add",
  invert: false,
  new_mask: true,
};

function listed(tool = {}, mask = {}, others = []) {
  const masks = [
    {
      id: "M1",
      name: "Color Range 1",
      hidden: false,
      tools: [
        {
          id: "T1",
          type: "rangeMask",
          subtype: "color",
          operation: "add",
          inverted: false,
          range: { amount: 0.2, samples: [{ x: 0.08, y: 0.95, l: 0.4, a: 0.3, b: 0.7 }] },
          ...tool,
        },
      ],
      ...mask,
    },
    ...others,
  ];
  return { photo_id: "7", count: masks.length, masks };
}

test("the green-corner mask read later matches the answer only when list_masks holds that range alone", () => {
  assert.equal(matchesAnsweredRange(answer, listed()), true);
  assert.equal(
    matchesAnsweredRange(
      answer,
      listed({ range: { amount: 0.2, samples: [{ x: 0.08, y: 0.95, l: 0.41, a: 0.3, b: 0.7 }] } }),
    ),
    false,
  );
  assert.equal(matchesAnsweredRange(answer, listed({ range: null, unreadable: ["range"] })), false);
  assert.equal(matchesAnsweredRange(answer, listed({ operation: "intersect" })), false);
  assert.equal(matchesAnsweredRange(answer, listed({}, { hidden: true })), false);
  assert.equal(matchesAnsweredRange(answer, listed({}, { id: "M2" })), false);
  assert.equal(
    matchesAnsweredRange(answer, listed({}, {}, [{ id: "M0", name: "Mask 0", hidden: false, tools: [] }])),
    false,
  );
});

test("the green-corner row is cold only when its call warned of Lightroom's default fill", () => {
  const defaultFill = "Lightroom may fill in default settings on this photo shortly after the call.";
  assert.equal(samplePath([defaultFill]), "cold");
  assert.equal(samplePath(["The colour sample took 3 tries.", defaultFill]), "cold");
  assert.equal(samplePath(["The colour sample took 3 tries."]), "warm");
  assert.equal(samplePath([]), "warm");
});

test("the green-corner mask read later keeps the adjustments the call wrote", () => {
  const read = (exposure) => ({
    photo_id: "7",
    mask_id: "M1",
    adjustments: { local_Exposure: exposure, local_Contrast: 0, local_Highlights: 0 },
  });
  assert.equal(keepsAdjustments({ local_Exposure: -2 }, read(-2)), true);
  assert.equal(keepsAdjustments({ local_Exposure: -2 }, read(0)), false);
  assert.equal(keepsAdjustments({ local_Exposure: -2 }, read(-1.99)), false);
  assert.equal(keepsAdjustments({ local_Exposure: -2 }, { photo_id: "7", mask_id: "M1" }), false);
});

function framePixels(bottomLeft) {
  const w = 270;
  const h = 480;
  const R = new Float32Array(w * h);
  const G = new Float32Array(w * h);
  const B = new Float32Array(w * h);
  const L = new Float32Array(w * h);
  const corner = 54;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const left = x < corner;
      const right = x >= w - corner;
      const top = y < corner;
      const bottom = y >= h - corner;
      let rgb = [90, 90, 90];
      if (top && left) rgb = [220, 40, 40];
      else if (top && right) rgb = [50, 80, 230];
      else if (bottom && left) rgb = bottomLeft;
      else if (bottom && right) rgb = [240, 210, 40];
      else if (x >= 100 && x < 116 && y >= 140 && y < 200) rgb = [245, 245, 245];
      const i = y * w + x;
      R[i] = rgb[0] / 255;
      G[i] = rgb[1] / 255;
      B[i] = rgb[2] / 255;
      L[i] = 0.299 * R[i] + 0.587 * G[i] + 0.114 * B[i];
    }
  }
  return { w, h, R, G, B, L, jpeg: "" };
}

async function underClock(t, start) {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  let settled = false;
  const run = start().finally(() => (settled = true));
  while (!settled) {
    await new Promise((resolve) => setImmediate(resolve));
    t.mock.timers.tick(500);
  }
  t.mock.timers.reset();
  return run;
}

const coldWarning = "Lightroom may fill in default settings on this photo shortly after the call.";
const answeredRange = { ...answer, photo_id: "71" };

for (const { name, warnings, previewAfterWrite, getMask, kept } of [
  {
    name: "a cold colour sample whose post-write preview fails",
    warnings: [coldWarning],
    previewAfterWrite: () => {
      throw new Error("get_photo_preview: The preview timed out.");
    },
    getMask: () => assert.fail("get_mask is not reached"),
    kept: { path: "cold", error: "get_photo_preview: The preview timed out." },
  },
  {
    name: "a warm colour sample whose list_masks is empty and whose get_mask is refused",
    warnings: [],
    previewAfterWrite: () => framePixels([20, 100, 30]),
    getMask: () => {
      throw new Error("get_mask: No mask M1 on photo 71.");
    },
    kept: {
      path: "warm",
      listed: { photo_id: "71", count: 0, masks: [] },
      error: "get_mask: No mask M1 on photo 71.",
    },
  },
]) {
  test(`the green-corner row's failure evidence keeps the colour range's reply after ${name}`, async (t) => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), "mask-frames-"));
    t.after(() => fs.rmSync(folder, { recursive: true }));
    const file = path.join(folder, "evidence.json");
    const calls = [];
    let written = false;
    const replies = {
      create_virtual_copies: () => ({ copies: [{ copy_photo_id: "71" }] }),
      set_crop: () => ({}),
      create_range_mask: () => {
        written = true;
        return answeredRange;
      },
      list_masks: () => ({ photo_id: "71", count: 0, masks: [] }),
      get_mask: getMask,
    };
    const call = async (tool, args) => {
      calls.push(tool);
      return { data: replies[tool](args), envelope: { outcome: "succeeded", warnings } };
    };
    const live = {
      session: {},
      report: createReport("mask frames", ["node", "mask-frames.mjs", "--evidence", file]),
      call,
      data: async (tool, args) => (await call(tool, args)).data,
      fetch: async () => (written ? previewAfterWrite() : framePixels([40, 200, 60])),
    };

    await underClock(t, () => exercise(live, "7", "green-corner"));

    const failed = JSON.parse(fs.readFileSync(file, "utf8")).checks.find((check) => check.label === "green-corner");
    assert.deepEqual(failed, {
      label: "green-corner",
      passed: false,
      detail: {
        copy: "71",
        replies: [
          {
            tool: "create_range_mask",
            args: {
              photo_ids: ["71"],
              type: "color",
              color: { sample_point: { x: 0.08, y: 0.95 }, amount: 0.2 },
              adjustments: { local_Exposure: -2 },
            },
            result: answeredRange,
            warnings,
          },
        ],
        ...kept,
      },
    });
    assert.equal(calls.includes("remove_photos_from_catalog"), false);
  });
}

for (const { first, order, events } of [
  {
    first: "green-corner first",
    order: ["green-corner", "brush"],
    events: ["show Library", "create_virtual_copies", "create_virtual_copies"],
  },
  {
    first: "another row first",
    order: ["brush", "green-corner"],
    events: ["create_virtual_copies", "create_virtual_copies"],
  },
]) {
  test(`mask-frames shows Library before its first row only when the cold colour sample runs first: ${first}`, async () => {
    const seen = [];
    const checks = [];
    const live = {
      session: {},
      report: {
        check(label, passed, detail) {
          checks.push({ label, passed, detail });
          return passed;
        },
        preview() {},
      },
      showModule: async (module) => {
        seen.push("show " + module);
        return { switched: true };
      },
      call: async (tool) => {
        seen.push(tool);
        throw new Error("no catalog");
      },
      data: async (tool) => live.call(tool),
    };
    await runRows(live, "7", order);
    assert.deepEqual(seen, events);
    assert.deepEqual(
      checks.filter(({ label }) => !order.includes(label)),
      first === "green-corner first"
        ? [{ label: "Library before the cold colour sample", passed: true, detail: { switched: true } }]
        : [],
    );
  });
}
