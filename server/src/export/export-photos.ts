import { PluginNotSentError, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { storedRows } from "../develop/develop-write.js";
import type { Input, PluginReply } from "../tools/tool-result.js";

export interface ExportPhotosArgs {
  photo_ids: Input[];
  [setting: string]: unknown;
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
  const first = await dispatcher.call("write_exports", args, budgetMs, options);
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
    { ...args, hdr_modes: read.rows },
    deadline - performance.now(),
    options,
  );
}
