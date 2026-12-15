import { spawn } from "node:child_process";
import { once } from "node:events";
import { READY_WAIT_MS } from "../../../../server/dist/bridge/bridge.js";
import { SERVER_BIN } from "./paths.mjs";

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const DEFAULT_TOOL_TIMEOUT_MS = 120_000;
const READY_DEADLINE_MS = 30_000;
const PROBE_TRANSPORT_MS = 5_000;
const STDERR_TAIL_LINES = 50;
const RECOVERABLE_STATES = [
  /not connected/,
  /No Lightroom Agent bridge owns the plugin connection yet/,
  /unresponsive/,
  /Plugin ports are owned by a foreign process/,
  /Lightroom Agent token file not found at /,
  /Token file \S.* is empty/,
  /socket dropped/,
  /The Lightroom Agent token does not match the running plug-in/,
];

export class PluginNotReady extends Error {}
export class RpcTimeout extends Error {}
class RpcErrorReply extends Error {}

function recoverableState(text) {
  return RECOVERABLE_STATES.some((state) => state.test(text));
}

export class McpSession {
  constructor() {
    this.process = null;
    this.buffer = "";
    this.nextId = 1;
    this.pending = new Map();
    this.stderrTail = [];
  }

  async start() {
    this.process = spawn("node", [SERVER_BIN], {
      stdio: ["pipe", "pipe", "pipe"],
      env: { ...process.env, LIGHTROOM_AGENT_TOOLSETS: "all" },
    });
    this.process.stdout.setEncoding("utf8");
    this.process.stdout.on("data", (chunk) => this.onStdout(chunk));
    this.process.stderr.setEncoding("utf8");
    this.process.stderr.on("data", (chunk) => {
      this.stderrTail.push(...chunk.split("\n").filter(Boolean));
      this.stderrTail.splice(0, this.stderrTail.length - STDERR_TAIL_LINES);
    });
    this.process.stdin.on("error", (error) => {
      if (error.code === "EPIPE") return;
      for (const { reject } of this.pending.values()) reject(error);
      this.pending.clear();
    });
    this.process.on("close", (code) => {
      const tail = this.stderrTail.length > 0 ? `\nstderr tail:\n${this.stderrTail.join("\n")}` : "";
      for (const { reject } of this.pending.values()) reject(new Error(`server exited with code ${code}${tail}`));
      this.pending.clear();
    });
    await this.rpc("initialize", {
      protocolVersion: "2024-11-05",
      capabilities: {},
      clientInfo: { name: "lightroom-agent-live-kit", version: "0.0.0" },
    });
    this.send({ jsonrpc: "2.0", method: "notifications/initialized", params: {} });
    await this.waitUntilPluginAnswers();
    return this;
  }

  async waitUntilPluginAnswers() {
    const deadline = Date.now() + READY_DEADLINE_MS;
    let last = "none";
    while (Date.now() < deadline) {
      let recoverable;
      try {
        const timeoutMs = Math.min(READY_WAIT_MS + PROBE_TRANSPORT_MS, deadline - Date.now());
        const answer = await this.tool("list_collections", { limit: 1 }, { timeoutMs });
        if (!answer.isError) return;
        last = answer.text;
        recoverable = recoverableState(last);
      } catch (error) {
        if (!(error instanceof RpcTimeout || error instanceof RpcErrorReply)) throw error;
        last = error.message;
        recoverable = error instanceof RpcTimeout || recoverableState(last);
      }
      if (!recoverable) throw new Error(`the server refused to reach the plugin: ${last}`);
      await sleep(500);
    }
    throw new PluginNotReady(`plugin did not answer within ${READY_DEADLINE_MS / 1000}s; last answer: ${last}`);
  }

