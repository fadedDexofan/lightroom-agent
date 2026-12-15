import assert from "node:assert/strict";
import test from "node:test";
import { pluginJsonBytes } from "../lib/plugin-json.mjs";

test("counts a summary group in the bytes the plug-in's encoder writes", () => {
  assert.equal(pluginJsonBytes({ settings: { Exposure2012: { median: 0.00001, min: 0.00001, max: 0.00001 } } }), 70);
  assert.equal(
    pluginJsonBytes({
      camera_model: "Model",
      settings: {
        Sharpness: { median: 40, min: 12.5, max: 0.1 + 0.2 },
        Tiny: { median: 0.000012345, min: 1e-7, max: -0.0000025 },
      },
    }),
    156,
  );
});

test("counts DEL in keys and values as the six bytes of the plug-in's escape", () => {
  assert.equal(pluginJsonBytes({ camera_model: "Model\u007f" }), 30);
  assert.equal(pluginJsonBytes({ "\u007f": 1 }), 12);
});
