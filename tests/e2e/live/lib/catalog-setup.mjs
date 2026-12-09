import fs from "node:fs";
import path from "node:path";
import { assertThrowawayCatalog, currentOpenCatalogs, isRealCatalog } from "./catalog-guard.mjs";
import { dismissBlockingModals, ensureLightroomFrontmost, sleep } from "./ax.mjs";
import { markerPathFor, writeCatalogMarker } from "./live-catalog.mjs";
import { McpSession } from "./mcp.mjs";

const PLUGIN_READY_TIMEOUT_MS = 180_000;

export function requireOpenCatalog(catalogPath) {
  const open = currentOpenCatalogs();
  if (open.length !== 1 || path.resolve(open[0]) !== catalogPath) {
    throw new Error(`refusing to run: expected ${catalogPath} open in Lightroom, found ${open.join(", ") || "none"}`);
  }
}

export function adoptableOpenCatalog() {
  const open = currentOpenCatalogs();
  if (open.length !== 1) throw new Error(`expected one open catalog, found ${open.length}`);
  const catalogPath = path.resolve(open[0]);
  if (isRealCatalog(catalogPath)) throw new Error(`refusing to adopt the real catalog ${catalogPath}`);
  if (fs.existsSync(markerPathFor(catalogPath))) throw new Error(`${catalogPath} is already set up`);
  return catalogPath;
}

export async function startSessionWhenPluginAnswers(requireCatalog) {
  const deadline = Date.now() + PLUGIN_READY_TIMEOUT_MS;
  let lastError = null;
  while (Date.now() < deadline) {
    requireCatalog();
    await ensureLightroomFrontmost();
    const dismissed = await dismissBlockingModals();
    for (const entry of dismissed) console.log(`dismissed "${entry.title}" with ${entry.button}: ${entry.text}`);
    const session = new McpSession();
    try {
      await session.start();
    } catch (error) {
      lastError = error;
      await session.stop();
      await sleep(3000);
      continue;
    }
    try {
      requireCatalog();
      return session;
    } catch (error) {
      await session.stop();
      throw error;
    }
  }
  throw new Error(
    `plugin did not answer (${lastError?.message}); open Plug-in Manager, Stop Server, Start Server, rerun with --adopt-open-catalog`,
  );
}

export async function importFixtures(session, catalogPath, files) {
  const imagesDirectory = path.join(path.dirname(catalogPath), "images");
  fs.mkdirSync(imagesDirectory, { recursive: true });
  const fixtures = {};
  for (const { key, source, extension } of files) {
    requireOpenCatalog(catalogPath);
    const fileName = extension ? `${key}${extension}` : path.basename(source);
    const target = path.join(imagesDirectory, fileName);
    fs.copyFileSync(source, target);
    const imported = await session.toolOrThrow("import_photos", { source_path: target }, { timeoutMs: 180_000 });
    if (imported.data.imported !== 1)
      throw new Error(`${key}: import_photos reported ${JSON.stringify(imported.data)}`);
    const found = await session.toolOrThrow("search_photos", { filename: fileName, limit: 10 });
    const match = found.data.photos.find((photo) => photo.filename === fileName);
    if (!match) throw new Error(`${key}: ${fileName} not found after import`);
    fixtures[key] = { id: match.photo_id, file: fileName, path: target };
    console.log(`${key}: photo ${match.photo_id}`);
  }
  return fixtures;
}

export async function setUpCatalog(catalogPath, files, { adopt }) {
  const requireCatalog = () => requireOpenCatalog(catalogPath);
  const session = await startSessionWhenPluginAnswers(requireCatalog);
  try {
    if (adopt) {
      const existing = await session.toolOrThrow("search_photos", { limit: 1 });
      if ((existing.data.photos ?? []).length > 0)
        throw new Error("refusing to adopt a catalog that already holds photos");
      requireCatalog();
    }
    writeCatalogMarker(catalogPath, { createdAt: new Date().toISOString(), catalogPath, fixtures: {} });
    assertThrowawayCatalog(currentOpenCatalogs());
    const fixtures = await importFixtures(session, catalogPath, files);
    writeCatalogMarker(catalogPath, { createdAt: new Date().toISOString(), catalogPath, fixtures });
  } finally {
    await session.stop();
  }
}
