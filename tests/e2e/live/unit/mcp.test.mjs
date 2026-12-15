import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { McpSession, PluginNotReady } from "../lib/mcp.mjs";
import { fakeServerBin } from "./fake-server.mjs";
import { NO_OWNER_MESSAGE, unreachableOwnerMessage } from "../../../../server/dist/bridge/bridge.js";
import { NOT_CONNECTED_TO_OWNER_MESSAGE } from "../../../../server/dist/bridge/broker.js";
import { Dispatcher } from "../../../../server/dist/bridge/dispatcher.js";
import { classifyUnresponsive, SHADOW_BRIDGE, STALE_LISTENER } from "../../../../server/dist/bridge/port-owner.js";
import { readToken } from "../../../../server/dist/bridge/token.js";
import { NOT_CONNECTED_MESSAGE } from "../../../../server/dist/tools/tool-handler.js";
import { refusedResponse } from "../../../../server/dist/tools/tool-result.js";

test("progress notifications stay associated with the live request", async () => {
  const session = new McpSession();
  const sent = [];
  session.send = (message) => sent.push(message);
  const progress = [];
  const pending = session.rpc("tools/call", { name: "export_photos" }, 1000, {
    onProgress: (value) => progress.push(value),
  });

  session.onStdout(
    '{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"unrelated","progress":9}}\n',
  );
  session.onStdout(
    '{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":"live-1","progress":1,"total":2}}\n',
  );
  session.onStdout('{"jsonrpc":"2.0","id":1,"result":{"exported":2}}\n');

  assert.deepEqual(await pending, { exported: 2 });
  assert.deepEqual(progress, [{ progressToken: "live-1", progress: 1, total: 2 }]);
  assert.deepEqual(sent[0].params._meta, { progressToken: "live-1" });
});

test("client cancel sends the request id and ignores a late result", async () => {
  const session = new McpSession();
  const sent = [];
  session.send = (message) => sent.push(message);
  const controller = new AbortController();
  const pending = session.rpc("tools/call", { name: "import_photos" }, 1000, { signal: controller.signal });
  const rejected = assert.rejects(pending, /cancelled/);

  controller.abort();
  await rejected;
  session.onStdout('{"jsonrpc":"2.0","id":1,"result":{"imported":[{"path":"/photo.jpg","photo_id":"1"}]}}\n');

  assert.deepEqual(sent[1], {
    jsonrpc: "2.0",
    method: "notifications/cancelled",
    params: { requestId: 1, reason: "Live test cancellation" },
  });
  assert.equal(session.pending.size, 0);
});

test("a tool answer keeps every image block in order beside the envelope", async () => {
  const session = new McpSession();
  session.send = () => {};
  const pending = session.tool("get_photo_detail", { photo_ids: ["1"], regions: [] });
  const content = [
    { type: "text", text: '{"outcome":"done","data":{"regions":[{"image_index":1},{"image_index":2}]}}' },
    { type: "image", data: "AAA", mimeType: "image/jpeg" },
    { type: "image", data: "BBB", mimeType: "image/jpeg" },
  ];
  session.onStdout(`${JSON.stringify({ jsonrpc: "2.0", id: 1, result: { content } })}\n`);

  const answer = await pending;
  assert.deepEqual(
    answer.images.map((image) => image.data),
    ["AAA", "BBB"],
  );
  assert.equal(answer.image.data, "AAA");
  assert.equal(answer.data.regions.length, 2);
});

test("toolOrThrow keeps the outcome beside the reason when a mask restore is unconfirmed", async () => {
  const session = new McpSession();
  session.send = () => {};
  const pending = session.toolOrThrow("create_range_mask", { photo_ids: ["1"], type: "depth" });
  const error = "The previous masks could not be confirmed restored: Lightroom read no depth map for this photo";
  const text = JSON.stringify({ outcome: "unknown", error });
  const result = { isError: true, content: [{ type: "text", text }] };
  session.onStdout(`${JSON.stringify({ jsonrpc: "2.0", id: 1, result })}\n`);

  await assert.rejects(pending, { message: `create_range_mask: ${text}`, cause: { outcome: "unknown", error } });
});

