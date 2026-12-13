import { DEFAULT_REQUEST_PORT, DEFAULT_RESPONSE_PORT } from "../bridge/ports.js";
import { DEFAULT_READ_ONLY } from "./settings.js";

export type ParsedCli =
  | { command: "stdio" | "install-plugin" | "install-focus" | "help" | "version" }
  | { command: "tools"; name?: string }
  | { command: "call"; name: string; args: Record<string, unknown> };

const SETTING_PREFIX = "LIGHTROOM_AGENT_";

const SETTINGS = [
  ["LIGHTROOM_AGENT_REQUEST_PORT", `plugin request port  (default ${DEFAULT_REQUEST_PORT})`],
  ["LIGHTROOM_AGENT_RESPONSE_PORT", `plugin response port (default ${DEFAULT_RESPONSE_PORT})`],
  ["LIGHTROOM_AGENT_TOOLSETS", "core plus develop, masks, or all (default core)"],
  ["LIGHTROOM_AGENT_READ_ONLY", `hide and refuse writes: true/1 or false/0 (default ${DEFAULT_READ_ONLY})`],
  ["LIGHTROOM_AGENT_SERVE_SKILL", "serve the bundled skill: true/1 or false/0 (default true)"],
  ["LIGHTROOM_AGENT_TOKEN_PATH", "auth token file      (default ~/.config/lightroom-agent/token)"],
] as const;

export function unsupportedSettings(
  env: NodeJS.ProcessEnv,
  platform: NodeJS.Platform = process.platform,
): string | undefined {
  const asHostReads = (name: string) => (platform === "win32" ? name.toUpperCase() : name);
  const supported: readonly string[] = SETTINGS.map(([name]) => name);
  const unknown = Object.keys(env)
    .filter((name) => asHostReads(name).startsWith(SETTING_PREFIX) && !supported.includes(asHostReads(name)))
    .sort();
  if (unknown.length === 0) return undefined;
  return `lightroom-agent does not read ${unknown.join(", ")}; the settings it reads are ${supported.join(", ")}`;
}

const HELP = `lightroom-agent — MCP bridge and CLI for Adobe Lightroom Classic

USAGE
  lightroom-agent [stdio]            Run MCP over stdio (default)
  lightroom-agent tools [name]       Print available tool schemas as JSON without connecting
  lightroom-agent call <tool> [json] Call a tool with JSON object arguments (default {})
  lightroom-agent install-plugin     Install or replace the bundled plug-in where Lightroom has it (else Modules)
  lightroom-agent install-focus      Download the focus worker and its models (AGPL-3.0 and MIT) from this version's release
  lightroom-agent --help | --version

ENV
${SETTINGS.map(([name, meaning]) => `  ${name.padEnd(34)}${meaning}`).join("\n")}
`;

export function parseCli(argv: string[]): ParsedCli {
  const args = argv.slice(2);
  if (args.length === 0) return { command: "stdio" };

  const first = args[0];
  if (first === "--help" || first === "-h") return { command: "help" };
  if (first === "--version" || first === "-v") return { command: "version" };

  if (first === "stdio") return { command: "stdio" };
  if (first === "install-plugin") return { command: "install-plugin" };
  if (first === "install-focus") return { command: "install-focus" };
  if (first === "tools") {
    if (args.length > 2) throw new Error("Usage: lightroom-agent tools [name]");
    return args.length === 2 ? { command: "tools", name: args[1] } : { command: "tools" };
  }
  if (first === "call") {
    if (args.length > 3) throw new Error("Usage: lightroom-agent call <tool> [json]");
    const name = args[1];
    if (!name?.trim()) throw new Error("A tool name is required. Usage: lightroom-agent call <tool> [json]");
    let params: unknown;
    try {
      params = JSON.parse(args[2] ?? "{}");
    } catch {
      throw new Error("Tool arguments must be valid JSON.");
    }
    if (params === null || typeof params !== "object" || Array.isArray(params)) {
      throw new Error("Tool arguments must be a JSON object.");
    }
    return { command: "call", name, args: params as Record<string, unknown> };
  }

  throw new Error(`Unknown command: ${first}\n\n${HELP}`);
}

export function helpText(): string {
  return HELP;
}
