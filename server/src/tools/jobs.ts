import { randomUUID } from "node:crypto";
import type { CallOptions } from "../bridge/dispatcher.js";
import {
  finishReply,
  inputFailure,
  type Input,
  type PluginReply,
  type ReplyParts,
  type ToolResult,
} from "./tool-result.js";

export const FINISHED_JOBS = { kept: 50, minutes: 30 } as const;

type Status = { state: "queued" } | { state: "running"; progress?: { done: number; total: number; message: string } };

type Active = { controller: AbortController; status: Status };

type Slice = (inputs: Input[], options: CallOptions, dispatched: () => void) => Promise<PluginReply>;

export class Jobs {
  private closing = false;
  private readonly active = new Map<string, { job: Active; settled: Promise<void> }>();
  private readonly finished = new Map<string, { result: ToolResult; expires: number }>();

  start(name: string, inputs: Input[], run: Slice): ToolResult {
    if (this.closing) return { outcome: "failed", error: "The bridge is shutting down. No job started." };
    const job_id = randomUUID();
    const job: Active = { controller: new AbortController(), status: { state: "queued" } };
    const settled = runSlices(job, name, inputs, run).then((result) => {
      this.active.delete(job_id);
      this.finished.set(job_id, { result, expires: Date.now() + FINISHED_JOBS.minutes * 60_000 });
      this.prune();
    });
    this.active.set(job_id, { job, settled });
    return { outcome: "done", data: { job_id } };
  }

  async shutdown(graceMs: number): Promise<void> {
    this.closing = true;
    if (!this.active.size) return;
    const pending = [...this.active.values()].map(({ job, settled }) => {
      job.controller.abort();
      return settled;
    });
    let timer: NodeJS.Timeout | undefined;
    try {
      await Promise.race([
        Promise.all(pending),
        new Promise<void>((resolve) => {
          timer = setTimeout(resolve, graceMs);
        }),
      ]);
    } finally {
      clearTimeout(timer);
    }
  }

  handle(action: "get" | "cancel", job_id: string): ToolResult {
    const job = this.active.get(job_id)?.job;
    if (action === "cancel") job?.controller.abort();
    if (job) return { outcome: "done", data: { job_id, ...job.status } };
    this.prune();
    const record = this.finished.get(job_id);
    if (record) return { outcome: "done", data: { job_id, state: "finished", result: record.result } };
    return { outcome: "failed", not_found: [job_id], error: "Job not found. Check the photos before retrying." };
  }

  private prune() {
    const now = Date.now();
    for (const [id, record] of this.finished) {
      if (record.expires <= now || this.finished.size > FINISHED_JOBS.kept) this.finished.delete(id);
    }
  }
}

function resultsOf({ data }: ReplyParts) {
  return (data as { results: unknown[] } | undefined)?.results ?? [];
}

function merge(slices: ReplyParts[]): ToolResult {
  const results = slices.flatMap(resultsOf);
  return finishReply(false, {
    result: {
      data: results.length ? { results } : undefined,
      failed: slices.flatMap((s) => s.failed ?? []),
      unknown: slices.flatMap((s) => s.unknown ?? []),
      not_found: slices.flatMap((s) => s.not_found ?? []),
      remaining: slices.at(-1)?.remaining,
      warnings: [...new Set(slices.flatMap((s) => s.warnings ?? []))],
      written: slices.flatMap((s) => s.written ?? []),
      problem: slices.flatMap((s) => (s.problem ? [s.problem] : [])).join("; "),
    },
  });
}

async function runSlices(job: Active, name: string, current: Input[], run: Slice): Promise<ToolResult> {
  const { signal } = job.controller;
  const slices: ReplyParts[] = [];
  let attempted = 0;
  while (true) {
    job.status = { state: "queued" };
    const reply = await run(
      current,
      {
        signal,
        onProgress: ({ progress, total, message }) => {
          job.status = {
            state: "running",
            progress: {
              done: attempted + progress,
              total: attempted + (total ?? current.length),
              message: message ?? "",
            },
          };
        },
      },
      () => {
        job.status = { state: "running" };
      },
    );
    if (reply.cancelled_before_start) {
      slices.push({ remaining: current, problem: reply.error });
      break;
    }
    if (name === "export_photos") return finishReply(false, reply);
    const { error, result } = reply;
    if (error !== undefined) {
      if (!slices.length) return finishReply(false, reply);
      const items = current.map((id) => inputFailure(id, error));
      slices.push(reply.effect === "none" ? { failed: items } : { unknown: items });
      break;
    }
    slices.push(result ?? {});
    if (signal.aborted || result?.stop_cause !== "out_of_time" || !result.remaining?.length) break;
    attempted += resultsOf(result).length + (result.failed?.length ?? 0) + (result.unknown?.length ?? 0);
    current = result.remaining;
  }
  return merge(slices);
}
