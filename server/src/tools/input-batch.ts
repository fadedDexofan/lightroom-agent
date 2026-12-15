import { REQUEST_CANCELLED, type CallOptions } from "../bridge/dispatcher.js";
import type { Input, ItemFailure, PluginReply } from "./tool-result.js";

export type BatchItem<T> = { value: T } | { notFound: Input } | { failed: ItemFailure };

export type Read<T> = (input: Input, timeoutMs: number) => Promise<BatchItem<T> | { repeated: Input }>;

export const BATCH_REPLY_RESERVE_MS = 10_000;
export const SAVED_SETTINGS_REPLY_RESERVE_MS = 5_000;
export const SAVED_SETTINGS_DATA_BYTES = 1_000_000;

export const batchStartLimitMs = (budgetMs: number) => budgetMs - BATCH_REPLY_RESERVE_MS;

export type Accept<T> = (
  value: T,
  fail: (failure: ItemFailure) => void,
  input: Input,
) => boolean | void | Promise<boolean | void>;

export interface InputBatch {
  failed: ItemFailure[];
  notFound: Input[];
  remaining: Input[];
  warnings: string[];
  problem?: string;
}

export function batchItemOf<T>(
  input: Input,
  response: PluginReply,
  noun: string,
  valueOf: (data: unknown) => T | undefined,
): BatchItem<T> {
  if (response.error !== undefined) return { failed: { photo_id: String(input), reason: response.error } };
  const parts = response.result ?? {};
  if (parts.not_found?.length) return { notFound: input };
  if (parts.failed?.length) return { failed: parts.failed[0] };
  if (parts.remaining?.length) throw new Error("Lightroom had no time left to start it");
  const value = valueOf(parts.data);
  if (value === undefined) return { failed: { photo_id: String(input), reason: `Plugin returned no ${noun}` } };
  return { value };
}

export function batchReply(batch: InputBatch, data: unknown): PluginReply {
  return {
    result: {
      ...(data !== undefined ? { data } : {}),
      failed: batch.failed,
      not_found: batch.notFound,
      remaining: batch.remaining,
      ...(batch.problem !== undefined ? { problem: batch.problem } : {}),
      ...(batch.warnings.length ? { warnings: batch.warnings } : {}),
    },
  };
}

export async function inputBatch<T>(
  inputs: readonly Input[],
  budgetMs: number,
  options: CallOptions | undefined,
  read: Read<T>,
  accept: Accept<T>,
): Promise<InputBatch> {
  const deadline = performance.now() + batchStartLimitMs(budgetMs);
  const batch: InputBatch = { failed: [], notFound: [], remaining: [], warnings: [] };
  const fail = (failure: ItemFailure) => {
    batch.failed.push(failure);
  };
  let reached = 0;
  for (; reached < inputs.length; reached++) {
    if (options?.signal?.aborted) throw new Error(REQUEST_CANCELLED);
    const left = deadline - performance.now();
    if (left <= 0) break;
    try {
      const input = inputs[reached];
      const item = await read(input, left + BATCH_REPLY_RESERVE_MS);
      if ("failed" in item && reached > 0 && performance.now() >= deadline) break;
      if ("notFound" in item) batch.notFound.push(item.notFound);
      else if ("failed" in item) fail(item.failed);
      else if ("value" in item && (await accept(item.value, fail, input)) === false) break;
    } catch (error) {
      if (options?.signal?.aborted) throw error;
      batch.problem = stoppedAt(inputs[reached], reasonOf(error));
      break;
    }
  }
  batch.remaining = inputs.slice(reached);
  return batch;
}

export function oncePerPhoto<T extends { photo_id: string }>(
  read: (input: Input, timeoutMs: number, written: (photoId: string) => boolean) => ReturnType<Read<T>>,
  accept: Accept<T>,
): { read: Read<T>; accept: Accept<T> } {
  const inputs = new Set<string>();
  const photos = new Set<string>();
  return {
    read: (input, timeoutMs) => {
      const key = String(input);
      if (inputs.has(key) || photos.has(key)) return Promise.resolve({ repeated: input });
      inputs.add(key);
      return read(input, timeoutMs, (photoId) => photos.has(photoId));
    },
    accept: (value, fail, input) => {
      if (photos.has(value.photo_id)) return;
      photos.add(value.photo_id);
      return accept(value, fail, input);
    },
  };
}

export const stoppedAt = (at: Input, reason: string) => `Stopped at ${String(at)}: ${reason}`;

export function reasonOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}
