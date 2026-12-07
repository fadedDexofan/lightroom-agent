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
  master_photo_id?: string;
}

interface Original {
  lead: PhotoSource;
  members: PhotoSource[];
}

type TimedOriginal = Original & { lead: { capture_seconds: number } };

function originalsOf(sources: readonly PhotoSource[]): Original[] {
  const byOriginal = new Map<string, PhotoSource[]>();
  for (const source of sources) {
    const key = source.master_photo_id ?? source.photo_id;
    byOriginal.set(key, [...(byOriginal.get(key) ?? []), source]);
  }
  return [...byOriginal].map(([key, members]) => ({
    lead: members.find(({ photo_id }) => photo_id === key) ?? members[0],
    members,
  }));
}

function burstsOf(originals: readonly TimedOriginal[]): TimedOriginal[][] {
  const bursts: TimedOriginal[][] = [];
  for (const original of originals) {
    const previous = bursts.at(-1)?.at(-1);
    if (
      previous !== undefined &&
      Math.floor(original.lead.capture_seconds) - Math.floor(previous.lead.capture_seconds) <= BURST_GAP_SECONDS
    ) {
      bursts[bursts.length - 1].push(original);
    } else {
      bursts.push([original]);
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

function failedEach(original: Original, reason: string): ItemFailure[] {
  return original.members.map(({ photo_id }) => ({ photo_id, reason }));
}

function inputsOf(originals: readonly Original[]): Input[] {
  return originals.flatMap(({ members }) => members.map(({ input }) => input));
}

function sameOriginal({ lead, members }: Original) {
  const others = members.filter((member) => member !== lead).map(({ photo_id }) => photo_id);
  return others.length > 0 ? { same_original: others } : {};
}

function burstReply(burst: readonly TimedOriginal[], answers: ReadonlyMap<Original, FocusAnswer>) {
  const answered = burst.flatMap((original) => {
    const answer = answers.get(original);
    return answer === undefined ? [] : [{ original, answer }];
  });
  return {
    ranked: answered
      .flatMap(({ original, answer }) => (answer.kind === "assessed" ? [{ original, blur: answer.blurOnEdges }] : []))
      .sort((a, b) => b.blur - a.blur)
      .map(({ original, blur }, index) => ({
        photo_id: original.lead.photo_id,
        rank: index + 1,
        blur_on_edges: blur,
        ...sameOriginal(original),
      })),
    not_assessed: answered.flatMap(({ original, answer }) =>
      answer.kind === "not_assessed"
        ? [
            {
              photo_id: original.lead.photo_id,
              reason: answer.reason,
              ...(answer.detail === undefined ? {} : { detail: answer.detail }),
              ...sameOriginal(original),
            },
          ]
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
    const originals = originalsOf(sources);
    const failed: ItemFailure[] = originals
      .filter(({ lead }) => lead.capture_seconds === undefined)
      .flatMap((original) => failedEach(original, NO_CAPTURE_TIME));
    const timed = originals
      .filter((original): original is TimedOriginal => original.lead.capture_seconds !== undefined)
      .sort((a, b) => a.lead.capture_seconds - b.lead.capture_seconds);
    const answers = new Map<Original, FocusAnswer>();
    let remaining: Input[] = [];
    for (const [index, original] of timed.entries()) {
      if (options?.signal?.aborted) throw new Error(REQUEST_CANCELLED);
      const limitMs = Math.min(photoLimitMs, deadline - performance.now());
      if (limitMs <= 0) {
        remaining = inputsOf(timed.slice(index));
        break;
      }
      let answer: FocusAnswer;
      try {
        answer = await session.assess(original.lead, limitMs);
      } catch (error) {
        if (!(error instanceof FocusWorkerLost)) throw error;
        failed.push(...failedEach(original, lostReason(error, limitMs < photoLimitMs)));
        remaining = inputsOf(timed.slice(index + 1));
        break;
      }
      if (answer.kind === "failed") failed.push(...failedEach(original, answer.reason));
      else answers.set(original, answer);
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
