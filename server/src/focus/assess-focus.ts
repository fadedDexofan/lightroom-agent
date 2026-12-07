import {
  PluginTimeoutError,
  REQUEST_CANCELLED,
  type CallOptions,
  type Dispatcher,
  type PluginResponse,
} from "../bridge/dispatcher.js";
import { batchStartLimitMs } from "../tools/input-batch.js";
import type { Input, ItemFailure, PluginReply } from "../tools/tool-result.js";
import { FocusWorkerLost, type FocusAnswer, type FocusWorker } from "./focus-worker.js";

export const MAX_FOCUS_PHOTOS = 500;
export const BURST_GAP_SECONDS = 3;
export const FOCUS_PHOTO_SECONDS = 15;

const SOURCES_NOT_READ = "Lightroom did not return the photos' paths, capture times and orientations in time";
const NO_CAPTURE_TIME = "Lightroom has no capture time for it, so it belongs to no burst";

export interface AssessFocusArgs {
  photo_ids: Input[];
}

interface PhotoSource {
  input: Input;
  photo_id: string;
  path: string;
  orientation: string;
  capture_seconds?: number;
}

type TimedSource = PhotoSource & { capture_seconds: number };

function burstsOf(sources: readonly TimedSource[]): TimedSource[][] {
  const bursts: TimedSource[][] = [];
  for (const source of sources) {
    const previous = bursts.at(-1)?.at(-1);
    if (
      previous !== undefined &&
      Math.floor(source.capture_seconds) - Math.floor(previous.capture_seconds) <= BURST_GAP_SECONDS
    ) {
      bursts[bursts.length - 1].push(source);
    } else {
      bursts.push([source]);
    }
  }
  return bursts;
}

function lostReason(error: FocusWorkerLost, boundByBudget: boolean): string {
  if (!error.timedOut) return `The focus worker stopped while assessing it: ${error.message}`;
  return boundByBudget
    ? "The call's time ran out while the focus worker assessed it, so the worker was stopped"
    : `The focus worker took more than ${FOCUS_PHOTO_SECONDS} s on it, so it was stopped`;
}

function burstReply(burst: readonly TimedSource[], answers: ReadonlyMap<string, FocusAnswer>) {
  const answered = burst.flatMap((source) => {
    const answer = answers.get(source.photo_id);
    return answer === undefined ? [] : [{ photo_id: source.photo_id, answer }];
  });
  return {
    ranked: answered
      .flatMap(({ photo_id, answer }) => (answer.kind === "assessed" ? [{ photo_id, blur: answer.blurOnEdges }] : []))
      .sort((a, b) => b.blur - a.blur)
      .map(({ photo_id, blur }, index) => ({ photo_id, rank: index + 1, blur_on_edges: blur })),
    not_assessed: answered.flatMap(({ photo_id, answer }) =>
      answer.kind === "not_assessed"
        ? [{ photo_id, reason: answer.reason, ...(answer.detail === undefined ? {} : { detail: answer.detail }) }]
        : [],
    ),
  };
}

export async function assessFocus(
  args: AssessFocusArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options: CallOptions | undefined,
  worker: FocusWorker,
): Promise<PluginReply> {
  const photoLimitMs = FOCUS_PHOTO_SECONDS * 1000;
  const deadline = performance.now() + batchStartLimitMs(budgetMs);
  const session = await worker.start(Math.min(photoLimitMs, deadline - performance.now()));
  try {
    let read: PluginResponse;
    try {
      read = await dispatcher.call(
        "read_focus_sources",
        { photo_ids: args.photo_ids },
        deadline - performance.now(),
        options,
      );
    } catch (error) {
      if (!(error instanceof PluginTimeoutError)) throw error;
      return { result: { remaining: args.photo_ids, problem: `${SOURCES_NOT_READ}: ${error.message}` } };
    }
    if (read.error !== undefined) return read;
    const sources = (read.result?.data as { photos: PhotoSource[] } | undefined)?.photos ?? [];
    const failed: ItemFailure[] = sources
      .filter(({ capture_seconds }) => capture_seconds === undefined)
      .map(({ photo_id }) => ({ photo_id, reason: NO_CAPTURE_TIME }));
    const timed = sources
      .filter((source): source is TimedSource => source.capture_seconds !== undefined)
      .sort((a, b) => a.capture_seconds - b.capture_seconds);
    const answers = new Map<string, FocusAnswer>();
    let remaining: Input[] = [];
    for (const [index, source] of timed.entries()) {
      if (options?.signal?.aborted) throw new Error(REQUEST_CANCELLED);
      const limitMs = Math.min(photoLimitMs, deadline - performance.now());
      if (limitMs <= 0) {
        remaining = timed.slice(index).map(({ input }) => input);
        break;
      }
      let answer: FocusAnswer;
      try {
        answer = await session.assess(source, limitMs);
      } catch (error) {
        if (!(error instanceof FocusWorkerLost)) throw error;
        failed.push({ photo_id: source.photo_id, reason: lostReason(error, limitMs < photoLimitMs) });
        remaining = timed.slice(index + 1).map(({ input }) => input);
        break;
      }
      if (answer.kind === "failed") failed.push({ photo_id: source.photo_id, reason: answer.reason });
      else answers.set(source.photo_id, answer);
    }
    const bursts = burstsOf(timed)
      .map((burst) => burstReply(burst, answers))
      .filter(({ ranked, not_assessed }) => ranked.length + not_assessed.length > 0);
    return {
      result: {
        ...(bursts.length > 0 ? { data: { bursts } } : {}),
        failed,
        not_found: read.result?.not_found ?? [],
        remaining,
      },
    };
  } finally {
    session.stop();
  }
}
