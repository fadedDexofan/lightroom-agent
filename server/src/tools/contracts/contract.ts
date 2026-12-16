import type { Tool } from "@modelcontextprotocol/server";
import type { Toolset } from "../toolsets.js";
import type { CallOptions, Dispatcher } from "../../bridge/dispatcher.js";
import type { PluginReply } from "../tool-result.js";

export type InputSchema = Tool["inputSchema"];

export type DevelopUse = "drives" | "settings" | "reads";

export interface PluginAction {
  name: string;
  plugin: string;
  develop?: DevelopUse;
  checksCropTool?: true;
}

export interface ToolContract {
  name: string;
  toolset: Toolset;
  preflight?: string;
  title: string;
  annotations: {
    readOnlyHint: boolean;
    destructiveHint?: boolean;
    openWorldHint: boolean;
  };
  description: string;
  run: { plugin: string } | { server: ServerTool } | { local: LocalTool } | { job: "get" | "cancel" };
  duration?: "long";
  develop?: DevelopUse;
  checksCropTool?: true;
  inputSchema: InputSchema;
  rules?: readonly ArgumentRule[];
  alwaysLoad?: true;
}

export type ToolArgs = Readonly<Record<string, unknown>>;

export interface ArgumentRule {
  text: string;
  holds: (args: ToolArgs) => boolean;
  where?: (args: ToolArgs) => string | undefined;
}

export type ServerTool = (
  args: unknown,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
) => Promise<PluginReply>;

export type LocalTool = (args: unknown) => Promise<PluginReply>;

export const localTool =
  <A>(run: (args: A) => Promise<PluginReply>): LocalTool =>
  (args) =>
    run(args as A);

export const serverTool =
  <A>(
    run: (
      args: A,
      dispatcher: Pick<Dispatcher, "call">,
      budgetMs: number,
      options?: CallOptions,
    ) => Promise<PluginReply>,
  ): ServerTool =>
  (args, dispatcher, budgetMs, options) =>
    run(args as A, dispatcher, budgetMs, options);

export function isReadOnlyContract({ annotations }: Pick<ToolContract, "annotations">): boolean {
  return annotations.readOnlyHint === true;
}
