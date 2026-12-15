import { logTiming } from "./timing-log.js";
import { settlePluginReply, type PluginReply, type ReplyConsumer } from "../tools/tool-result.js";

export const REQUEST_CANCELLED = "Request cancelled";

export interface ToolProgress {
  progress: number;
  total?: number;
  message?: string;
}

export interface CallOptions {
  minimumMs?: number;
  signal?: AbortSignal;
  onProgress?: (progress: ToolProgress) => void;
  consume?: ReplyConsumer;
}

export type PluginResponse = PluginReply & { id: string };

export function pluginCaller(dispatcher: Pick<Dispatcher, "call">): Dispatcher["call"] {
  return async (action, params, timeoutMs, options) => {
    let response: PluginResponse;
    try {
      response = await dispatcher.call(action, params, timeoutMs, options);
    } catch (error) {
      if (!(error instanceof PluginTimeoutError)) throw error;
      const settled = error.settled.then(settleLateReply).catch((cause: unknown) => {
        console.error(`Late reply cleanup failed for ${action}: ${String(cause)}`);
      });
      throw new PluginTimeoutError(error.timeoutMs, settled);
    }
    const { id, ...reply } = response;
    return { id, ...(await settlePluginReply(reply, options?.consume)) };
  };
}

async function settleLateReply(late: PluginResponse | void): Promise<void> {
  if (!late?.created_folders) return;
  await settlePluginReply(late, async (raw) => ({
    answer: raw,
    file: (raw.result?.data as { path?: string } | undefined)?.path,
  }));
}

export class PluginNotSentError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "PluginNotSentError";
  }
}

export function requireCallBudget(remainingMs: number, options?: CallOptions): void {
  if (options?.minimumMs !== undefined && remainingMs <= options.minimumMs) throw new PluginNotSentError("out_of_time");
}

const MIN_CALL_MS = 1_000;

export const LATE_REPLY_GRACE_MS = 60_000;

export class PluginTimeoutError extends Error {
  constructor(
    readonly timeoutMs: number,
    readonly settled: Promise<PluginResponse | void>,
  ) {
    super(`Plugin response timeout (${timeoutMs / 1000}s)`);
    this.name = "PluginTimeoutError";
  }
}

interface PendingResponse {
  resolve: (resp: PluginResponse) => void;
  reject: (err: Error) => void;
  timer: NodeJS.Timeout;
  onProgress?: (progress: ToolProgress) => void;
  cleanup: () => void;
}

export interface DispatcherOptions {
  send: (line: string) => boolean;
  getToken: () => string;
  connectionGeneration: () => number;
}

export class Dispatcher {
  private pending = new Map<string, PendingResponse>();
  private idCounter = 0;
  private readonly send: (line: string) => boolean;
  private readonly getToken: () => string;
  private readonly connectionGeneration: () => number;
  private readonly lingering = new Map<string, (reply?: PluginResponse) => void>();

  constructor(opts: DispatcherOptions) {
    this.send = opts.send;
    this.getToken = opts.getToken;
    this.connectionGeneration = opts.connectionGeneration;
  }

  handleResponseLine(line: string): void {
    let resp: PluginResponse;
    try {
      resp = JSON.parse(line) as PluginResponse;
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : String(err);
      console.error(`Bad JSON from plugin (${msg}): ${line}`);
      return;
    }
    if (typeof resp !== "object" || resp === null || Array.isArray(resp)) {
      console.error(`Non-object JSON from plugin: ${line}`);
      return;
    }
    const event = resp as unknown as { progressFor?: string; progress?: ToolProgress };
    if (event.progressFor && event.progress) {
      this.pending.get(event.progressFor)?.onProgress?.(event.progress);
      return;
    }
    const p = this.pending.get(resp.id);
    if (!p) {
      const finish = this.lingering.get(resp.id);
      if (finish) {
        console.error(`Late response for timed-out id: ${resp.id}`);
        finish(resp);
        return;
      }
      console.error(`Response for unknown id: ${resp.id}`);
      return;
    }
    clearTimeout(p.timer);
    p.cleanup();
    this.pending.delete(resp.id);
    p.resolve(resp);
  }

  async call(action: string, params: unknown, timeoutMs: number, options?: CallOptions): Promise<PluginResponse> {
    const id = `req_${Date.now()}_${this.idCounter++}`;

    if (options?.signal?.aborted) throw new PluginNotSentError(REQUEST_CANCELLED);
    if (timeoutMs < MIN_CALL_MS) {
      throw new PluginNotSentError(
        `Only ${Math.max(0, Math.round(timeoutMs))} ms of the time budget were left, so ${action} was not sent`,
      );
    }
    let hello: string;
    try {
      hello = this.getToken();
    } catch (error) {
      throw new PluginNotSentError(error instanceof Error ? error.message : String(error));
    }
    const generation = this.connectionGeneration();
    const cancel = () => {
      if (this.pending.has(id) && this.connectionGeneration() === generation) {
        this.send(JSON.stringify({ hello, action: "cancel", params: { request_id: id } }));
      }
    };
    const sentAt = Date.now();
    const expiresAtMs = sentAt + timeoutMs;
    const responsePromise = new Promise<PluginResponse>((resolve, reject) => {
      const timer = setTimeout(() => {
        options?.signal?.removeEventListener("abort", cancel);
        cancel();
        this.pending.delete(id);
        reject(new PluginTimeoutError(timeoutMs, this.lingerFor(id)));
      }, timeoutMs);
      this.pending.set(id, {
        resolve,
        reject,
        timer,
        onProgress: options?.onProgress,
        cleanup: () => options?.signal?.removeEventListener("abort", cancel),
      });
      options?.signal?.addEventListener("abort", cancel, { once: true });
    });

    const cleanup = () => {
      const p = this.pending.get(id);
      if (p) {
        clearTimeout(p.timer);
        p.cleanup();
      }
      this.pending.delete(id);
    };

    let payload: string;
    try {
      payload = JSON.stringify({
        hello,
        id,
        action,
        params,
        reportProgress: Boolean(options?.onProgress),
        budget_ms: timeoutMs,
        expires_at_ms: expiresAtMs,
      });
    } catch (err) {
      cleanup();
      throw new PluginNotSentError(
        `The request to the plugin could not be prepared: ${err instanceof Error ? err.message : String(err)}`,
      );
    }

    if (!this.send(payload)) {
      cleanup();
      throw new PluginNotSentError("Failed to send request to plugin (socket dropped)");
    }

    if (action === "ping") return responsePromise;
    return responsePromise.finally(() => logTiming(`id=${id} action=${action} phase=plugin`, sentAt));
  }

  private lingerFor(id: string): Promise<PluginResponse | undefined> {
    return new Promise((resolve) => {
      const finish = (reply?: PluginResponse) => {
        clearTimeout(grace);
        this.lingering.delete(id);
        resolve(reply);
      };
      const grace = setTimeout(finish, LATE_REPLY_GRACE_MS);
      grace.unref?.();
      this.lingering.set(id, finish);
    });
  }

  rejectPending(reason: string): void {
    for (const finish of [...this.lingering.values()]) finish();
    for (const [id, p] of this.pending) {
      clearTimeout(p.timer);
      p.cleanup();
      this.pending.delete(id);
      p.reject(new Error(reason));
    }
  }
}
