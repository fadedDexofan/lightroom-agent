import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const SERVER = `
const fs = require("node:fs");
const behaviour = process.env.FAKE_SERVER_BEHAVIOUR;
const answered = process.env.FAKE_SERVER_ANSWERED;
const calls = process.env.FAKE_SERVER_CALLS;
const replies = JSON.parse(process.env.FAKE_SERVER_REPLIES ?? "{}");
const replyData = (name) => {
  const queued = replies[name];
  if (!Array.isArray(queued)) return { collections: [] };
  return queued.length > 1 ? queued.shift() : queued[0];
};
if (calls) fs.appendFileSync(calls, "started\\n");
if (behaviour === "dies") {
  process.stderr.write("first line\\nError: Cannot find module dist/index.js\\n");
  process.exit(3);
}
const token = process.env.LIGHTROOM_AGENT_TOKEN_PATH;
const wrongToken = token !== undefined && fs.readFileSync(token, "utf8") === "wrong-token-deadbeef";
const wrongPorts = process.env.LIGHTROOM_AGENT_REQUEST_PORT !== undefined;
const answers =
  behaviour === "accepts" || (behaviour === "refuses-wrong-settings" && !wrongToken && !wrongPorts);
let buffer = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buffer += chunk;
  let newline;
  while ((newline = buffer.indexOf("\\n")) !== -1) {
    const message = JSON.parse(buffer.slice(0, newline));
    buffer = buffer.slice(newline + 1);
    if (message.id === undefined) continue;
    let result = {};
    if (message.method === "tools/call") {
      if (calls) fs.appendFileSync(calls, message.params.name + "\\n");
      if (behaviour === "errors") {
        const error = { code: -32603, message: "Internal error" };
        process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: message.id, error }) + "\\n");
        continue;
      }
      result = behaviour === "refuses"
        ? { isError: true, content: [{ type: "text", text: process.env.FAKE_SERVER_REFUSAL }] }
        : answers
        ? { content: [{ type: "text", text: JSON.stringify({ outcome: "done", data: replyData(message.params.name) }) }] }
        : { isError: true, content: [{ type: "text", text: "Lightroom plug-in not connected" }] };
      if (answers && answered) fs.writeFileSync(answered, "yes");
    }
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: message.id, result }) + "\\n");
  }
});
process.stdin.on("end", () => process.exit(0));
`;

export function fakeServerBin(t, extraCommands = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-fake-server-"));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const bin = path.join(root, "bin");
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, "node"), `#!${process.execPath}\n${SERVER}`, { mode: 0o755 });
  for (const [name, script] of Object.entries(extraCommands)) {
    fs.writeFileSync(path.join(bin, name), script, { mode: 0o755 });
  }
  return { root, bin };
}
