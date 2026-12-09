#!/usr/bin/env node
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { currentOpenCatalogs, isRealCatalog, lightroomPid, requireThrowawayCatalog } from "./lib/catalog-guard.mjs";
import {
  dismissBlockingModals,
  ensureLightroomFrontmost,
  openNewCatalogDialog,
  sleep,
  submitNewCatalogDialog,
} from "./lib/ax.mjs";
import {
  adoptableOpenCatalog,
  importFixtures,
  setUpCatalog,
  startSessionWhenPluginAnswers,
} from "./lib/catalog-setup.mjs";
import { absentFixtureIds, fixturesToImport, readCatalogMarker, writeCatalogMarker } from "./lib/live-catalog.mjs";
import { loadManifest, resolveSuppliedFiles, verifySample } from "./lib/manifest.mjs";
import { GENERATED_DIR, MANIFEST_PATH, SAMPLES_DIR } from "./lib/paths.mjs";

const args = process.argv.slice(2);
const option = (name, fallback) => {
  const at = args.indexOf(name);
  return at === -1 ? fallback : args[at + 1];
};
const adoptOpenCatalog = args.includes("--adopt-open-catalog");
const addMissing = args.includes("--add-missing");
const parentDirectory = path.resolve(option("--parent-dir", path.join(os.homedir(), "Documents")));
const stamp = new Date()
  .toISOString()
  .replace(/[-:.TZ]/g, "")
  .slice(0, 14);
const catalogName = option("--name", `lragent-live-${stamp}`);

const NEW_CATALOG_RELAUNCH_TIMEOUT_MS = 240_000;

async function collectFixtureFiles() {
  const manifest = loadManifest(MANIFEST_PATH);
  const files = [];
  const generated = JSON.parse(fs.readFileSync(path.join(GENERATED_DIR, "generated.json"), "utf8"));
  for (const [key, entry] of Object.entries(generated))
    files.push({ key, source: path.join(GENERATED_DIR, entry.file) });
  for (const sample of manifest.samples) files.push({ key: sample.key, source: path.join(SAMPLES_DIR, sample.file) });
  for (const supplied of await resolveSuppliedFiles(manifest)) {
    if (supplied.status === "mismatch") {
      throw new Error(
        `${supplied.key} (${supplied.from}) is ${supplied.filePath}, whose sha256 ${supplied.actual} is not the manifest's ${supplied.sha256}`,
      );
    }
    if (supplied.status === "present") {
      files.push({ key: supplied.key, source: supplied.filePath, extension: path.extname(supplied.filePath) });
    }
  }
  return { files, manifest };
}

async function assertFixturesReady(manifest) {
  for (const sample of manifest.samples) {
    const result = await verifySample(sample, SAMPLES_DIR);
    if (result.status !== "ok") throw new Error(`${sample.key} is ${result.status}; run mise run live:fixtures`);
  }
  if (!fs.existsSync(path.join(GENERATED_DIR, "generated.json"))) {
    throw new Error("generated fixtures are missing; run mise run live:fixtures");
  }
}

async function createCatalogThroughMenu(expectedCatalogPath) {
  if (lightroomPid() === null) throw new Error("Lightroom is not running; start it and bring it to the front");
  if (fs.existsSync(path.dirname(expectedCatalogPath)))
    throw new Error(`${path.dirname(expectedCatalogPath)} already exists`);
  await ensureLightroomFrontmost();
  await dismissBlockingModals();
  await openNewCatalogDialog();
  await submitNewCatalogDialog(path.basename(path.dirname(expectedCatalogPath)), path.basename(parentDirectory));
  const deadline = Date.now() + NEW_CATALOG_RELAUNCH_TIMEOUT_MS;
  while (Date.now() < deadline) {
    await sleep(3000);
    if (currentOpenCatalogs().some((open) => path.resolve(open) === expectedCatalogPath)) return;
  }
  throw new Error(`Lightroom did not open ${expectedCatalogPath} within ${NEW_CATALOG_RELAUNCH_TIMEOUT_MS / 1000}s`);
}

const { files, manifest } = await collectFixtureFiles();
await assertFixturesReady(manifest);

if (addMissing) {
  const session = await startSessionWhenPluginAnswers(() => requireThrowawayCatalog());
  try {
    const catalogPath = path.resolve(requireThrowawayCatalog());
    const marker = readCatalogMarker(catalogPath);
    const listed = Object.values(marker.fixtures ?? {}).map((fixture) => String(fixture.id));
    const absent =
      listed.length === 0 ? [] : absentFixtureIds(await session.tool("get_photo_metadata", { photo_ids: listed }));
    const missing = fixturesToImport(files, marker, absent);
    if (missing.length === 0) {
      console.log("every fixture is already in the throwaway catalog");
    } else {
      const added = await importFixtures(session, catalogPath, missing);
      writeCatalogMarker(catalogPath, { ...marker, fixtures: { ...marker.fixtures, ...added } });
      console.log(`added ${Object.keys(added).join(", ")} to ${catalogPath}`);
    }
  } finally {
    await session.stop();
  }
  process.exit(0);
}

let catalogPath;
if (adoptOpenCatalog) {
  catalogPath = adoptableOpenCatalog();
} else {
  const targetDirectory = path.join(parentDirectory, catalogName);
  catalogPath = path.join(targetDirectory, `${catalogName}.lrcat`);
  if (isRealCatalog(catalogPath)) throw new Error("the throwaway catalog must not live under the real catalog folder");
  await createCatalogThroughMenu(catalogPath);
}

await setUpCatalog(catalogPath, files, { adopt: adoptOpenCatalog });
console.log(`throwaway catalog ready: ${catalogPath}`);
