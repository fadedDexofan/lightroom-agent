import type { Tool } from "@modelcontextprotocol/server";
import type { Toolset } from "./toolsets.js";
import { TOOL_CONTRACTS, toolsetsOf } from "./tool-contracts.js";
import { isReadOnlyContract, type ToolContract } from "./contracts/contract.js";

const DEVELOP_READ_SENTENCE =
  "Opens the photo in Develop, then restores module, source and selection. Runs one at a time with other Develop calls, and commits any slider change the user is making" +
  " in Develop at that moment.";
const DEVELOP_STATE_READ_SENTENCE =
  "Waits for the Develop calls before it, across every client; fails without effect" +
  " if its turn does not come within its time budget.";

const CROPPING_SENTENCE =
  "While Develop shows the crop tool, or a Develop tool Lightroom does not report, a call that would open a photo" +
  " or the masking or Remove tool in Develop is refused, failed with nothing written: finish or cancel the crop" +
  " in Lightroom, then call again.";

export function publishedDescription({
  description,
  rules,
  develop,
  checksCropTool,
  annotations,
}: Pick<ToolContract, "description" | "rules" | "develop" | "checksCropTool" | "annotations">): string {
  const developNote =
    develop === "reads"
      ? ` ${DEVELOP_STATE_READ_SENTENCE}`
      : develop === "drives" && isReadOnlyContract({ annotations })
        ? ` ${DEVELOP_READ_SENTENCE}`
        : "";
  const cropNote = develop === "drives" && !checksCropTool ? ` ${CROPPING_SENTENCE}` : "";
  const ruleNote = rules?.length ? ` Rules: ${rules.map((rule) => rule.text).join("; ")}.` : "";
  return `${description}${developNote}${cropNote}${ruleNote}`;
}

export const TOOL_DEFINITIONS: Tool[] = TOOL_CONTRACTS.map((contract) => ({
  name: contract.name,
  title: contract.title,
  annotations: contract.annotations,
  description: publishedDescription(contract),
  inputSchema: contract.inputSchema,
  ...(contract.alwaysLoad ? { _meta: { "anthropic/alwaysLoad": true } } : {}),
}));

export function listToolsHandler(toolsets: ReadonlySet<Toolset>, readOnly: boolean): { tools: Tool[] } {
  return {
    tools: TOOL_DEFINITIONS.filter((_tool, index) => {
      const contract = TOOL_CONTRACTS[index];
      return (
        toolsetsOf(contract).some((toolset) => toolsets.has(toolset)) && (!readOnly || isReadOnlyContract(contract))
      );
    }),
  };
}
