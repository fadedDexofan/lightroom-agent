import { readFile } from "node:fs/promises";
import { PluginNotSentError, type CallOptions, type Dispatcher } from "../bridge/dispatcher.js";
import { reasonOf } from "../tools/input-batch.js";
import type { PluginReply, ReplyConsumer } from "../tools/tool-result.js";

export const DEFAULT_FILL_WARNING = "Lightroom may fill in default settings on this photo shortly after the call.";

export interface RenderSource {
  file_name?: string;
  photo_id: string | number;
  path: string;
  route: "private" | "temporary_copy";
  left_on_photo: string[];
}

export interface UnmarkedRender {
  saved?: Record<string, unknown>;
  copy: () => Record<string, unknown>;
  resolved?: (reply: PluginReply) => void;
  acceptPrivate: (reply: PluginReply) => Promise<PluginReply | undefined>;
  readCopy: (file: Buffer, source: RenderSource) => unknown;
}

export function withRenderedFile(use: (file: Buffer, source: RenderSource) => unknown): ReplyConsumer {
  return async (reply) => {
    const source = reply.result?.data as RenderSource | undefined;
    if (reply.error !== undefined || !source?.path) return { answer: reply };
    const parts = reply.result;
    const file = source.path;
    try {
      const data = await use(await readFile(file), source);
      return { answer: { result: { ...parts, data } }, file };
    } catch (error) {
      const reason = reasonOf(error);
      const key = parts?.unknown?.length ? "unknown" : "failed";
      const cleanup = parts?.[key]?.[0];
      const issue = cleanup
        ? { ...cleanup, reason: `${cleanup.reason}; render failed: ${reason}` }
        : { photo_id: String(source.photo_id), reason };
      const data = parts?.failed?.length
        ? { photo_id: source.photo_id, route: source.route, left_on_photo: source.left_on_photo }
        : undefined;
      return { answer: { result: { ...parts, data, [key]: [issue] } }, file };
    }
  };
}

export async function renderUnmarked(
  render: UnmarkedRender,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const readCopy = withRenderedFile(render.readCopy);
  const copy = () =>
    dispatcher.call("render_copy", render.copy(), deadline - performance.now(), {
      ...options,
      consume: (reply) => {
        render.resolved?.(reply);
        return readCopy(reply);
      },
    });
  if (!render.saved) return copy();
  const privateRoute = { accepted: false };
  let reply: PluginReply = await dispatcher.call("render_saved", render.saved, budgetMs, {
    ...options,
    consume: async (raw) => {
      render.resolved?.(raw);
      const data = raw.result?.data as { route?: string; path?: string } | undefined;
      const answer = data?.route === "private" ? await render.acceptPrivate(raw) : undefined;
      privateRoute.accepted = answer !== undefined;
      return { answer: answer ?? raw, file: data?.path };
    },
  });
  const data = reply.result?.data as { route?: string; photo_id: string } | undefined;
  if (privateRoute.accepted || !data) return reply;
  const earlier = [...(reply.result?.warnings ?? [])];
  if (data.route === "private") earlier.push(DEFAULT_FILL_WARNING);
  try {
    reply = await copy();
  } catch (error) {
    reply =
      error instanceof PluginNotSentError
        ? { result: { failed: [{ photo_id: data.photo_id, reason: reasonOf(error) }] } }
        : { error: reasonOf(error), effect: "unknown" };
  }
  if (!earlier.length) return reply;
  const warnings = [...new Set([...earlier, ...(reply.result?.warnings ?? [])])];
  return { ...reply, result: { ...reply.result, warnings } };
}
