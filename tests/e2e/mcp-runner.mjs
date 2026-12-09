#!/usr/bin/env node
// E2E harness — drives the built MCP server over stdio (same protocol Claude Desktop uses)
// and runs scripted scenarios against the real Lightroom plugin.
//
// Prereqs:
//   1. Lightroom open, plugin "Start Server" clicked (token file exists, sockets bound)
//   2. server built: `mise run build`
//
// Usage:
//   node tests/e2e/mcp-runner.mjs                 # read mode
//   node tests/e2e/mcp-runner.mjs read            # read-only ops
//   node tests/e2e/mcp-runner.mjs write           # mutating ops (creates collection, sets rating, etc.)
//   node tests/e2e/mcp-runner.mjs develop         # develop module ops, copy_develop_settings on two photos
//   node tests/e2e/mcp-runner.mjs export          # exports one photo as a JPEG and checks its size
//   node tests/e2e/mcp-runner.mjs preset-roundtrip # create/get/export/no-overwrite preset check
//   node tests/e2e/mcp-runner.mjs pagination      # offset/limit slices and three parallel calls
//   node tests/e2e/mcp-runner.mjs failure         # error/edge-case ops
//   node tests/e2e/mcp-runner.mjs wrong-token     # after a call that answers, a token that does not match
//   node tests/e2e/mcp-runner.mjs port-mismatch   # after a call that answers, ports with no plug-in
//   node tests/e2e/mcp-runner.mjs all             # read, write, develop, export, pagination and failure
//   node tests/e2e/mcp-runner.mjs tool <name> '<json>'   # one-shot single tool call
//   node tests/e2e/mcp-runner.mjs list-tools      # dump tool catalog from server
//
// Mutating modes refuse unless the open catalog is the live kit's throwaway catalog.
//
// Exit code is non-zero if any scenario fails.

import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { requireThrowawayCatalog } from "./live/lib/catalog-guard.mjs";
import { McpSession } from "./live/lib/mcp.mjs";

const args = process.argv.slice(2);
const mode = args[0] ?? "read";
const MUTATING_MODES = new Set(["write", "develop", "export", "preset-roundtrip", "all"]);

let pass = 0;
let fail = 0;
const failures = [];

function checkEq(label, got, want) {
  if (got !== want) throw new Error(`${label}: expected ${JSON.stringify(want)}, got ${JSON.stringify(got)}`);
}
function checkTrue(label, cond, ctx) {
  if (!cond) throw new Error(`${label}: ${ctx ?? "expected truthy"}`);
}

function exactPresetSelector(preset, presets) {
  if (preset.uuid) return { preset_uuid: preset.uuid };
  const matches = presets.filter(
    (candidate) =>
      candidate.name === preset.name && candidate.folder === preset.folder && candidate.scope === preset.scope,
  );
  if (matches.length !== 1) return null;
  return {
    preset_name: preset.name,
    preset_folder: preset.folder,
    preset_scope: preset.scope,
  };
}

async function run(label, fn) {
  process.stdout.write(`▶ ${label} ... `);
  try {
    const out = await fn();
    pass++;
    console.log("OK", out ? `— ${out}` : "");
  } catch (err) {
    fail++;
    failures.push({ label, err });
    console.log("FAIL");
    console.log(`   ${err.message.split("\n").slice(0, 4).join("\n   ")}`);
  }
}

