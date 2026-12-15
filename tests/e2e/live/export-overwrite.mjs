#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { checkOverwrite, createPresetFolder } from "./lib/export-checks.mjs";
import { openLiveSession } from "./lib/live-catalog.mjs";

const { session, catalogPath } = await openLiveSession();
let root, folder, preset;
try {
  const directory = fs.realpathSync(path.dirname(catalogPath));
  root = fs.mkdtempSync(path.join(directory, "lragent-overwrite-"));
  const presets = path.join(directory, "Lightroom Settings", "Export Presets");
  folder = createPresetFolder(presets, path.basename(root));
  preset = path.join(folder.directory, "Alias.lrtemplate");
  console.log("Overwrite evidence", root, preset);
  await checkOverwrite(session, root, preset);
} finally {
  await session.stop();
}
fs.unlinkSync(preset);
folder.remove();
fs.rmSync(root, { recursive: true });
console.log("PASS overwrite through a link, firmlink, preset and job, and delivery outside the catalog");
