import { rm, rmdir } from "node:fs/promises";
import { basename, dirname, isAbsolute, normalize } from "node:path";

export const DETAIL_RENDER_FOLDER = "lightroom-agent-detail";
export const WRITTEN_BEFORE_STOP = "written before this stopped";

export type Input = string | number;

export type OnePhoto = readonly [Input];
export type ItemFailure = { photo_id: string; reason: string } | { path: string; reason: string };

export function inputIdentity(input: Input) {
  return typeof input === "number" || /^\d+$/.test(input) ? { photo_id: String(input) } : { path: input };
}

export function inputFailure(input: Input, reason: string): ItemFailure {
  return { ...inputIdentity(input), reason };
}

export interface ReplyParts {
  stop_cause?: "cancelled" | "out_of_time";
  data?: unknown;
  failed?: ItemFailure[];
  unknown?: ItemFailure[];
  not_found?: Input[];
  remaining?: Input[];
  written?: string[];
  problem?: string;
  warnings?: string[];
}

export interface PluginReply {
  created_folders?: string[];
  cancelled_before_start?: true;
  result?: ReplyParts;
  error?: string;
  effect?: "none" | "unknown";
}

export function withWarnings(reply: PluginReply, warnings: string[]): PluginReply {
  if (!warnings.length || reply.error !== undefined) return reply;
  const parts = reply.result ?? {};
  return { ...reply, result: { ...parts, warnings: [...(parts.warnings ?? []), ...warnings] } };
}

export type ReplyConsumer = (reply: PluginReply) => Promise<{ answer: PluginReply; file?: string }>;

function cleanupWarnings(answer: PluginReply, warnings: string[]): PluginReply {
  return answer.error === undefined
    ? withWarnings(answer, warnings)
    : { ...answer, error: [answer.error, ...warnings].join("; ") };
}

async function removeOwnedFolder(folder: string, file?: string): Promise<string | undefined> {
  if (!isAbsolute(folder) || normalize(folder) !== folder || basename(dirname(folder)) !== DETAIL_RENDER_FOLDER) {
    return "unexpected render directory path";
  }
  try {
    if (file && dirname(file) === folder) await rm(file, { force: true });
    await rmdir(folder);
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    if (code !== "ENOENT") return code ?? String(error);
  }
}

export async function settlePluginReply(reply: PluginReply, consume?: ReplyConsumer): Promise<PluginReply> {
  if (!reply.created_folders && !consume) return reply;
  const { created_folders: folders, ...raw } = reply;
  const { answer, file } = consume ? await consume(raw) : { answer: raw };
  const confirmed =
    file !== undefined &&
    basename(dirname(dirname(file))) === DETAIL_RENDER_FOLDER &&
    folders?.at(-1) === dirname(file);
  const kept =
    file === undefined || confirmed
      ? []
      : [`Left the render file ${file}: the plug-in did not confirm its render directory`];
  const left: string[] = [],
    warnings: string[] = [];
  for (const folder of [...(folders ?? [])].reverse()) {
    const reason = await removeOwnedFolder(folder, confirmed ? file : undefined);
    if (reason === undefined) continue;
    left.push(folder);
    warnings.push(`Could not remove the render folder ${folder}: ${reason}`);
  }
  if (!left.length || answer.result?.data !== undefined || (file && answer.error !== undefined))
    return cleanupWarnings(answer, [...kept, ...warnings]);
  const written = [...(answer.result?.written ?? []), ...left];
  if (answer.error !== undefined) return { result: { problem: answer.error, written } };
  return withWarnings({ result: { ...answer.result, written } }, kept);
}

type Lists = Pick<ReplyParts, "failed" | "unknown" | "not_found" | "remaining">;

export type ToolResult =
  | { outcome: "done"; data: unknown; warnings?: string[] }
  | ({ outcome: "partial"; data: unknown; error: string; warnings?: string[] } & Lists)
  | ({ outcome: "failed"; error: string; warnings?: string[] } & Lists)
  | ({ outcome: "unknown"; data?: unknown; error: string; warnings?: string[] } & Lists);

const LIST_KEYS = ["failed", "unknown", "not_found", "remaining"] as const;