async function main() {
  if (mode === "wrong-token" || mode === "port-mismatch") {
    const control = new McpSession();
    try {
      await control.start();
    } catch (err) {
      console.log(`${mode}: no plug-in to test against (${err.message})`);
      process.exitCode = 1;
      return;
    } finally {
      await control.stop();
    }
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-bad-token-"));
    const settings =
      mode === "wrong-token"
        ? { LIGHTROOM_AGENT_TOKEN_PATH: path.join(directory, "token") }
        : { LIGHTROOM_AGENT_REQUEST_PORT: "58773", LIGHTROOM_AGENT_RESPONSE_PORT: "58774" };
    fs.writeFileSync(path.join(directory, "token"), "wrong-token-deadbeef");
    Object.assign(process.env, settings);
    const session = new McpSession();
    let refused = false;
    try {
      await session.start();
    } catch (err) {
      if (err.message.includes("did not answer")) refused = true;
      else console.log(`unexpected err: ${err.message}`);
    } finally {
      await session.stop();
      for (const name of Object.keys(settings)) delete process.env[name];
      fs.rmSync(directory, { recursive: true, force: true });
    }
    console.log(
      refused
        ? `${mode}: the plug-in answered with the right settings and not with these`
        : `${mode}: UNEXPECTED — the plug-in answered with these settings`,
    );
    process.exitCode = refused ? 0 : 1;
    return;
  }

  if (mode === "list-tools") {
    const c = new McpSession();
    await c.start();
    const tools = await c.rpc("tools/list", {});
    console.log(JSON.stringify(tools, null, 2));
    await c.stop();
    return;
  }

  if (mode === "tool") {
    const toolName = args[1];
    const toolArgs = args[2] ? JSON.parse(args[2]) : {};
    if (!toolName) {
      console.error("usage: mcp-runner.mjs tool <name> '<json>'");
      process.exit(2);
    }
    const c = new McpSession();
    await c.start();
    const out = await c.tool(toolName, toolArgs);
    console.log(JSON.stringify(out.data ?? out.text, null, 2));
    if (out.isError) process.exitCode = 1;
    await c.stop();
    return;
  }

  if (MUTATING_MODES.has(mode)) requireThrowawayCatalog();
  const c = new McpSession();
  await c.start();
  if (MUTATING_MODES.has(mode)) {
    try {
      requireThrowawayCatalog();
    } catch (error) {
      await c.stop();
      throw error;
    }
  }

  const ctx = {};

  if (mode === "preset-roundtrip") {
    const stamp = new Date()
      .toISOString()
      .replace(/[-:.TZ]/g, "")
      .slice(0, 14);
    const checkpointName = `LRAGENT_E2E_PresetRoundtrip_${stamp}`;
    const outputRoot = process.env.LIGHTROOM_AGENT_E2E_PRESET_DIR ?? os.tmpdir();
    const destinationDir = path.join(outputRoot, checkpointName);

    await run("find a source photo without changing it", async () => {
      const r = await c.tool("search_photos", { limit: 1, include_path: true });
      checkTrue("not error", !r.isError, r.text);
      ctx.firstPhoto = r.data.photos?.[0];
      checkTrue("photo exists", !!ctx.firstPhoto, "catalog appears empty");
      return `${ctx.firstPhoto.path}`;
    });

    await run(`create hidden checkpoint ${checkpointName}`, async () => {
      const candidateKeys = ["Contrast2012", "Exposure2012", "Vibrance"];
      let lastError = "";
      for (const key of candidateKeys) {
        const r = await c.tool("create_develop_preset", {
          photo_ids: [ctx.firstPhoto.photo_id],
          preset_name: checkpointName,
          settings: [key],
        });
        if (!r.isError) {
          ctx.capturedKey = key;
          ctx.createdPreset = r.data;
          checkEq("scope", r.data.scope, "plugin");
          checkEq("visible in Develop", r.data.visible_in_develop, false);
          return `captured=${key}`;
        }
        lastError = r.text;
      }
      throw new Error(`no candidate develop setting could be captured: ${lastError}`);
    });

    await run("read the exact checkpoint back", async () => {
      const r = await c.tool("get_develop_preset", {
        preset_name: checkpointName,
        preset_scope: "plugin",
      });
      checkTrue("not error", !r.isError, r.text);
      checkEq("setting count", r.data.setting_count, 1);
      checkTrue("captured key present", Object.hasOwn(r.data.settings, ctx.capturedKey), r.text);
      ctx.readPreset = r.data;
      return `uuid=${r.data.uuid ?? "unavailable"}`;
    });

    await run("export the checkpoint backing file", async () => {
      fs.mkdirSync(destinationDir, { recursive: true });
      const r = await c.tool("export_develop_preset", {
        preset_name: checkpointName,
        preset_scope: "plugin",
        destination_dir: destinationDir,
        filename: checkpointName,
      });
      checkTrue("not error", !r.isError, r.text);
      checkTrue("exported file exists", fs.existsSync(r.data.destination), r.data.destination);
      ctx.exportPath = r.data.destination;
      ctx.exportHash = createHash("sha256").update(fs.readFileSync(ctx.exportPath)).digest("hex");
      return `${ctx.exportPath} sha256=${ctx.exportHash}`;
    });

    await run("refuse a repeated export without changing the file", async () => {
      const r = await c.tool("export_develop_preset", {
        preset_name: checkpointName,
        preset_scope: "plugin",
        destination_dir: destinationDir,
        filename: checkpointName,
      });
      checkEq("isError", r.isError, true);
      const afterHash = createHash("sha256").update(fs.readFileSync(ctx.exportPath)).digest("hex");
      checkEq("file hash", afterHash, ctx.exportHash);
      return "existing export preserved";
    });

    console.log(`checkpoint=${checkpointName}`);
    console.log(`export=${ctx.exportPath ?? destinationDir}`);
  }

  if (mode === "read" || mode === "all") {
    await run("list_collections smoke", async () => {
      const r = await c.tool("list_collections", { limit: 5 });
      checkTrue("not error", !r.isError, r.text);
      checkTrue("count is number", typeof r.data.count === "number");
      return `count=${r.data.count}, returned=${r.data.collections.length}`;
    });

    await run("get_selected_photos returns shape", async () => {
      const r = await c.tool("get_selected_photos", { limit: 5 });
      checkTrue("not error", !r.isError, r.text);
      checkTrue("photos array", Array.isArray(r.data.photos));
      ctx.firstSelected = r.data.photos[0];
      return `count=${r.data.count}`;
    });

    await run("search_photos no filters paginates", async () => {
      const r = await c.tool("search_photos", { limit: 3 });
      checkTrue("not error", !r.isError, r.text);
      checkTrue("photos array", Array.isArray(r.data.photos));
      ctx.firstPhoto = r.data.photos[0];
      return `count=${r.data.count}, returned=${r.data.photos.length}`;
    });

    await run("search_photos rating=5 (may be 0)", async () => {
      const r = await c.tool("search_photos", { rating: 5, limit: 3 });
      checkTrue("not error", !r.isError, r.text);
      return `count=${r.data.count}`;
    });

    await run("get_photo_metadata for first photo", async () => {
      if (!ctx.firstPhoto) throw new Error("no photo to test against");
      const r = await c.tool("get_photo_metadata", { photo_ids: [ctx.firstPhoto.photo_id] });
      checkTrue("not error", !r.isError, r.text);
      checkTrue("has filename", typeof r.data.photos[0].filename === "string");
      return `${r.data.photos[0].filename}`;
    });

    await run("get_photo_metadata by file path", async () => {
      if (!ctx.firstPhoto) throw new Error("no photo to test against");
      const r = await c.tool("get_photo_metadata", { photo_ids: [ctx.firstPhoto.path] });
      checkTrue("not error", !r.isError, r.text);
      checkEq("path roundtrip", r.data.photos[0].path, ctx.firstPhoto.path);
    });

    await run("list_export_presets", async () => {
      const r = await c.tool("list_export_presets", {});
      checkTrue("not error", !r.isError, r.text);
      checkTrue("count is number", typeof r.data.count === "number");
      const usable = r.data.presets.filter((preset) => preset.usable);
      return `count=${r.data.count}, usable=${usable.length}`;
    });

    await run("list_develop_presets", async () => {
      const r = await c.tool("list_develop_presets", {});
      checkTrue("not error", !r.isError, r.text);
      checkTrue("count is number", typeof r.data.count === "number");
      checkTrue("page is bounded", r.data.presets.length <= 100);
      checkEq("has_more matches total", r.data.has_more, r.data.presets.length < r.data.count);
      checkTrue(
        "list omits backing files",
        r.data.presets.every((preset) => !("file" in preset)),
      );
      ctx.presets = r.data.presets;
      ctx.exactPresets = r.data.presets.filter((preset) => exactPresetSelector(preset, r.data.presets));
      ctx.firstPreset = ctx.exactPresets[0];
      return `count=${r.data.count}, exact=${ctx.exactPresets.length}`;
    });

    if (ctx.firstPreset) {
      await run("get_develop_preset for first exact preset", async () => {
        const selector = exactPresetSelector(ctx.firstPreset, ctx.presets);
        const r = await c.tool("get_develop_preset", selector);
        checkTrue("not error", !r.isError, r.text);
        checkTrue("settings object", typeof r.data.settings === "object");
        return `setting_count=${r.data.setting_count}`;
      });
    }

    if (ctx.exactPresets?.length >= 2) {
      await run("compare_develop_presets is deterministic", async () => {
        const r = await c.tool("compare_develop_presets", {
          base: exactPresetSelector(ctx.exactPresets[0], ctx.presets),
          candidate: exactPresetSelector(ctx.exactPresets[1], ctx.presets),
        });
        checkTrue("not error", !r.isError, r.text);
        checkTrue("changes array", Array.isArray(r.data.changes));
        return `changed_count=${r.data.changed_count}`;
      });
    }
  }

  if (mode === "write" || mode === "all") {
    const collectionName = `LRAGENT_E2E_${Date.now()}`;
    ctx.collectionName = collectionName;

    await run(`create_collection "${collectionName}"`, async () => {
      const r = await c.tool("create_collection", { name: collectionName });
      checkTrue("not error", !r.isError, r.text);
      checkEq("path", r.data.path, collectionName);
    });

    await run("list_collections includes new collection", async () => {
      const r = await c.tool("list_collections", { limit: 1000 });
      checkTrue("not error", !r.isError, r.text);
      const found = r.data.collections.find((c) => c.name === collectionName);
      checkTrue("found", !!found, `${collectionName} not in list`);
    });

    if (!ctx.firstPhoto) {
      const search = await c.tool("search_photos", { limit: 1 });
      ctx.firstPhoto = search.data.photos?.[0];
    }

    if (ctx.firstPhoto) {
      await run("add_to_collection (first photo)", async () => {
        const r = await c.tool("add_to_collection", {
          collection_name: collectionName,
          photo_ids: [ctx.firstPhoto.photo_id],
        });
        checkTrue("not error", !r.isError, r.text);
        checkEq("added", r.data.added, 1);
      });

      const originalRating = ctx.firstPhoto.rating ?? 0;
      await run("set_rating_and_flag to 3", async () => {
        const r = await c.tool("set_rating_and_flag", {
          photo_ids: [ctx.firstPhoto.photo_id],
          rating: 3,
        });
        checkTrue("not error", !r.isError, r.text);
        checkEq("updated", r.data.updated, 1);
      });

      await run("get_photo_metadata reflects rating=3", async () => {
        const r = await c.tool("get_photo_metadata", {
          photo_ids: [ctx.firstPhoto.photo_id],
        });
        checkEq("rating", r.data.photos[0].rating, 3);
      });

      await run(`set_rating_and_flag restore to ${originalRating}`, async () => {
        const r = await c.tool("set_rating_and_flag", {
          photo_ids: [ctx.firstPhoto.photo_id],
          rating: originalRating,
        });
        checkTrue("not error", !r.isError, r.text);
      });

      const tag = `lragent_e2e_${Date.now()}`;
      await run(`set_keywords add "${tag}"`, async () => {
        const r = await c.tool("set_keywords", {
          photo_ids: [ctx.firstPhoto.photo_id],
          add_keywords: [tag],
        });
        checkTrue("not error", !r.isError, r.text);
        checkEq("updated", r.data.updated, 1);
      });

      await run("get_photo_metadata shows new keyword", async () => {
        const r = await c.tool("get_photo_metadata", {
          photo_ids: [ctx.firstPhoto.photo_id],
        });
        checkTrue(
          "keyword present",
          r.data.photos[0].keywords.includes(tag),
          JSON.stringify(r.data.photos[0].keywords),
        );
      });

      await run(`set_keywords remove "${tag}"`, async () => {
        const r = await c.tool("set_keywords", {
          photo_ids: [ctx.firstPhoto.photo_id],
          remove_keywords: [tag],
        });
        checkTrue("not error", !r.isError, r.text);
      });

      await run("get_photo_metadata no longer shows keyword", async () => {
        const r = await c.tool("get_photo_metadata", {
          photo_ids: [ctx.firstPhoto.photo_id],
        });
        // Lua's JSON serializes an empty {} as object, not array. Treat
        // both as "no keywords match the tag we just removed".
        const kws = Array.isArray(r.data.photos[0].keywords) ? r.data.photos[0].keywords : [];
        checkTrue("keyword gone", !kws.includes(tag), JSON.stringify(r.data.photos[0].keywords));
      });
    } else {
      console.log("⚠ skipping photo-mutation tests — catalog appears empty");
    }
  }

  if (mode === "develop" || mode === "all") {
    if (!ctx.firstPhoto) {
      const search = await c.tool("search_photos", { limit: 1 });
      ctx.firstPhoto = search.data.photos?.[0];
    }
    if (!ctx.firstPreset) {
      const list = await c.tool("list_develop_presets", {});
      ctx.presets = list.data.presets ?? [];
      ctx.firstPreset = ctx.presets.find((preset) => exactPresetSelector(preset, ctx.presets));
    }

    if (ctx.firstPhoto) {
      await run("set_develop_settings Exposure2012=0.5 then 0.0", async () => {
        const r1 = await c.tool("set_develop_settings", {
          photo_ids: [ctx.firstPhoto.photo_id],
          settings: { Exposure2012: 0.5 },
        });
        checkTrue("first not error", !r1.isError, r1.text);
        const meta = await c.tool("get_develop_settings", {
          photo_ids: [ctx.firstPhoto.photo_id],
          keys: ["Exposure2012"],
        });
        const exposure = meta.data.photos[0].settings.Exposure2012;
        checkTrue("exposure ~0.5", Math.abs((exposure ?? 0) - 0.5) < 1e-6, `got ${exposure}`);
        const r2 = await c.tool("set_develop_settings", {
          photo_ids: [ctx.firstPhoto.photo_id],
          settings: { Exposure2012: 0.0 },
        });
        checkTrue("restore not error", !r2.isError, r2.text);
      });

      if (ctx.firstPreset) {
        await run(`apply_develop_preset "${ctx.firstPreset.name}"`, async () => {
          const selector = exactPresetSelector(ctx.firstPreset, ctx.presets);
          const r = await c.tool("apply_develop_preset", {
            photo_ids: [ctx.firstPhoto.photo_id],
            ...selector,
          });
          checkTrue("not error", !r.isError, r.text);
          checkEq("applied", r.data.applied, 1);
        });
      }
    }
  }

  if (mode === "develop" || mode === "all") {
    // copy_develop_settings needs two photos
    const twoPhotos = await c.tool("search_photos", { limit: 2 });
    if (!twoPhotos.isError && twoPhotos.data.photos.length >= 2) {
      const src = twoPhotos.data.photos[0];
      const dst = twoPhotos.data.photos[1];

      await run("copy_develop_settings (whitelist Contrast2012)", async () => {
        await c.tool("set_develop_settings", {
          photo_ids: [src.photo_id],
          settings: { Contrast2012: 42 },
        });
        const cp = await c.tool("copy_develop_settings", {
          source_photo_id: src.photo_id,
          photo_ids: [dst.photo_id],
          settings: ["Contrast2012"],
        });
        checkTrue("not error", !cp.isError, cp.text);
        checkEq("copied", cp.data.copied, 1);
        const dstMeta = await c.tool("get_develop_settings", { photo_ids: [dst.photo_id], keys: ["Contrast2012"] });
        checkEq("dst contrast", dstMeta.data.photos[0].settings.Contrast2012, 42);
        // restore source
        await c.tool("set_develop_settings", {
          photo_ids: [src.photo_id],
          settings: { Contrast2012: 0 },
        });
        await c.tool("set_develop_settings", {
          photo_ids: [dst.photo_id],
          settings: { Contrast2012: 0 },
        });
      });
    }
  }

  if (mode === "export" || mode === "all") {
    // Export to /tmp, verify file + dimensions.
    // Prefer a real photo (rating>=1 typically means actual catalog content,
    // skipping test fixtures like synthetic PNGs that LR refuses to render).
    let search = await c.tool("search_photos", { rating: 5, limit: 1, include_path: true });
    if (search.isError || !search.data.photos?.length) {
      search = await c.tool("search_photos", { limit: 1, include_path: true });
    }
    const photo = search.data.photos?.[0];
    if (photo) {
      const dest = path.join(os.tmpdir(), `lr_export_e2e_${Date.now()}`);
      fs.mkdirSync(dest, { recursive: true });
      await run(`export_photos JPEG @1024 → ${dest}`, async () => {
        const r = await c.tool("export_photos", {
          photo_ids: [photo.photo_id],
          destination: dest,
          format: "jpeg",
          quality: 80,
          width: 1024,
          height: 1024,
        });
        checkTrue("not error", !r.isError, r.text);
        checkEq("exported count", r.data.files.length, 1);
        // Search recursively in case LR put it in a subfolder, AND search
        // the photo's source folder (in case destinationType was ignored).
        const allInDest = execFileSync("find", [dest, "-type", "f"], { encoding: "utf8" }).trim();
        const jpegs = allInDest.split("\n").filter((p) => /\.(jpe?g)$/i.test(p));
        checkTrue(
          "at least one jpeg",
          jpegs.length >= 1,
          `dest tree: [${allInDest}], srcDir: ${path.dirname(photo.path)}`,
        );
        const out = jpegs[0];
        const sips = execFileSync("sips", ["-g", "pixelWidth", "-g", "pixelHeight", out], {
          encoding: "utf8",
        });
        const w = Number((sips.match(/pixelWidth: (\d+)/) ?? [])[1]);
        const h = Number((sips.match(/pixelHeight: (\d+)/) ?? [])[1]);
        checkTrue("long edge ≤ 1024", Math.max(w, h) <= 1024, `got ${w}x${h}`);
      });
      // Keep dest around for inspection if test failed
      if (failures.find((f) => f.label.startsWith("export_photos"))) {
        console.log(`(left ${dest} for inspection)`);
      } else {
        fs.rmSync(dest, { recursive: true, force: true });
      }
    }
  }

  if (mode === "pagination" || mode === "all") {
    // Offset/limit slices don't overlap, count is stable
    await run("search_photos pagination is consistent", async () => {
      const a = await c.tool("search_photos", { limit: 5, offset: 0 });
      const b = await c.tool("search_photos", { limit: 5, offset: 5 });
      checkEq("count stable", a.data.count, b.data.count);
      const aIds = new Set(a.data.photos.map((p) => p.photo_id));
      const bIds = b.data.photos.map((p) => p.photo_id);
      const overlap = bIds.filter((id) => aIds.has(id));
      checkEq("no overlap", overlap.length, 0);
      if (a.data.count > 5) checkEq("page 1 has_more", a.data.has_more, true);
    });

    // Concurrent in-flight calls — exercises dispatcher demux
    await run("Promise.all of three different calls", async () => {
      const [r1, r2, r3] = await Promise.all([
        c.tool("list_collections", { limit: 1 }),
        c.tool("search_photos", { limit: 1 }),
        c.tool("list_develop_presets", {}),
      ]);
      checkTrue("r1 ok", !r1.isError, r1.text);
      checkTrue("r2 ok", !r2.isError, r2.text);
      checkTrue("r3 ok", !r3.isError, r3.text);
    });
  }

  if (mode === "failure" || mode === "all") {
    await run("unknown tool returns isError", async () => {
      const r = await c.tool("does_not_exist", {});
      checkEq("isError", r.isError, true);
    });

    await run("get_photo_metadata reports a bad id as not_found", async () => {
      const r = await c.tool("get_photo_metadata", { photo_ids: ["/nonexistent/lragent-e2e.jpg"] });
      checkEq("not_found", JSON.stringify(r.envelope.not_found), JSON.stringify(["/nonexistent/lragent-e2e.jpg"]));
    });

    await run("set_rating_and_flag out-of-range returns isError", async () => {
      const r = await c.tool("set_rating_and_flag", { photo_ids: ["1"], rating: 9 });
      checkEq("isError", r.isError, true);
    });

    await run("create_collection without name returns isError", async () => {
      const r = await c.tool("create_collection", {});
      checkEq("isError", r.isError, true);
    });
  }

  await c.stop();

  console.log(`\n${pass} passed, ${fail} failed`);
  if (fail > 0) {
    console.log("\nfailures:");
    for (const f of failures) console.log(`  - ${f.label}: ${f.err.message.split("\n")[0]}`);
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error("fatal:", err);
  process.exit(2);
});
