import { isJSONRPCRequest, McpServer, type Transport } from "@modelcontextprotocol/server";
import { serveStdio, StdioServerTransport, type StdioServerHandle } from "@modelcontextprotocol/server/stdio";
import type { SkillsExtension } from "@modelcontextprotocol/server/ext/skills";
import type { ToolCaller } from "../bridge/broker.js";
import type { ToolAccess } from "../tools/tool-access.js";
import { VERSION } from "../version.js";
import { SKILL_PROMPT } from "./skill-content.js";
import { getSkillPrompt } from "./skill-prompt.js";
import { SERVER_INSTRUCTIONS } from "./server-instructions.js";

export function createMcpServer(
  callTool: ToolCaller,
  access: ToolAccess,
  skills: SkillsExtension | null = null,
): McpServer {
  const mcp = new McpServer({ name: "lightroom-agent", version: VERSION }, { instructions: SERVER_INSTRUCTIONS });
  const server = mcp.server;
  server.registerCapabilities({ tools: {}, prompts: {} });
  server.setRequestHandler("tools/list", async () => access.tools);
  server.setRequestHandler("prompts/list", async () => ({ prompts: [SKILL_PROMPT] }));
  server.setRequestHandler("prompts/get", async (request) => getSkillPrompt(request.params.name));

  const restricted = access.restrict(callTool);
  server.setRequestHandler("tools/call", async (request, ctx) => {
    const { name, arguments: args } = request.params;
    const progressToken = request.params._meta?.progressToken;
    return restricted(name, args, {
      signal: ctx.mcpReq.signal,
      onProgress:
        progressToken === undefined
          ? undefined
          : (progress) => {
              void ctx.mcpReq
                .notify({ method: "notifications/progress", params: { progressToken, ...progress } })
                .catch(() => {});
            },
    });
  });

  skills?.attach(mcp);
  return mcp;
}

export function serveMcp(options: {
  callTool: ToolCaller;
  access: ToolAccess;
  skills: SkillsExtension | null;
  onConnect: () => void;
  transport?: Transport;
}): StdioServerHandle {
  const wire = options.transport ?? new StdioServerTransport();
  const handle = serveStdio(() => createMcpServer(options.callTool, options.access, options.skills), {
    transport: wire,
  });
  const deliver = wire.onmessage;
  let connected = false;
  wire.onmessage = (message, extra) => {
    if (!connected && isJSONRPCRequest(message) && message.method !== "server/discover") {
      connected = true;
      options.onConnect();
    }
    deliver?.(message, extra);
  };
  return handle;
}
