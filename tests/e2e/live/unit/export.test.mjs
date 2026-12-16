import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { checkOutputSettings, checkOverwrite, checkPreview, createPresetFolder } from "../lib/export-checks.mjs";
import { BUNDLED_FIXTURES_DIR } from "../lib/paths.mjs";

function scratch(t) {
  const directory = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "export-kit-")));
  t.after(() => fs.rmSync(directory, { recursive: true }));
  return directory;
}

for (const existing of ["catalog", "settings", "presets"]) {
  test(`successful export removes only its own preset folders under existing ${existing}`, (t) => {
    const catalog = scratch(t);
    const settings = path.join(catalog, "Lightroom Settings");
    const root = path.join(settings, "Export Presets");
    const parent = { catalog, settings, presets: root }[existing];
    fs.mkdirSync(parent, { recursive: true });
    const folder = createPresetFolder(root, "run");
    assert.ok(fs.statSync(folder.directory).isDirectory());
    folder.remove();
    assert.deepEqual(fs.readdirSync(parent), []);
  });
}

test("preset cleanup leaves a new neighbour in a root created by the run", (t) => {
  const root = path.join(scratch(t), "Lightroom Settings", "Export Presets");
  const folder = createPresetFolder(root, "run");
  fs.mkdirSync(path.join(root, "other"));
  folder.remove();
  assert.deepEqual(fs.readdirSync(root), ["other"]);
});

for (const problem of ["wrong refusal", "one refusal", "changed original", "job succeeded", null]) {
  test(`overwrite evidence with ${problem ?? "all steps passing"}`, async (t) => {
    const root = scratch(t);
    const preset = path.join(root, "Alias.lrtemplate");
    const destinations = [];
    const refusal = {
      outcome: "failed",
      error: "2 failed",
      failed: ["1", "2"].map((photo_id) => ({
        photo_id,
        reason: "on_existing overwrite would export into /alias, a folder of this catalog",
      })),
    };
    if (problem === "one refusal") refusal.failed.pop();
    let removed = false;
    const session = {
      async tool(name, args) {
        assert.equal(name, "export_photos");
        destinations.push(args.destination ?? args.export_preset);
        if (problem === "changed original") fs.writeFileSync(path.join(root, "originals", "first.jpg"), "damaged");
        if (args.background) return { data: { job_id: "j" } };
        return { envelope: problem === "wrong refusal" ? { outcome: "failed", error: "busy" } : refusal };
      },
      async toolOrThrow(name, args) {
        if (name === "import_photos") return { data: { imported: [{ photo_id: "1" }, { photo_id: "2" }] } };
        if (name === "get_job") {
          assert.equal(args.job_id, "j");
          return { data: { state: "finished", result: problem === "job succeeded" ? { outcome: "done" } : refusal } };
        }
        if (name === "export_photos") {
          const files = ["first.jpg", "second.jpg"].map((file, i) => {
            const output = path.join(args.destination, file);
            fs.writeFileSync(output, "new jpeg");
            return { photo_id: String(i + 1), path: output };
          });
          return { data: { files } };
        }
        assert.equal(name, "remove_photos_from_catalog");
        removed = true;
        return { data: { removed: 2 } };
      },
    };
    const run = checkOverwrite(session, root, preset);
    if (problem) {
      await assert.rejects(run);
      assert.equal(removed, false);
      assert.ok(fs.existsSync(preset));
    } else {
      await run;
      assert.equal(removed, true);
      const alias = path.join(root, "alias");
      assert.deepEqual(destinations, [alias, "/System/Volumes/Data" + path.join(root, "originals"), preset, alias]);
      assert.ok(fs.readFileSync(preset, "utf8").includes(alias));
    }
  });
}

const SAVED_RENDER_FAULTS = new Set([
  "the original exported",
  "an export route listing no effects",
  "no warning on the copy",
  "an effect left on the photo",
]);