  onStdout(chunk) {
    this.buffer += chunk;
    let newline;
    while ((newline = this.buffer.indexOf("\n")) !== -1) {
      const line = this.buffer.slice(0, newline).trim();
      this.buffer = this.buffer.slice(newline + 1);
      if (!line) continue;
      let message;
      try {
        message = JSON.parse(line);
      } catch {
        continue;
      }
      if (message.method === "notifications/progress") {
        for (const waiter of this.pending.values()) {
          if (waiter.progressToken === message.params?.progressToken) waiter.onProgress?.(message.params);
        }
        continue;
      }
      const waiter = this.pending.get(message.id);
      if (!waiter) continue;
      this.pending.delete(message.id);
      if (message.error) waiter.reject(new RpcErrorReply(JSON.stringify(message.error)));
      else waiter.resolve(message.result);
    }
  }

  send(message) {
    this.process.stdin.write(JSON.stringify(message) + "\n");
  }

  rpc(method, params, timeoutMs = DEFAULT_TOOL_TIMEOUT_MS, { signal, onProgress, progressToken } = {}) {
    const id = this.nextId++;
    if (signal?.aborted) return Promise.reject(new Error("Request cancelled"));
    if (onProgress && progressToken === undefined) progressToken = `live-${id}`;
    if (progressToken !== undefined) params = { ...params, _meta: { ...params._meta, progressToken } };
    return new Promise((resolve, reject) => {
      const cancel = () => {
        if (!this.pending.has(id)) return;
        this.send({
          jsonrpc: "2.0",
          method: "notifications/cancelled",
          params: { requestId: id, reason: "Live test cancellation" },
        });
        this.pending.get(id).reject(new Error("Request cancelled"));
        this.pending.delete(id);
      };
      const timer = setTimeout(() => {
        signal?.removeEventListener("abort", cancel);
        this.pending.delete(id);
        reject(new RpcTimeout(`rpc timeout after ${timeoutMs} ms: ${method}`));
      }, timeoutMs);
      this.pending.set(id, {
        progressToken,
        onProgress,
        resolve: (value) => {
          clearTimeout(timer);
          signal?.removeEventListener("abort", cancel);
          resolve(value);
        },
        reject: (error) => {
          clearTimeout(timer);
          signal?.removeEventListener("abort", cancel);
          reject(error);
        },
      });
      signal?.addEventListener("abort", cancel, { once: true });
      this.send({ jsonrpc: "2.0", id, method, params });
    });
  }

  async tool(name, args = {}, { timeoutMs = DEFAULT_TOOL_TIMEOUT_MS, signal, onProgress, progressToken } = {}) {
    const startedAt = Date.now();
    const result = await this.rpc("tools/call", { name, arguments: args }, timeoutMs, {
      signal,
      onProgress,
      progressToken,
    });
    const text = result?.content?.find((block) => block.type === "text")?.text ?? "";
    const images = (result?.content ?? []).filter((block) => block.type === "image");
    let envelope;
    try {
      envelope = JSON.parse(text);
    } catch {
      envelope = { outcome: "failed", error: text };
    }
    return {
      isError: Boolean(result?.isError),
      text,
      envelope,
      outcome: envelope.outcome,
      data: envelope.data,
      image: images[0] ?? null,
      images,
      ms: Date.now() - startedAt,
    };
  }

  async toolOrThrow(name, args = {}, options = {}) {
    const answer = await this.tool(name, args, options);
    if (answer.isError) throw new Error(`${name}: ${answer.text}`, { cause: answer.envelope });
    return answer;
  }

  async photoMetadata(photoId) {
    const { data } = await this.toolOrThrow("get_photo_metadata", { photo_ids: [photoId] });
    if (!data.photos?.[0]) throw new Error(`get_photo_metadata: photo ${photoId} not found`);
    return data.photos[0];
  }

  async developSettings(photoId, keys) {
    const { data } = await this.toolOrThrow("get_develop_settings", { photo_ids: [photoId], keys });
    if (!data.photos?.[0]) throw new Error(`get_develop_settings: photo ${photoId} not found`);
    return data.photos[0];
  }

  async stop() {
    if (!this.process) return;
    this.process.stdin.end();
    await Promise.race([once(this.process, "exit"), sleep(2000)]);
    if (this.process.exitCode === null) this.process.kill("SIGKILL");
  }
}
