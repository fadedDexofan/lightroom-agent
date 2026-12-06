import { BulkFolder } from "../tools/bulk-files.js";
import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { batchItemOf, inputBatch, oncePerPhoto, reasonOf, stoppedAt, type BatchItem } from "../tools/input-batch.js";
import type { Input, PluginReply } from "../tools/tool-result.js";

export interface DevelopSettingsFileArgs {
  photo_ids: Input[];
  keys?: string[];
  folder?: string;
}

interface SettingsRow {
  photo_id: string;
  settings: Record<string, unknown>;
  absent: string[];
}

interface KeyList {
  photo_id: string;
  keys: { name: string }[];
}

const FILE_STEM = "develop-settings";

function rowOf<T>(input: Input, response: PluginReply): BatchItem<T> {
  return batchItemOf(input, response, "settings", (data) => (data as { photos?: T[] } | undefined)?.photos?.[0]);
}

async function readSettings(
  dispatcher: Pick<Dispatcher, "call">,
  input: Input,
  keys: string[] | undefined,
  timeoutMs: number,
  options: CallOptions | undefined,
): Promise<BatchItem<SettingsRow>> {
  const started = performance.now();
  const left = () => timeoutMs - (performance.now() - started);
  const read = async (photo: Input, names: string[]) =>
    rowOf<SettingsRow>(
      input,
      await dispatcher.call("get_develop_settings", { photo_ids: [photo], keys: names }, left(), options),
    );
  if (keys) return read(input, keys);
  const listed = rowOf<KeyList>(
    input,
    await dispatcher.call("get_develop_settings", { photo_ids: [input] }, left(), options),
  );
  if (!("value" in listed)) return listed;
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
  const photos: SettingsRow[] = [];
  const read: Input[] = [];
  const once = oncePerPhoto<SettingsRow>(
    (input, timeoutMs) => readSettings(dispatcher, input, args.keys, timeoutMs, options),
    (row, _fail, input) => {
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
  if (!photos.length && !batch.remaining.length) return output.reply(batch, undefined);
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