for (const [saved, problem] of [
  ["private", null],
  ["temporary_copy", null],
  ["export", "the original exported"],
  ["export", "an export route listing no effects"],
  ["temporary_copy", "no warning on the copy"],
  ["private", "an effect left on the photo"],
  ["private", "transport error"],
  ["private", "wrong subject refusal"],
]) {
  test(`Smart Preview restores its disposable original with a ${saved} saved render and ${problem ?? "all steps passing"}`, async (t) => {
    const directory = scratch(t);
    const root = fs.mkdtempSync(path.join(directory, "lragent-preview-"));
    const original = path.join(root, "portrait.jpg");
    fs.copyFileSync(path.join(BUNDLED_FIXTURES_DIR, "portrait_cc0.jpg"), original);
    const seen = [];
    const session = {
      async photoMetadata(id) {
        if (id === "7")
          return { photo_id: id, path: original, is_virtual_copy: false, virtual_copy: { copy_photo_ids: ["8", "9"] } };
        return {
          photo_id: id,
          path: original,
          is_virtual_copy: true,
          virtual_copy: { master_photo_id: "7", copy_name: "LRAGENT preview " + (id === "8" ? "Subject" : "Upright") },
        };
      },
      async tool(tool, args) {
        assert.equal(fs.existsSync(original), false);
        seen.push(tool);
        if (problem === "transport error") throw new Error("lost reply");
        if (tool === "get_photo_detail" || tool === "get_subject_box") {
          const reason =
            tool === "get_photo_detail"
              ? "Smart Preview"
              : problem === "wrong subject refusal"
                ? "busy"
                : "The file could not be found.";
          return { outcome: "failed", envelope: { failed: [{ photo_id: args.photo_ids[0], reason }] } };
        }
        const id = args.photo_ids[0];
        const data = { photo_id: id };
        let warnings = [`Photo ${id}: Smart Preview 2560`];
        if (tool === "render_photo") {
          const savedRender = !args.develop;
          data.route = savedRender ? saved : "temporary_copy";
          data.left_on_photo =
            data.route === "export" && problem !== "an export route listing no effects"
              ? ["one Export history step", "the exported mark"]
              : savedRender && problem === "an effect left on the photo"
                ? ["the exported mark"]
                : [];
          if (data.route === "private" || (savedRender && problem === "no warning on the copy")) warnings = [];
        }
        if (tool === "export_photos") {
          const file = path.join(args.destination, "portrait.jpg");
          fs.writeFileSync(file, "jpeg");
          data.files = [{ photo_id: id, path: file }];
        }
        return {
          outcome: "done",
          data,
          image: {},
          envelope: { warnings },
        };
      },
    };
    const run = checkPreview(session, directory, "7", directory);
    if (problem) {
      await assert.rejects(run);
      if (SAVED_RENDER_FAULTS.has(problem)) assert.deepEqual(seen, ["render_photo"]);
    } else {
      await run;
      assert.deepEqual(seen, [
        "render_photo",
        "export_photos",
        "get_photo_detail",
        "render_photo",
        "apply_guided_upright",
        "get_subject_box",
      ]);
    }
    assert.ok(fs.existsSync(original));
  });
}

test("Smart Preview refuses an original that is a symbolic link before any tool runs", async (t) => {
  const directory = scratch(t);
  const root = fs.mkdtempSync(path.join(directory, "lragent-preview-"));
  const target = path.join(directory, "portrait-target.jpg");
  fs.copyFileSync(path.join(BUNDLED_FIXTURES_DIR, "portrait_cc0.jpg"), target);
  const original = path.join(root, "portrait.jpg");
  fs.symlinkSync(target, original);
  const seen = [];
  const session = {
    async photoMetadata(id) {
      return { photo_id: id, path: original, is_virtual_copy: false, virtual_copy: { copy_photo_ids: [] } };
    },
    async tool(tool) {
      seen.push(tool);
      return { outcome: "done", data: {}, envelope: { warnings: [] } };
    },
  };
  await assert.rejects(checkPreview(session, directory, "7", directory), { code: "ELOOP" });
  assert.deepEqual(seen, []);
});

test("Smart Preview refuses an original that is a FIFO without waiting for a writer", (t) => {
  const directory = scratch(t);
  const root = fs.mkdtempSync(path.join(directory, "lragent-preview-"));
  const original = path.join(root, "portrait.jpg");
  assert.equal(spawnSync("mkfifo", [original]).status, 0);
  const check = [
    `import { checkPreview } from ${JSON.stringify(new URL("../lib/export-checks.mjs", import.meta.url).href)};`,
    `const session = { photoMetadata: async (id) => id === "7" ? { photo_id: id, path: ${JSON.stringify(original)}, is_virtual_copy: false, virtual_copy: { copy_photo_ids: ["8"] } } : process.exit(4) };`,
    `await checkPreview(session, ${JSON.stringify(directory)}, "7", ${JSON.stringify(directory)}).then(`,
    `  () => process.exit(2),`,
    `  (error) => process.exit(error.code === "ERR_ASSERTION" ? 0 : 3),`,
    `);`,
  ].join("\n");
  const result = spawnSync(process.execPath, ["--input-type=module", "-e", check], { timeout: 5000 });
  assert.equal(result.signal, null, "checkPreview waited on the FIFO");
  assert.equal(result.status, 0, result.stderr.toString());
});

for (const problem of ["unrelated error", "unexpected file", "empty SDR", null]) {
  test(`preset and format checks with ${problem ?? "all steps passing"}`, async () => {
    const presets = [];
    const run = checkOutputSettings(
      (...args) => presets.push(args),
      async (args) => {
        if (args.export_preset === "SDR")
          return { result: { outcome: "done" }, files: problem === "empty SDR" ? [] : ["sdr.jpg"] };
        const error = args.export_preset ? "HDR preset" : args.quality ? "quality" : "width";
        return {
          result: { outcome: "failed", envelope: { error: problem === "unrelated error" ? "busy" : error } },
          files: problem === "unexpected file" ? ["bad.jpg"] : [],
        };
      },
    );
    if (problem) await assert.rejects(run);
    else {
      await run;
      assert.deepEqual(presets[0], ["Default HDR", 'format = "JPEG", enableHDRDisplay = true', { plain: true }]);
    }
  });
}
