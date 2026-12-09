import type { ToolCaller } from "../bridge/broker.js";
import { isReadOnlyContract, type ToolArgs } from "./contracts/contract.js";
import { finishLost, finishReply, refusedResponse, toolResponse, type ToolResponse } from "./tool-result.js";
import { reasonOf } from "./input-batch.js";
import { CHECKED_CONTRACTS, type CheckedContract, validateToolArgs } from "./validate-args.js";

export function isLocalTool(name: string): boolean {
  const checked = CHECKED_CONTRACTS.get(name);
  return checked !== undefined && "local" in checked.contract.run;
}

export async function runLocalTool(checked: CheckedContract, args: unknown): Promise<ToolResponse> {
  const { contract } = checked;
  if (!("local" in contract.run)) throw new Error(`${contract.name} is not a local tool`);
  const values = (args ?? {}) as ToolArgs;
  const invalid = validateToolArgs(checked, values);
  if (invalid) return refusedResponse(invalid);
  const readOnly = isReadOnlyContract(contract);
  try {
    return toolResponse(finishReply(readOnly, await contract.run.local(values)));
  } catch (error) {
    return toolResponse(finishLost(readOnly, reasonOf(error), false));
  }
}

export function withLocalTools(next: ToolCaller): ToolCaller {
  return (name, args, options) => {
    const checked = CHECKED_CONTRACTS.get(name);
    return checked && "local" in checked.contract.run ? runLocalTool(checked, args) : next(name, args, options);
  };
}
