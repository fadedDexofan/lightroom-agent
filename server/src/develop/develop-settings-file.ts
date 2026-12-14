import { BulkFolder } from "../tools/bulk-files.js";
import { PluginNotSentError, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { batchItemOf, inputBatch, oncePerPhoto, reasonOf, stoppedAt, type BatchItem } from "../tools/input-batch.js";
import type { Input, PluginReply, ReplyParts } from "../tools/tool-result.js";

export interface DevelopSettingsFileArgs {
  photo_ids: Input[];
  keys?: string[];
  folder?: string;
}

interface SettingsRow {
  photo_id: string;
  settings: Record<string, unknown>;
  absent: string[];
  unavailable?: string[];
}

interface KeyList {
  photo_id: string;
  keys: { name: string }[];
}

const FILE_STEM = "develop-settings";

function rowOf<T>(input: Input, response: PluginReply): BatchItem<T> {
  return batchItemOf(input, response, "settings", (data) => (data as { photos?: T[] } | undefined)?.photos?.[0]);
}

type SettingsRead = (params: { photo_ids: Input[]; keys?: string[] }, timeoutMs: number) => Promise<PluginReply>;
type ReadRow = SettingsRow & Pick<ReplyParts, "problem" | "warnings">;

async function readSettings(
  send: SettingsRead,
  input: Input,
  keys: string[] | undefined,
  timeoutMs: number,
  written: (photoId: string) => boolean,
): Promise<BatchItem<ReadRow> | { repeated: Input }> {
  const started = performance.now();
  const left = () => timeoutMs - (performance.now() - started);
  const read = async (photo: Input, names: string[]) => {
    const reply = await send({ photo_ids: [photo], keys: names }, left());
    const row = rowOf<SettingsRow>(input, reply);
    if (!("value" in row)) return row;
    const { problem, warnings } = reply.result ?? {};
    return { value: { ...row.value, problem, warnings } };
  };
  if (keys) return read(input, keys);
  const listed = rowOf<KeyList>(input, await send({ photo_ids: [input] }, left()));
  if (!("value" in listed)) return listed;
  if (written(listed.value.photo_id)) return { repeated: input };
  return read(
    listed.value.photo_id,
    listed.value.keys.map((key) => key.name),
  );
}

export async function getDevelopSettingsFile(
  args: DevelopSettingsFileArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const started = performance.now();
  let output: BulkFolder;
  try {
    output = await BulkFolder.open(args.folder);
  } catch (error) {
    return { error: reasonOf(error), effect: "none" };
  }
  let dispatched = false;
  const warnings = new Set<string>();
  const problems = new Set<string>();
  const send: SettingsRead = (params, timeoutMs) =>
    dispatcher.call("get_develop_settings", params, timeoutMs, options).then(
      (reply) => {
        dispatched = true;
        return reply;
      },
      (error: unknown) => {
        dispatched ||= !(error instanceof PluginNotSentError);
        throw error;
      },
    );
  const photos: SettingsRow[] = [];
  const read: Input[] = [];
  const once = oncePerPhoto<ReadRow>(
    (input, timeoutMs, written) => readSettings(send, input, args.keys, timeoutMs, written),
    ({ problem, warnings: notices, ...row }, _fail, input) => {
      for (const warning of notices ?? []) warnings.add(warning);
      if (problem) problems.add(problem);
      photos.push(row);
      read.push(input);
    },
  );
  const batch = await inputBatch(
    args.photo_ids,
    budgetMs - (performance.now() - started),
    options,
    once.read,
    once.accept,
  );
  batch.warnings.push(...warnings);
  if (batch.problem) problems.add(batch.problem);
  if (problems.size) batch.problem = [...problems].join("; ");
  if (!dispatched || (!photos.length && !batch.remaining.length)) return output.reply(batch, undefined);
  try {
    const file = await output.write(FILE_STEM, "json", Buffer.from(JSON.stringify({ photos })));
    return output.reply(batch, { folder: await output.folder(), file, photo_count: photos.length });
  } catch (error) {
    return output.reply(
      {
        ...batch,
        remaining: [...read, ...batch.remaining],
        problem: stoppedAt("the settings file", reasonOf(error)),
      },
      undefined,
    );
  }
}
