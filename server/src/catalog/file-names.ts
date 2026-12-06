import { BulkFolder } from "../tools/bulk-files.js";
import { REQUEST_CANCELLED, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { BATCH_REPLY_RESERVE_MS, batchStartLimitMs, reasonOf, stoppedAt } from "../tools/input-batch.js";
import type { PluginReply } from "../tools/tool-result.js";

export interface FileNameArgs {
  file_names: string[];
  folder?: string;
}

interface Candidate {
  photo_id: string;
  [field: string]: unknown;
}

interface NameCandidates {
  file_name: string;
  candidates: Candidate[];
}

const NAMES_PER_REQUEST = 500;
const FILE_STEM = "photo-ids";
const NO_TIME_LEFT = "the time budget had no room for another lookup";
const NO_NAMES = "Plugin returned no names";

export async function resolveFileNames(
  args: FileNameArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + batchStartLimitMs(budgetMs);
  let output: BulkFolder;
  try {
    output = await BulkFolder.open(args.folder);
  } catch (error) {
    return { error: reasonOf(error), effect: "none" };
  }
  const names = args.file_names;
  const resolved: Record<string, string> = {};
  const missing: string[] = [];
  const ambiguous: Record<string, Candidate[]> = {};
  const answer = (remaining: string[], problem: string | undefined, data?: unknown) =>
    output.reply({ failed: [], notFound: [], remaining, warnings: [], problem }, data);
  let problem: string | undefined;
  let examined = 0;
  while (examined < names.length) {
    const left = deadline - performance.now();
    if (left <= 0) {
      problem = stoppedAt(names[examined], NO_TIME_LEFT);
      break;
    }
    const chunk = names.slice(examined, examined + NAMES_PER_REQUEST);
    let reply: PluginReply;
    try {
      reply = await dispatcher.call(
        "read_photos_by_file_name",
        { file_names: chunk },
        left + BATCH_REPLY_RESERVE_MS,
        options,
      );
    } catch (error) {
      reply = { error: reasonOf(error) };
    }
    if (options?.signal?.aborted) return answer(names, REQUEST_CANCELLED);
    const found = (reply.result?.data as { names?: NameCandidates[] } | undefined)?.names;
    if (reply.error !== undefined || !Array.isArray(found)) {
      problem = stoppedAt(chunk[0], reply.error ?? NO_NAMES);
      break;
    }
    for (const { file_name, candidates } of found) {
      if (candidates.length === 1) resolved[file_name] = candidates[0].photo_id;
      else if (candidates.length === 0) missing.push(file_name);
      else ambiguous[file_name] = candidates;
    }
    examined += chunk.length;
  }
  if (examined === 0) return answer(names, problem);
  try {
    await output.folder();
    if (options?.signal?.aborted) return answer(names, REQUEST_CANCELLED);
    const file = await output.write(
      FILE_STEM,
      "json",
      Buffer.from(JSON.stringify({ resolved, missing, ambiguous }, null, 2)),
    );
    return answer(names.slice(examined), problem, { folder: await output.folder(), file });
  } catch (error) {
    return answer(names, stoppedAt("the file", reasonOf(error)));
  }
}