function lists(parts: ReplyParts): Lists {
  return Object.fromEntries(LIST_KEYS.flatMap((key) => (parts[key]?.length ? [[key, parts[key]]] : []))) as Lists;
}

function summary(present: Lists, parts: ReplyParts): string {
  const counts = [
    present.failed && `${present.failed.length} failed`,
    present.unknown && `${present.unknown.length} with an unknown outcome (read their state before retrying)`,
    present.not_found && `${present.not_found.length} not found`,
    present.remaining && `${present.remaining.length} still to process (resend remaining)`,
  ].filter(Boolean);
  const written = parts.written?.length ? `${WRITTEN_BEFORE_STOP}: ${parts.written.join(", ")}` : undefined;
  return [counts.join(", "), parts.problem, written].filter(Boolean).join("; ");
}

function warningsOf(parts: ReplyParts): { warnings?: string[] } {
  return parts.warnings?.length ? { warnings: parts.warnings } : {};
}

export function finishReply(readOnly: boolean, reply: PluginReply): ToolResult {
  if (reply.error !== undefined) {
    return {
      outcome: readOnly || reply.effect === "none" ? "failed" : "unknown",
      error: reply.error,
      ...warningsOf(reply.result ?? {}),
    };
  }
  const parts = reply.result ?? {};
  const present = lists(parts);
  const error = summary(present, parts);
  const hasData = parts.data !== undefined;
  if (present.unknown || parts.written?.length) {
    return { outcome: "unknown", ...(hasData ? { data: parts.data } : {}), error, ...present, ...warningsOf(parts) };
  }
  if (!hasData && error) return { outcome: "failed", error, ...present, ...warningsOf(parts) };
  if (error) return { outcome: "partial", data: parts.data, error, ...present, ...warningsOf(parts) };
  return { outcome: "done", data: parts.data, ...warningsOf(parts) };
}

export function finishLost(
  readOnly: boolean,
  message: string,
  sent: boolean,
): Extract<ToolResult, { outcome: "failed" | "unknown" }> {
  return { outcome: readOnly || !sent ? "failed" : "unknown", error: message };
}

interface TextBlock {
  type: "text";
  text: string;
}

interface ImageBlock {
  type: "image";
  data: string;
  mimeType: string;
}

export interface ToolResponse {
  content: [TextBlock, ...(TextBlock | ImageBlock)[]];
  isError?: boolean;
  [key: string]: unknown;
}

interface ImagePayload {
  image: { data: string; mime_type: string };
  [key: string]: unknown;
}

function isImagePayload(value: unknown): value is ImagePayload {
  if (typeof value !== "object" || value === null || !("image" in value)) return false;
  const { image } = value;
  return (
    typeof image === "object" &&
    image !== null &&
    "data" in image &&
    typeof image.data === "string" &&
    "mime_type" in image &&
    typeof image.mime_type === "string"
  );
}

function withoutImages(data: unknown, images: ImageBlock[]): unknown {
  if (isImagePayload(data)) {
    const { image, ...rest } = data;
    images.push({ type: "image", data: image.data, mimeType: image.mime_type });
    return rest;
  }
  if (typeof data !== "object" || data === null || Array.isArray(data)) return data;
  return Object.fromEntries(
    Object.entries(data).map(([key, value]) => [
      key,
      !Array.isArray(value)
        ? value
        : value.map((item: unknown) => {
            if (!isImagePayload(item)) return item;
            const { image, ...rest } = item;
            images.push({ type: "image", data: image.data, mimeType: image.mime_type });
            return { ...rest, image_index: images.length };
          }),
    ]),
  );
}

export function toolResponse(result: ToolResult): ToolResponse {
  const images: ImageBlock[] = [];
  const shown =
    "data" in result && result.data !== undefined ? { ...result, data: withoutImages(result.data, images) } : result;
  return {
    content: [{ type: "text", text: JSON.stringify(shown) }, ...images],
    ...(result.outcome === "done" ? {} : { isError: true }),
  };
}

export function refusedResponse(message: string): ToolResponse {
  return toolResponse({ outcome: "failed", error: message });
}

export function unknownToolResponse(name: string): ToolResponse {
  return refusedResponse(`Unknown tool "${name}". Only listed tools can be called.`);
}