test("a server that exits at start names its exit code and the end of its stderr", async (t) => {
  const { bin } = fakeServerBin(t);
  const saved = { PATH: process.env.PATH, FAKE_SERVER_BEHAVIOUR: process.env.FAKE_SERVER_BEHAVIOUR };
  t.after(() => {
    for (const [name, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[name];
      else process.env[name] = value;
    }
  });
  process.env.PATH = bin;
  process.env.FAKE_SERVER_BEHAVIOUR = "dies";
  const session = new McpSession();

  await assert.rejects(session.start(), /server exited with code 3[\s\S]*Error: Cannot find module dist\/index\.js/);
  await session.stop();
});

const REFUSAL =
  '{"outcome":"failed","error":"Lightroom\'s installed plug-in is another build, so this server leaves it alone and does not connect to Lightroom."}';

const ANSWERED = null;

async function underClock(t, start) {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  let settled;
  start().then(
    () => (settled = { done: true }),
    (error) => (settled = { error }),
  );
  while (!settled) {
    await new Promise((resolve) => setImmediate(resolve));
    t.mock.timers.tick(500);
  }
  t.mock.timers.reset();
  return settled;
}

function answering(session, texts) {
  const asked = [];
  session.tool = async (name) => {
    asked.push(name);
    const text = texts[Math.min(asked.length, texts.length) - 1];
    return text === ANSWERED ? { isError: false, text: '{"outcome":"done"}' } : { isError: true, text };
  };
  return asked;
}

const refused = (error) => JSON.stringify({ outcome: "failed", error });

async function unsentReason(dispatcher) {
  try {
    await dispatcher.call("ping", {}, 5000);
  } catch (error) {
    return error.message;
  }
  throw new Error("the ping was sent");
}

async function recoverableStates(t) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-wait-states-"));
  const saved = process.env.LIGHTROOM_AGENT_TOKEN_PATH;
  t.after(() => {
    fs.rmSync(directory, { recursive: true, force: true });
    if (saved === undefined) delete process.env.LIGHTROOM_AGENT_TOKEN_PATH;
    else process.env.LIGHTROOM_AGENT_TOKEN_PATH = saved;
  });
  const tokenDispatcher = (send) =>
    new Dispatcher({ send, getToken: () => readToken(), connectionGeneration: () => 0 });
  const empty = path.join(directory, "empty");
  fs.writeFileSync(empty, "\n");
  process.env.LIGHTROOM_AGENT_TOKEN_PATH = path.join(directory, "missing");
  const missingToken = await unsentReason(tokenDispatcher(() => true));
  process.env.LIGHTROOM_AGENT_TOKEN_PATH = empty;
  const emptyToken = await unsentReason(tokenDispatcher(() => true));
  const dropped = await unsentReason(
    new Dispatcher({ send: () => false, getToken: () => "token", connectionGeneration: () => 0 }),
  );
  const lightroom = { pid: 4242, command: "Adobe Lightroom Classic" };
  const provider = fs.readFileSync(
    new URL("../../../../plugin/LightroomAgent.lrplugin/PluginInfoProvider.lua", import.meta.url),
    "utf8",
  );
  const mismatch = provider.match(/TOKEN_MISMATCH_MESSAGE = "([^"]*)"\s*\.\.\s*"([^"]*)"/);
  return {
    "not connected": NOT_CONNECTED_MESSAGE,
    "not connected to the owner": NOT_CONNECTED_TO_OWNER_MESSAGE,
    "no owner yet": NO_OWNER_MESSAGE,
    "ports connected but unresponsive": SHADOW_BRIDGE.message,
    "a stale listener": STALE_LISTENER.message,
    "a foreign port owner": classifyUnresponsive([{ port: 1, listener: { pid: 7, command: "nc" }, otherClients: [] }])
      .message,
    "other clients": classifyUnresponsive([
      { port: 1, listener: lightroom, otherClients: [{ pid: 8, command: "node" }] },
    ]).message,
    "a missing token file": missingToken,
    "an empty token file": emptyToken,
    "a dropped socket": dropped,
    "a ping refused for its token": `${mismatch[1]}${mismatch[2]}`,
  };
}

