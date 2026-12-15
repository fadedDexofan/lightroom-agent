import {
  PluginTimeoutError,
  REQUEST_CANCELLED,
  requireCallBudget,
  type CallOptions,
  type Dispatcher,
  type PluginResponse,
} from "../bridge/dispatcher.js";
import { batchStartLimitMs, reasonOf, SAVED_SETTINGS_REPLY_RESERVE_MS } from "../tools/input-batch.js";
import type { Input, ItemFailure, PluginReply } from "../tools/tool-result.js";
import {
  FocusUnavailable,
  FocusWorkerLost,
  type FocusAnswer,
  type FocusSession,
  type FocusWorker,
} from "./focus-worker.js";

export const MAX_FOCUS_PHOTOS = 500;
export const BURST_GAP_SECONDS = 3;
export const FOCUS_PHOTO_SECONDS = 15;
const PROJECTION_RESERVE_MS = 10_000;

export const focusInferenceLimitMs = (budgetMs: number) => batchStartLimitMs(budgetMs) - PROJECTION_RESERVE_MS;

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

type Answer = Exclude<FocusAnswer, { kind: "failed" }>;
type Point = { x: number; y: number };
type Position =
  | { absent: string; stored_size?: never }
  | ({ stored_size: [number, number]; warning?: string } & (
      | { absent: "outside_frame" | "unsupported_warp" }
      | { box: Point & { width: number; height: number }; eye?: Point; eye_absent?: "outside_frame" }
    ));

async function projectSubjects(
  answers: ReadonlyMap<Original, Answer>,
  dispatcher: Pick<Dispatcher, "call">,
  deadline: number,
  options?: CallOptions,
): Promise<Map<string, Position>> {
  const photos = [...answers].flatMap(([{ lead, members }, answer]) =>
    answer.kind === "assessed" ? members.map(({ photo_id }) => ({ photo_id, path: lead.path, ...answer.stored })) : [],
  );
  const unavailable = (absent: string) => new Map(photos.map(({ photo_id }) => [photo_id, { absent }] as const));
  if (!photos.length) return new Map();
  if (options?.signal?.aborted) throw new Error(REQUEST_CANCELLED);
  const left = deadline - performance.now();
  const projectionOptions = { ...options, minimumMs: SAVED_SETTINGS_REPLY_RESERVE_MS };
  let reply: PluginResponse;
  try {
    requireCallBudget(left, projectionOptions);
    reply = await dispatcher.call("project_focus_subjects", { photos }, left, projectionOptions);
  } catch (error) {
    if (options?.signal?.aborted) throw error;
    return unavailable(error instanceof PluginTimeoutError ? "out_of_time" : reasonOf(error));
  }
  if (reply.error !== undefined) return unavailable(reply.error);
  const positions = new Map<string, Position>();
  const parts = reply.result;
  const data = parts?.data as { results: { photo_id: string; subject: Position }[] } | undefined;
  for (const row of data?.results ?? []) positions.set(row.photo_id, row.subject);
  for (const item of parts?.failed ?? []) {
    if ("photo_id" in item) positions.set(item.photo_id, { absent: item.reason });
  }
  for (const id of parts?.not_found ?? []) positions.set(String(id), { absent: "not_found" });
  for (const id of parts?.remaining ?? []) positions.set(String(id), { absent: parts?.problem ?? "out_of_time" });
  return positions;
}

function burstReply(
  burst: readonly TimedOriginal[],
  answers: ReadonlyMap<Original, Answer>,
  positions: ReadonlyMap<string, Position>,
) {
  const answered = burst.flatMap((original) => {
    const answer = answers.get(original);
    if (!answer) return [];
    const photo = ({ photo_id }: PhotoSource) => {
      if (answer.kind === "not_assessed") return { photo_id };
      const position = positions.get(photo_id) ?? { absent: "projection_unavailable" };
      return { photo_id, subject: { kind: answer.subject, ...position } };
    };
    const others = original.members.filter((member) => member !== original.lead).map(photo);
    const row = { ...photo(original.lead), ...(others.length ? { same_original: others } : {}) };
    return [{ row, answer }];
  });
  return {
    ranked: (["eye", "subject"] as const).flatMap((reading) =>
      answered
        .flatMap(({ row, answer }) =>
          answer.kind === "assessed" && answer.reading === reading
            ? [{ ...row, reading, blur_on_edges: answer.blur_on_edges }]
            : [],
        )
        .sort((a, b) => b.blur_on_edges - a.blur_on_edges)
        .map((row, index, ranked) => ({
          ...row,
          rank: index + 1,
          size: ranked.length,
        })),
    ),
    not_assessed: answered.flatMap(({ row, answer }) =>
      answer.kind === "not_assessed"
        ? [
            {
              ...row,
              reason: answer.reason,
              ...("detail" in answer ? { detail: answer.detail } : {}),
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
  const started = performance.now();
  const deadline = started + batchStartLimitMs(budgetMs);
  const inferenceDeadline = started + focusInferenceLimitMs(budgetMs);
  let session: FocusSession;
  try {
    session = await worker.start(Math.min(photoLimitMs, deadline - performance.now()));
  } catch (error) {
    if (!(error instanceof FocusWorkerLost)) throw error;
    const problem = `The focus worker did not start: ${error.message}`;
    if (!error.timedOut) throw new FocusUnavailable(problem, "reinstall");
    return { result: { remaining: args.photo_ids, problem } };
  }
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
    const answers = new Map<Original, Answer>();
    let remaining: Input[] = [];
    for (const [index, original] of timed.entries()) {
      if (options?.signal?.aborted) throw new Error(REQUEST_CANCELLED);
      const limitMs = Math.min(photoLimitMs, inferenceDeadline - performance.now());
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
    const positions = await projectSubjects(answers, dispatcher, deadline, options);
    const bursts = burstsOf(timed)
      .map((burst) => burstReply(burst, answers, positions))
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
