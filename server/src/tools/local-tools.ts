import type { ToolCaller } from "../bridge/broker.js";
import { timedCall } from "../bridge/timing-log.js";
import { isReadOnlyContract, type LocalTool, type ToolArgs } from "./contracts/contract.js";
import { finishLost, finishReply, refusedResponse, toolResponse, type ToolResponse } from "./tool-result.js";
import { reasonOf } from "./input-batch.js";
import { CHECKED_CONTRACTS, type CheckedContract, validateToolArgs } from "./validate-args.js";

function localToolOf(name: string): { checked: CheckedContract; run: LocalTool } | undefined {
  const checked = CHECKED_CONTRACTS.get(name);
  return checked && "local" in checked.contract.run ? { checked, run: checked.contract.run.local } : undefined;
}

export function isLocalTool(name: string): boolean {
  return localToolOf(name) !== undefined;
}

async function runLocalTool(checked: CheckedContract, run: LocalTool, args: unknown): Promise<ToolResponse> {
  const values = (args ?? {}) as ToolArgs;
  const invalid = validateToolArgs(checked, values);
  if (invalid) return refusedResponse(invalid);
  const readOnly = isReadOnlyContract(checked.contract);
  try {
    return toolResponse(finishReply(readOnly, await run(values)));
  } catch (error) {
    return toolResponse(finishLost(readOnly, reasonOf(error), false));
  }
}

export function withLocalTools(next: ToolCaller): ToolCaller {
  return (name, args, options) => {
    const local = localToolOf(name);
    return local ? timedCall(name, () => runLocalTool(local.checked, local.run, args)) : next(name, args, options);
  };
}