test("the plug-in wait keeps polling each state the server recovers from", async (t) => {
  for (const [state, text] of Object.entries(await recoverableStates(t))) {
    const session = new McpSession();
    const asked = answering(session, [refused(text), ANSWERED]);

    const settled = await underClock(t, () => session.waitUntilPluginAnswers());

    assert.deepEqual(settled, { done: true }, state);
    assert.equal(asked.length, 2, state);
  }
});

for (const [refusal, text] of Object.entries({
  "another build": REFUSAL,
  "pairing lost": refused(
    "This server's build does not match its plug-in folder; rebuild it (npm --prefix server run build in the checkout), then restart your client.",
  ),
  "another error reply": refused("Lightroom returned no collections"),
})) {
  test(`the plug-in wait stops at the server's refusal and names it: ${refusal}`, async (t) => {
    const session = new McpSession();
    const asked = answering(session, ["Lightroom plugin not connected. Bring Lightroom to the front.", text]);

    const { error } = await underClock(t, () => session.waitUntilPluginAnswers());

    assert.ok(error.message.includes(text), error.message);
    assert.ok(!(error instanceof PluginNotReady));
    assert.equal(asked.length, 2);
  });
}

function replying(session, replies) {
  const sent = [];
  session.send = (message) => {
    sent.push(message);
    const reply = replies[Math.min(sent.length, replies.length) - 1];
    setImmediate(() => session.onStdout(`${JSON.stringify({ jsonrpc: "2.0", id: message.id, ...reply })}\n`));
  };
  return sent;
}

test("the plug-in wait stops at a JSON-RPC error reply and names it", async () => {
  const session = new McpSession();
  const sent = replying(session, [{ error: { code: -32603, message: "Internal error" } }]);

  await assert.rejects(session.waitUntilPluginAnswers(), /refused to reach the plugin: .*-32603.*Internal error/);
  assert.equal(sent.length, 1);
});

test("the plug-in wait keeps polling a JSON-RPC error reply that names a state the server recovers from", async (t) => {
  const session = new McpSession();
  const sent = replying(session, [
    { error: { code: -32603, message: NOT_CONNECTED_MESSAGE } },
    { result: { content: [{ type: "text", text: '{"outcome":"done"}' }] } },
  ]);

  const settled = await underClock(t, () => session.waitUntilPluginAnswers());

  assert.deepEqual(settled, { done: true });
  assert.equal(sent.length, 2);
});

test("the plug-in wait keeps polling through its own request timeout", async (t) => {
  const session = new McpSession();
  const sent = [];
  session.send = (message) => sent.push(message);

  const settled = await underClock(t, () => session.waitUntilPluginAnswers());

  assert.ok(settled.error instanceof PluginNotReady, settled.error?.message);
  assert.match(settled.error.message, /last answer: rpc timeout after 14500 ms/);
  assert.equal(sent.length, 2);
});

test("the plug-in wait stops at the owner refusal the server answers after its 10 s wait for a role", async (t) => {
  const session = new McpSession();
  const refusal = unreachableOwnerMessage(4242);
  const sent = [];
  session.send = (message) => {
    sent.push(message);
    const reply = {
      jsonrpc: "2.0",
      id: message.id,
      result: refusedResponse(refusal),
    };
    setTimeout(() => session.onStdout(`${JSON.stringify(reply)}\n`), 10_000);
  };

  const { error } = await underClock(t, () => session.waitUntilPluginAnswers());

  assert.ok(
    error.message.includes(
      `the server refused to reach the plugin: ${JSON.stringify({ outcome: "failed", error: refusal })}`,
    ),
    error.message,
  );
  assert.ok(!(error instanceof PluginNotReady));
  assert.equal(sent.length, 1);
});

test("the plug-in wait times out naming the server's last answer", async (t) => {
  const session = new McpSession();
  answering(session, ["Lightroom plugin not connected. Bring Lightroom to the front."]);

  const settled = await underClock(t, () => session.waitUntilPluginAnswers());

  assert.ok(settled.error instanceof PluginNotReady, settled.error.message);
  assert.match(settled.error.message, /did not answer within 30s/);
  assert.match(settled.error.message, /Lightroom plugin not connected\. Bring Lightroom to the front\./);
});
