import {
  REQUEST_CANCELLED,
  PluginNotSentError,
  PluginTimeoutError,
  requireCallBudget,
  pluginCaller,
  type Dispatcher,
  type CallOptions,
} from "../bridge/dispatcher.js";
import type { ToolCaller, ToolCallOptions } from "../bridge/broker.js";
import { Jobs } from "./jobs.js";
import { timedCall } from "../bridge/timing-log.js";
import { DevelopQueue, type DevelopTurn } from "../develop/develop-queue.js";
import { developUseOf } from "./tool-contracts.js";
import { isReadOnlyContract, type ToolArgs } from "./contracts/contract.js";
import { TIMEOUT_MS_BY_DURATION } from "./tool-durations.js";
import {
  finishLost,
  finishReply,
  inputFailure,
  refusedResponse,
  toolResponse,
  unknownToolResponse,
  type PluginReply,
  type Input,
} from "./tool-result.js";
import { CHECKED_CONTRACTS, validateToolArgs } from "./validate-args.js";

export interface ToolHandlerDeps {
  dispatcher: Pick<Dispatcher, "call">;
  admitted: (signedFor?: ToolCallOptions["signedFor"]) => number | { generation: number; reason: string };
  jobs?: Jobs;
  oneShot?: boolean;
  settleReadiness?: () => Promise<void>;
}

export const BACKGROUND_UNAVAILABLE = "background requires a long-lived MCP server.";

export const NOT_CONNECTED_MESSAGE =
  "Lightroom plugin not connected. Bring Lightroom to the front or click 'Start Server' in Plug-in Manager.";

export const NOT_CONNECTED_DETAILS =
  "Lightroom plugin not connected. If Lightroom is already open, bring its window to the front once: " +
  "Lightroom starts plug-ins only after its window is first activated, so a Lightroom launched hidden or " +
  "in the background has not started the server yet. Otherwise open Lightroom and click 'Start Server' " +
  "in Plug-in Manager.";

const CONNECTION_CHANGED_MESSAGE =
  "The Lightroom connection this call arrived on was lost or replaced, so nothing more " +
  "of it was sent. Read the state before calling again.";

export function createCallToolHandler(deps: ToolHandlerDeps): ToolCaller {
  const call = pluginCaller(deps.dispatcher);
  const queue = new DevelopQueue();
  const jobs = deps.jobs ?? new Jobs();
  const handle: ToolCaller = async (name, args, options) => {
    const checked = CHECKED_CONTRACTS.get(name);
    if (!checked) return unknownToolResponse(name);
    const { contract } = checked;
    const values = (args ?? {}) as ToolArgs;
    const invalid = validateToolArgs(checked, values);
    if (invalid) return refusedResponse(invalid);

    const { run } = contract;
    if ("job" in run) return toolResponse(jobs.handle(run.job, values.job_id as string));
    const { background, ...params } = values;
    if (background && deps.oneShot) return refusedResponse(BACKGROUND_UNAVAILABLE);

    await deps.settleReadiness?.();
    const generation = deps.admitted(options?.signedFor);
    if (typeof generation !== "number") return refusedResponse(generation.reason);
    const withdrawn = (): string | null => {
      const admitted = deps.admitted();
      if (admitted === generation) return null;
      return typeof admitted !== "number" && admitted.generation === generation
        ? admitted.reason
        : CONNECTION_CHANGED_MESSAGE;
    };
    const readOnly = isReadOnlyContract(contract);
    const budgetMs = TIMEOUT_MS_BY_DURATION[contract.duration ?? "quick"];
    let held: DevelopTurn | null = null;
    const execute = (input: ToolArgs, options?: CallOptions, dispatched?: () => void): Promise<PluginReply> => {
      const send: Dispatcher["call"] = async (action, params, timeoutMs, callOptions) => {
        const reason = withdrawn();
        if (reason !== null) throw new PluginNotSentError(reason);
        const dispatch = (budget: number) => {
          requireCallBudget(budget, callOptions);
          dispatched?.();
          return call(action, params, budget, callOptions);
        };
        const dispatchWithin = (turn: DevelopTurn, budget: number) =>
          dispatch(budget).catch((error: unknown) => {
            if (error instanceof PluginTimeoutError) turn.outlive(error.settled);
            throw error;
          });
        if (held) return dispatchWithin(held, timeoutMs);
        if (!developUseOf(action)) return dispatch(timeoutMs);
        const turn = await queue.run(name, timeoutMs, callOptions?.signal, (own) => {
          const late = withdrawn();
          if (late !== null) throw new PluginNotSentError(late);
          return dispatchWithin(own, own.remainingMs);
        });
        if (!turn.ran) throw new PluginNotSentError(turn.reason);
        return turn.value;
      };

      return "server" in run
        ? run.server(input, { call: send }, held?.remainingMs ?? budgetMs, options)
        : send(name, input, budgetMs, options);
    };
    const lost = (error: unknown) =>
      finishLost(readOnly, failureText(name, readOnly, error), !(error instanceof PluginNotSentError));
    if (background) {
      if (options?.signal?.aborted) return refusedResponse(REQUEST_CANCELLED);
      return toolResponse(
        jobs.start(name, params.photo_ids as Input[], async (photo_ids, options, dispatched) => {
          try {
            return await execute({ ...params, photo_ids }, options, dispatched);
          } catch (error) {
            const failure = lost(error);
            const problem = failure.error;
            return {
              result:
                failure.outcome === "unknown"
                  ? { unknown: photo_ids.map((id) => inputFailure(id, problem)), problem }
                  : { remaining: photo_ids, problem },
            };
          }
        }),
      );
    }
    try {
      if ("server" in run && contract.develop) {
        const turn = await queue.run(name, budgetMs, options?.signal, async (own) => {
          const reason = withdrawn();
          if (reason !== null) return refusedResponse(reason);
          held = own;
          return toolResponse(finishReply(readOnly, await execute(params, options)));
        });
        return turn.ran ? turn.value : refusedResponse(turn.reason);
      }
      return toolResponse(finishReply(readOnly, await execute(params, options)));
    } catch (error) {
      return toolResponse(lost(error));
    }
  };
  return (name, args, options) => timedCall(name, () => handle(name, args, options));
}

function failureText(name: string, readOnly: boolean, error: unknown): string {
  if (error instanceof PluginTimeoutError && !readOnly) {
    return (
      `Lightroom did not answer within ${error.timeoutMs / 1000}s, so the result of ${name} is unknown:` +
      " it may have been applied or may still be running. Read the current state before retrying."
    );
  }
  return error instanceof Error ? error.message : String(error);
}
