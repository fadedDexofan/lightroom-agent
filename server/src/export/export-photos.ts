import { Worker } from "node:worker_threads";
import { CATALOG_OVERWRITE_REFUSAL } from "./export-settings.js";
import { PluginNotSentError, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { storedRows } from "../develop/develop-write.js";
import type { Input, PluginReply } from "../tools/tool-result.js";

export interface ExportPhotosArgs {
  photo_ids: Input[];
  [setting: string]: unknown;
}

interface ExportFolders {
  destinations: Record<string, string>;
  catalog_folders: string[];
}

type FolderStat = { identity: string } | { error: string } | { missing: true };
type OverwriteCheck = { destination: string } | { reason: string };

const MAX_STAT_WORKERS = 2;
let activeStatWorkers = 0;
const STAT_SCRIPT = `
  const { parentPort, workerData } = require("node:worker_threads");
  const { statSync } = require("node:fs");
  for (const folder of workerData) {
    let result;
    try {
      const { dev, ino } = statSync(folder, { bigint: true });
      result = { identity: dev + ":" + ino };
    } catch (error) {
      result = error.code === "ENOENT" ? { missing: true } : { error: String(error) };
    }
    parentPort.postMessage([folder, result]);
  }
`;

async function folderStats(folders: string[]) {
  if (activeStatWorkers >= MAX_STAT_WORKERS) return;
  return new Promise<Map<string, FolderStat>>((resolve, reject) => {
    const worker = new Worker(STAT_SCRIPT, { eval: true, workerData: folders, execArgv: [] });
    activeStatWorkers++;
    const stats = new Map<string, FolderStat>();
    const collect = ([folder, stat]: [string, FolderStat]) => stats.set(folder, stat);
    const timer = setTimeout(() => {
      worker.off("message", collect);
      resolve(stats);
      void worker.terminate();
      worker.unref();
    }, 5_000);
    worker.on("message", collect);
    worker.once("error", reject);
    worker.once("exit", (code) => {
      activeStatWorkers--;
      clearTimeout(timer);
      if (code === 0 && stats.size === folders.length) resolve(stats);
      else reject();
    });
  }).catch(() => {
    throw new PluginNotSentError("Could not run the overwrite folder check; nothing was written");
  });
}

async function overwriteChecks({ destinations, catalog_folders }: ExportFolders) {
  const folders = new Set([...Object.values(destinations), ...catalog_folders]);
  const stats = await folderStats([...folders]);
  const spellings = new Set(catalog_folders);
  const identities = new Set<string>();
  let unresolved: string | undefined;
  for (const folder of spellings) {
    const stat = stats?.get(folder);
    if (!stat) unresolved ??= folder;
    else if ("identity" in stat) identities.add(stat.identity);
  }
  const checks: Record<string, OverwriteCheck> = {};
  for (const [id, destination] of Object.entries(destinations)) {
    const stat = stats?.get(destination);
    if (spellings.has(destination) || (stat && "identity" in stat && identities.has(stat.identity))) {
      checks[id] = { reason: CATALOG_OVERWRITE_REFUSAL.replace("%s", () => destination) };
    } else if (unresolved !== undefined && (!stats || (stat && "identity" in stat))) {
      checks[id] = {
        reason: `Could not confirm ${destination} is not a catalog folder in time (no answer for ${unresolved}); retry export_photos`,
      };
    } else if (!stat || "error" in stat) {
      const reason = stat ? stat.error : "stat timed out";
      checks[id] = { reason: `Could not check overwrite destination ${destination}: ${reason}` };
    } else {
      checks[id] = { destination };
    }
  }
  return { overwrite_checks: checks, checked_catalog_folders: catalog_folders };
}

function needsHdrModes(reply: PluginReply): boolean {
  const data = reply.result?.data as { needs_hdr_modes?: unknown } | undefined;
  return reply.error === undefined && data?.needs_hdr_modes === true;
}

export async function exportPhotos(
  args: ExportPhotosArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  let write = args;
  let remaining = budgetMs;
  if (args.on_existing === "overwrite") {
    const read = await dispatcher.call("read_export_folders", args, budgetMs, options).catch((error: unknown) => {
      throw new PluginNotSentError(`${error instanceof Error ? error.message : String(error)}; nothing was written`);
    });
    if (read.error !== undefined) return { ...read, error: `${read.error}; nothing was written`, effect: "none" };
    if (!read.result?.data) return read;
    write = { ...args, ...(await overwriteChecks(read.result.data as ExportFolders)) };
    remaining = deadline - performance.now();
  }
  const first = await dispatcher.call("write_exports", write, remaining, options);
  if (!needsHdrModes(first)) return first;
  const read = await storedRows(
    args.photo_ids,
    args.photo_ids.map(() => ["HDREditMode"]),
    dispatcher,
    deadline - performance.now(),
    options,
  );
  if ("reply" in read) throw new PluginNotSentError(read.reply.error);
  return await dispatcher.call(
    "write_exports",
    { ...write, hdr_modes: read.rows },
    deadline - performance.now(),
    options,
  );
}
