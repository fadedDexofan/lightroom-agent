import assert from "node:assert/strict";
import test from "node:test";
import { LOOK, OWN, isoOf, runLookOnly } from "../look-only-style.mjs";

const ids = { reference: "1", target: "2" };
const done = (data) => ({ outcome: "done", data, envelope: { outcome: "done", data } });

async function run(fault) {
  const photos = new Map([
    ["1", {}],
    ["2", {}],
  ]);
  const removed = new Set();
  const rows = new Map();
  let next = 10;
  const session = {
    async tool(name, args) {
      switch (name) {
        case "get_photo_metadata":
          return done({
            photos: args.photo_ids.map((id) => ({
              photo_id: id,
              iso_speed_rating: id === "1" ? "ISO 200" : fault === "off pair" ? "ISO 800" : "ISO 6400",
            })),
          });
        case "create_virtual_copies": {
          const copy = String(next++);
          photos.set(copy, { ...photos.get(args.photo_ids[0]) });
          return done({ copies: [{ copy_photo_id: copy, master_photo_id: args.photo_ids[0] }] });
        }
        case "set_develop_settings": {
          const id = args.photo_ids[0];
          const { Sharpness, ...kept } = args.settings;
          if (fault === `missing ${id === "10" ? "reference" : "target"} setting`) {
            photos.set(id, { ...photos.get(id), ...kept });
            return done({ not_stored: [{ photo_id: id, keys: ["Sharpness"] }] });
          }
          photos.set(id, { ...photos.get(id), ...kept, Sharpness });
          return done({});
        }
        case "get_develop_settings": {
          const settings = photos.get(args.photo_ids[0]);
          return done({ photos: [{ settings: Object.fromEntries(args.keys.map((key) => [key, settings[key]])) }] });
        }
        case "match_photo_style": {
          const source = photos.get(args.reference_photo_id);
          const id = args.photo_ids[0];
          const carried = Object.keys(fault === "full copy" ? { ...LOOK, ...OWN } : LOOK);
          const look = Object.fromEntries(carried.map((key) => [key, source[key]]));
          if (fault !== "no look") photos.set(id, { ...photos.get(id), ...look });
          return done({ matched: 1 });
        }
        case "remove_photos_from_catalog":
          if (fault === "unknown removal")
            return { outcome: "unknown", envelope: { outcome: "unknown", error: "check selection" } };
          for (const id of args.photo_ids) removed.add(id);
          return done({ removed: args.photo_ids.length });
        default:
          throw new Error("Unexpected " + name);
      }
    },
  };
  const report = { check: (label, passed, detail) => rows.set(label, { passed, detail }) };
  await runLookOnly({ session, report }, ids);
  return { rows, removed, photos };
}

test("keeps the target's exposure, sharpening and noise reduction, gives it the look and removes its copies", async () => {
  const { rows, removed, photos } = await run();
  const look = rows.get("look only");
  assert.equal(look.passed, true, look.detail.error);
  assert.deepEqual([...removed].toSorted(), ["10", "11"]);
  assert.equal(photos.get("11").Exposure2012, 1.4);
  assert.equal(photos.get("11").Contrast2012, 30);
});

for (const fault of ["full copy", "no look", "off pair", "missing reference setting", "missing target setting"]) {
  test("fails the row and keeps the copies when " + fault, async () => {
    const { rows, removed } = await run(fault);
    const look = rows.get("look only");
    assert.equal(look.passed, false);
    assert.equal(removed.size, 0);
  });
}

test("stops after an unconfirmed removal and names it", async () => {
  await assert.rejects(run("unknown removal"), /Unconfirmed removal of copies 10, 11: check selection/);
});

test("reads the ISO number from Lightroom's formatted rating", () => {
  assert.equal(isoOf({ photo_id: "1", iso_speed_rating: "ISO 6400" }), 6400);
  assert.equal(isoOf({ photo_id: "1", iso_speed_rating: 100 }), 100);
  assert.throws(() => isoOf({ photo_id: "1" }), /photo 1 has no ISO/);
});
