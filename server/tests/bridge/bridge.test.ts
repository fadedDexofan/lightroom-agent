import { describe, it, expect, afterEach, vi } from 'vitest';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { FakePlugin } from '../helpers/fake-plugin.js';
import { expectedIdentity } from '../../src/bridge/contract-lua.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';
import { envelopeOf } from '../helpers/envelope.js';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { Bridge, NO_OWNER_MESSAGE, unreachableOwnerMessage, type Leader } from '../../src/bridge/bridge.js';
import {
  BrokerClient,
  BrokerServer,
  NOT_CONNECTED_TO_OWNER_MESSAGE,
  OWNER_LOST_MESSAGE,
  brokerPath,
  signNonce,
  type ToolCaller,
} from '../../src/bridge/broker.js';
import { acquireInstanceLock, LockHeldError, type InstanceLock } from '../../src/bridge/instance-lock.js';
import { toolResponse, type ToolResponse } from '../../src/tools/tool-result.js';
import { TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';
import { MAX_IMAGE_BYTES } from '../../src/export/preview-sizes.js';
import { MAX_REPLY_BYTES } from '../../src/tools/reply-limit.js';
import type { ServerIdentity } from '../../src/bridge/server-identity.js';
import { PairingLost } from '../../src/bridge/plugin-pairing.js';

const SERVER: ServerIdentity = { version: '1.0.0', build: 's1', plugin: 'b1' };

function errorText(resp: ToolResponse): string {
  return String(envelopeOf(resp).error);
}

function text(resp: ToolResponse): string {
  return resp.content[0]?.text ?? '';
}

function ok(body: string): ToolResponse {
  return { content: [{ type: 'text', text: body }] };
}

function largestDetailReply(): ToolResponse {
  const detail = TOOL_CONTRACTS.find((contract) => contract.name === 'get_photo_detail')!;
  const regions = (detail.inputSchema.properties as { regions: { maxItems: number } }).regions.maxItems;
  const image = { mime_type: 'image/jpeg', data: 'A'.repeat(Math.ceil(MAX_IMAGE_BYTES / 3) * 4) };
  return toolResponse({
    outcome: 'done',
    data: {
      photo_id: '1',
      render: { width: 8192, height: 5464, jpeg_quality: 100, color_space: 'sRGB', output_sharpening: 'off' },
      regions: Array.from({ length: regions }, () => ({
        box: { x: 0, y: 0, width: 2048, height: 2048 },
        jpeg_quality: 30,
        image,
      })),
    },
  });
}

function capturedErrors(): string[] {
  const logs: string[] = [];
  vi.spyOn(console, 'error').mockImplementation((message: unknown) => {
    logs.push(String(message));
  });
  return logs;
}

function fakeTimers() {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval'] });
  const turn = () => new Promise<void>((resolve) => setImmediate(resolve));
  async function until(check: () => boolean, stepMs = 50): Promise<void> {
    const limit = performance.now() + 5_000;
    while (!check()) {
      if (performance.now() > limit) throw new Error('until timeout');
      vi.advanceTimersByTime(stepMs);
      await turn();
    }
  }
  async function settled<T>(promise: Promise<T>): Promise<T> {
    let done = false;
    promise.then(
      () => (done = true),
      () => (done = true),
    );
    await until(() => done);
    return promise;
  }
  return { until, settled };
}

function waitFor(check: () => boolean, timeoutMs = 3000): Promise<void> {
  return new Promise((resolve, reject) => {
    const start = Date.now();
    const tick = () => {
      if (check()) return resolve();
      if (Date.now() - start > timeoutMs) return reject(new Error('waitFor timeout'));
      setTimeout(tick, 10);
    };
    tick();
  });
}

const tmpDirs: string[] = [];
function tmpDir(): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lragent-'));
  tmpDirs.push(dir);
  return dir;
}

const isWindows = process.platform === 'win32';
const unixOnly = isWindows ? it.skip : it;

function ipcPath(dir: string): string {
  if (isWindows) return `\\\\.\\pipe\\${path.basename(dir)}`;
  return brokerPath(58763, 58764, dir);
}

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
  while (tmpDirs.length > 0) {
    fs.rmSync(tmpDirs.pop()!, { recursive: true, force: true });
  }
});

describe('leader connection token', () => {
  function transport(home: string, plugin: FakePlugin) {
    return new StdioClientTransport({
      command: process.execPath,
      args: [path.resolve('dist/index.js')],
      env: {
        HOME: home,
        USERPROFILE: home,
        APPDATA: home,
        LIGHTROOM_AGENT_REQUEST_PORT: String(plugin.requestPort),
        LIGHTROOM_AGENT_RESPONSE_PORT: String(plugin.responsePort),
        LIGHTROOM_AGENT_TOKEN_PATH: path.join(home, 'token'),
      },
      stderr: 'pipe',
    });
  }

  function catalogPlugin(token: string) {
    const identity = expectedIdentity(path.resolve('../plugin/LightroomAgent.lrplugin'));
    const calls: string[] = [];
    const plugin = new FakePlugin({
      token,
      handler: (action, _params, request) => {
        calls.push(`${request.hello}:${action}`);
        return action === 'ping' ? { pong: true, ...identity } : { collections: [] };
      },
    });
    return { plugin, calls };
  }

  const collections = async (client: Client) =>
    envelopeOf(await client.callTool({ name: 'list_collections', arguments: {} }));

  it('refuses a follower signed for another instance until that instance is paired', async () => {
    const home = tmpDir();
    const file = path.join(home, 'token');
    fs.writeFileSync(file, 'A');
    const { plugin, calls } = catalogPlugin('A');
    const leader = new Client({ name: 'leader', version: '1.0.0' });
    const follower = new Client({ name: 'follower', version: '1.0.0' });
    const done = { outcome: 'done', data: { collections: [] } };
    await plugin.start();
    try {
      await leader.connect(transport(home, plugin));
      expect(await collections(leader)).toEqual(done);
      await follower.connect(transport(home, plugin));
      expect(await collections(follower)).toEqual(done);
      fs.writeFileSync(file, 'B');
      expect.soft(await collections(follower)).toEqual({
        outcome: 'failed',
        error:
          'The Lightroom plug-in instance this call was signed for is not connected. Nothing was sent. Retry in a few seconds.',
      });
      expect(calls).toEqual(['A:ping', 'A:list_collections', 'A:list_collections']);
      expect(plugin.events.some((event) => event.kind === 'auth_fail')).toBe(false);
      plugin.restart('B');
      await waitFor(() => calls.includes('B:ping'), 5_000);
      expect(await collections(follower)).toEqual(done);
      expect(calls.slice(3)).toEqual(['B:ping', 'B:list_collections']);
    } finally {
      await follower.close();
      await leader.close();
      await plugin.stop();
    }
  }, 15_000);

  it.each(['missing', 'empty'])(
    'reports the %s token file, then reacquires and holds the token on the same socket',
    async (initial) => {
      const home = tmpDir();
      const file = path.join(home, 'token');
      const { plugin, calls } = catalogPlugin('restored');
      const client = new Client({ name: 'bridge-test', version: '1.0.0' });
      if (initial === 'empty') fs.writeFileSync(file, '  ');
      await plugin.start();
      try {
        await client.connect(transport(home, plugin));
        const call = () => collections(client);
        const missing = `Lightroom Agent token file not found at ${file}. Open Lightroom and click 'Start Server' in Plug-in Manager to generate one.`;
        const empty = `Token file ${file} is empty`;
        expect.soft(await call()).toEqual({ outcome: 'failed', error: initial === 'missing' ? missing : empty });
        if (initial === 'missing') fs.writeFileSync(file, '\n');
        else fs.unlinkSync(file);
        expect.soft(await call()).toEqual({ outcome: 'failed', error: initial === 'missing' ? empty : missing });
        expect(calls).toEqual([]);
        fs.writeFileSync(file, 'restored');
        expect.soft(await call()).toEqual({ outcome: 'done', data: { collections: [] } });
        fs.unlinkSync(file);
        expect.soft(await call()).toEqual({ outcome: 'done', data: { collections: [] } });
        expect(calls).toEqual(['restored:ping', 'restored:list_collections', 'restored:list_collections']);
        expect(plugin.events.filter((event) => event.kind === 'request_connected')).toHaveLength(1);
      } finally {
        await client.close();
        await plugin.stop();
      }
    },
    15_000,
  );
});

describe('brokerPath', () => {
  const realPlatform = process.platform;
  const onPlatform = (platform: NodeJS.Platform) =>
    Object.defineProperty(process, 'platform', { value: platform, configurable: true });
  afterEach(() => onPlatform(realPlatform));

  it('uses a named pipe on Windows', () => {
    onPlatform('win32');
    expect(brokerPath(1, 2, '/x')).toMatch(/^\\\\\.\\pipe\\lightroom-agent-.+-bridge-1-2$/);
  });

  it('uses a socket in the config dir when the path fits', () => {
    onPlatform('darwin');
    expect(brokerPath(1, 2, '/cfg')).toBe(path.join('/cfg', 'bridge-1-2.sock'));
  });

  it('measures the socket path in bytes, not characters', () => {
    onPlatform('darwin');
    const p = brokerPath(1, 2, '/' + 'ż'.repeat(45));
    expect(p.startsWith(os.tmpdir())).toBe(true);
  });

  it('falls back to the temp dir when the config path is too long for a Unix socket', () => {
    const long = '/' + 'a'.repeat(120);
    onPlatform('darwin');
    const p = brokerPath(1, 2, long);
    expect(p.startsWith(os.tmpdir())).toBe(true);
    expect(p).toMatch(/bridge-1-2\.sock$/);
  });
});

describe('broker', () => {
  const closers: Array<() => void> = [];
  afterEach(() => {
    while (closers.length > 0) closers.pop()!();
  });

  async function serve(
    callTool: (name: string, args: unknown) => Promise<ToolResponse>,
    token: string | null = 't',
    identity: ServerIdentity = SERVER,
  ) {
    const p = ipcPath(tmpDir());
    const server = new BrokerServer({ server: identity, path: p, callTool, readToken: () => token });
    await server.listen();
    closers.push(() => server.close());
    return { p, server };
  }

  async function connect(p: string, token: string | null = 't', onClose?: () => void) {
    const client = new BrokerClient({ server: SERVER, path: p, readToken: () => token, onClose });
    await client.connect();
    closers.push(() => client.close());
    return client;
  }

  async function rawHandshake(p: string, token: string, server?: unknown) {
    const sock = net.createConnection(p);
    closers.push(() => sock.destroy());
    sock.setEncoding('utf8');
    const lines: string[] = [];
    let buffer = '';
    sock.on('data', (chunk: string) => {
      buffer += chunk;
      let idx: number;
      while ((idx = buffer.indexOf('\n')) !== -1) {
        lines.push(buffer.slice(0, idx));
        buffer = buffer.slice(idx + 1);
      }
    });
    await new Promise<void>((resolve) => sock.once('connect', () => resolve()));
    sock.write(JSON.stringify({ challenge: 'c', server }) + '\n');
    await waitFor(() => lines.length > 0);
    const hello = JSON.parse(lines.shift()!) as { nonce: string; proof: string };
    expect(hello.proof).toBe(signNonce(token, 'owner:c'));
    return { sock, hello, lines };
  }

  async function serveRawOwner(server?: unknown): Promise<string> {
    const p = ipcPath(tmpDir());
    const owner = net.createServer((sock) => {
      sock.setEncoding('utf8');
      sock.once('data', (line: string) => {
        const { challenge } = JSON.parse(line) as { challenge: string };
        sock.write(JSON.stringify({ nonce: 'n', proof: signNonce('t', `owner:${challenge}`), server }) + '\n');
      });
    });
    await new Promise<void>((resolve) => owner.listen(p, () => resolve()));
    closers.push(() => owner.close());
    return p;
  }

  const refusal = (differences: string) =>
    'This server and the server that owns the Lightroom connection differ in ' +
    `${differences}, so nothing was sent. Use one lightroom-agent build in every client, then restart them.`;

  it.each([
    [{ ...SERVER, build: 's2' }, 'server build (s1 here, s2 there)'],
    [
      { ...SERVER, version: '0.9.0', build: 's0' },
      'version (1.0.0 here, 0.9.0 there), server build (s1 here, s0 there)',
    ],
  ])(
    "refuses a follower's calls, sending nothing, while the owner is another server build (%o)",
    async (owner, described) => {
      const calls: string[] = [];
      const { p } = await serve(
        async (name) => {
          calls.push(name);
          return ok('x');
        },
        't',
        owner,
      );
      const client = await connect(p);

      const resp = await client.callTool('list_masks', {});

      expect(envelopeOf(resp).outcome).toBe('failed');
      expect(errorText(resp)).toBe(refusal(described));
      expect(calls).toEqual([]);
    },
  );

  it.each([
    ['carries no identity', undefined],
    ['carries an identity without a build', { version: '1.0.0' }],
  ])("refuses a follower's calls when the owner's greeting %s", async (_what, server) => {
    const client = await connect(await serveRawOwner(server));

    const resp = await client.callTool('list_masks', {});

    expect(errorText(resp)).toBe(
      refusal(
        server === undefined
          ? 'version (1.0.0 here, none there), server build (s1 here, none there), plug-in build (b1 here, none there)'
          : 'server build (s1 here, none there), plug-in build (b1 here, none there)',
      ),
    );
  });

  it('answers an older follower whose hello carries no identity with the refusal, never calling the tool', async () => {
    const calls: string[] = [];
    const { p } = await serve(async (name) => {
      calls.push(name);
      return ok('x');
    });
    const { sock, hello, lines } = await rawHandshake(p, 't');

    sock.write(
      JSON.stringify({ id: 1, auth: signNonce('t', `follower:${hello.nonce}`), name: 'list_masks', args: {} }) + '\n',
    );
    await waitFor(() => lines.length > 0);

    const reply = JSON.parse(lines.shift()!) as { result: ToolResponse };
    expect(errorText(reply.result)).toBe(
      refusal(
        'version (none here, 1.0.0 there), server build (none here, s1 there), plug-in build (none here, b1 there)',
      ),
    );
    expect(calls).toEqual([]);
  });

  it.each([
    ['of another plug-in build', { ...SERVER, plugin: 'b2' }, 'plug-in build (b2 here, b1 there)'],
    [
      'without a plug-in build',
      { version: SERVER.version, build: SERVER.build },
      'plug-in build (none here, b1 there)',
    ],
  ])(
    'refuses, never calling the tool, a follower whose hello names a server %s',
    async (_what, follower, differences) => {
      const calls: string[] = [];
      const { p } = await serve(async (name) => {
        calls.push(name);
        return ok('x');
      });
      const { sock, hello, lines } = await rawHandshake(p, 't', follower);

      sock.write(
        JSON.stringify({ id: 1, auth: signNonce('t', `follower:${hello.nonce}`), name: 'list_masks', args: {} }) + '\n',
      );
      await waitFor(() => lines.length > 0);

      const reply = JSON.parse(lines.shift()!) as { result: ToolResponse };
      expect(envelopeOf(reply.result).outcome).toBe('failed');
      expect(errorText(reply.result)).toBe(refusal(differences));
      expect(calls).toEqual([]);
    },
  );

  it.each([
    ['of another plug-in build', { ...SERVER, plugin: 'b2' }, 'plug-in build (b1 here, b2 there)'],
    [
      'without a plug-in build',
      { version: SERVER.version, build: SERVER.build },
      'plug-in build (b1 here, none there)',
    ],
  ])(
    "refuses a follower's calls, sending nothing, when the owner's greeting names a server %s",
    async (_what, owner, differences) => {
      const client = await connect(await serveRawOwner(owner));

      const resp = await client.callTool('list_masks', {});

      expect(envelopeOf(resp).outcome).toBe('failed');
      expect(errorText(resp)).toBe(refusal(differences));
    },
  );

  it('queues a forwarded Develop call behind a Develop call of the owning bridge', async () => {
    const pending: Array<{ action: string; resolve: (reply: PluginResponse) => void }> = [];
    const handler = createCallToolHandler({
      admitted: () => 0,
      dispatcher: {
        call: async (action: string) =>
          new Promise<PluginResponse>((resolve) => {
            pending.push({ action, resolve });
          }),
      },
    });
    const { p } = await serve((name, args) => handler(name, args));
    const client = await connect(p);

    const own = handler('set_develop_settings', { photo_ids: [1], settings: { Exposure2012: 0.1 } });
    const forwarded = client.callTool('list_spots', { photo_ids: [2] });
    await waitFor(() => pending.length > 0);
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(pending.map((entry) => entry.action)).toEqual(['write_develop_settings']);
    pending[0].resolve({ id: '1', result: { data: {} } });
    await own;
    await waitFor(() => pending.length > 1);
    expect(pending[1].action).toBe('list_spots');
    pending[1].resolve({ id: '2', result: { data: { spots: [] } } });
    expect(envelopeOf(await forwarded).outcome).toBe('done');
  });

  it('forwards tool calls and returns the owner response', async () => {
    const { p } = await serve(async (name, args) => ok(`${name}:${JSON.stringify(args)}`));
    const client = await connect(p);

    const [a, b] = await Promise.all([
      client.callTool('get_selection', {}),
      client.callTool('search_photos', { query: 'x' }),
    ]);

    expect(text(a)).toBe('get_selection:{}');
    expect(text(b)).toBe('search_photos:{"query":"x"}');
  });

  it('refuses to connect a follower whose token does not match', async () => {
    const { p } = await serve(async () => ok('done'));

    await expect(connect(p, 'wrong')).rejects.toThrow(/could not prove/);
    await expect(connect(p, null)).rejects.toThrow(/could not prove/);
  });

  it('rejects a call signed with the wrong token', async () => {
    const calls: string[] = [];
    const { p } = await serve(async (name) => {
      calls.push(name);
      return ok('done');
    });
    const { sock, hello, lines } = await rawHandshake(p, 't');

    sock.write(JSON.stringify({ id: 7, auth: signNonce('wrong', `follower:${hello.nonce}`), name: 'ping' }) + '\n');

    await waitFor(() => lines.length > 0);
    expect(JSON.parse(lines[0]!)).toMatchObject({ id: 7, result: { isError: true } });
    expect(lines[0]).toMatch(/token mismatch/);
    expect(calls).toEqual([]);
  });

  it('ignores a cancel signed with the replacement token and accepts the original proof', async () => {
    const p = ipcPath(tmpDir());
    let token = 'A';
    let running: AbortSignal | undefined;
    const server = new BrokerServer({
      server: SERVER,
      path: p,
      readToken: () => token,
      callTool: async (name, _args, options) => {
        if (name === 'get_catalog_info') {
          running = options?.signal;
          await new Promise<void>((resolve) => running?.addEventListener('abort', () => resolve()));
        }
        return ok('done');
      },
    });
    await server.listen();
    closers.push(() => server.close());
    const { sock, hello, lines } = await rawHandshake(p, 'A', SERVER);
    const original = signNonce('A', `follower:${hello.nonce}`);
    const replacement = signNonce('B', `follower:${hello.nonce}`);
    const send = (frame: object) => sock.write(JSON.stringify(frame) + '\n');
    send({ id: 1, auth: original, name: 'get_catalog_info', args: {} });
    await waitFor(() => running !== undefined);
    token = 'B';
    send({ cancelFor: 1, auth: replacement });
    send({ id: 2, auth: replacement, name: 'list_collections', args: {} });
    await waitFor(() => lines.length > 0);
    expect(running?.aborted).toBe(false);
    send({ cancelFor: 1, auth: original });
    await waitFor(() => lines.length === 2);
    expect(running?.aborted).toBe(true);
  });

  it('fails in-flight calls when the owner goes away', async () => {
    let release: (() => void) | undefined;
    const { p, server } = await serve(
      () => new Promise<ToolResponse>((resolve) => (release = () => resolve(ok('late')))),
    );
    let closed = false;
    const client = await connect(p, 't', () => (closed = true));

    const pending = client.callTool('export_photos', {});
    await waitFor(() => release !== undefined);
    server.close();

    const resp = await pending;
    expect(resp.isError).toBe(true);
    expect(errorText(resp)).toBe(OWNER_LOST_MESSAGE);
    expect(closed).toBe(true);
    expect(errorText(await client.callTool('ping', {}))).toBe(NOT_CONNECTED_TO_OWNER_MESSAGE);
    release?.();
  });

  it('reports when follower calls in flight have finished', async () => {
    let release: (() => void) | undefined;
    const { p, server } = await serve(
      () => new Promise<ToolResponse>((resolve) => (release = () => resolve(ok('late')))),
    );
    const client = await connect(p, 't');

    expect(await server.whenIdle(10)).toBe(true);
    const pending = client.callTool('export_photos', {});
    await waitFor(() => release !== undefined);
    expect(server.inFlightCalls()).toBe(1);
    expect(await server.whenIdle(20)).toBe(false);

    const idle = server.whenIdle(2000);
    release?.();
    expect(await idle).toBe(true);
    expect(text(await pending)).toBe('late');
    expect(server.inFlightCalls()).toBe(0);
  });

  unixOnly('replaces a stale socket file left by a dead owner', async () => {
    const p = ipcPath(tmpDir());
    fs.writeFileSync(p, '', { mode: 0o600, flag: 'wx' });
    const server = new BrokerServer({ server: SERVER, path: p, callTool: async () => ok('x'), readToken: () => 't' });
    await server.listen();
    closers.push(() => server.close());

    const client = await connect(p, 't');
    expect(text(await client.callTool('ping', {}))).toBe('x');
  });

  it('refuses a follower when neither side has a token', async () => {
    const calls: string[] = [];
    const { p } = await serve(async (name) => {
      calls.push(name);
      return ok('x');
    }, null);
    const client = new BrokerClient({ server: SERVER, path: p, readToken: () => null });
    closers.push(() => client.close());

    await expect(client.connect()).rejects.toThrow(/could not prove/);
    expect(calls).toEqual([]);
  });

  it.each(['not json', 'null', '[]', '1', '"x"', '{"id":"1","name":"ping"}', '{"id":1,"name":"ping","auth":5}'])(
    'survives a malformed request line %s',
    async (line) => {
      const logs = capturedErrors();
      const { p } = await serve(async () => ok('x'));
      const { sock } = await rawHandshake(p, 't');

      sock.write(line + '\n');

      await waitFor(() => logs.length > 0);
      expect(logs[0]).toMatch(/malformed request/);
      const client = await connect(p);
      expect(text(await client.callTool('ping', {}))).toBe('x');
    },
  );

  it('drops a follower that opens without a challenge', async () => {
    const logs = capturedErrors();
    const { p } = await serve(async () => ok('x'));
    const sock = net.createConnection(p);
    closers.push(() => sock.destroy());
    const closed = new Promise<void>((resolve) => sock.once('close', () => resolve()));
    await new Promise<void>((resolve) => sock.once('connect', () => resolve()));

    sock.write('{"id":1,"name":"ping","auth":null}\n');

    await closed;
    expect(logs[0]).toMatch(/without a challenge/);
  });

  it('drops a peer that streams an oversized unterminated frame', async () => {
    const { p } = await serve(async () => ok('x'));
    const sock = net.createConnection(p);
    closers.push(() => sock.destroy());
    sock.on('error', () => {});
    const closed = new Promise<void>((resolve) => sock.once('close', () => resolve()));
    await new Promise<void>((resolve) => sock.once('connect', () => resolve()));

    sock.write('x'.repeat(4096));

    await closed;
  });

  it('refuses an impostor owner without leaking the token', async () => {
    const p = ipcPath(tmpDir());
    const received: string[] = [];
    const squatter = net.createServer((sock) => {
      sock.setEncoding('utf8');
      sock.on('data', (chunk: string) => {
        received.push(chunk);
        sock.write(JSON.stringify({ nonce: 'n', proof: 'forged' }) + '\n');
      });
    });
    await new Promise<void>((resolve) => squatter.listen(p, () => resolve()));
    closers.push(() => squatter.close());
    const client = new BrokerClient({ server: SERVER, path: p, readToken: () => 'secret-token' });

    await expect(client.connect()).rejects.toThrow(/could not prove/);
    expect(errorText(await client.callTool('ping', {}))).toBe(NOT_CONNECTED_TO_OWNER_MESSAGE);
    expect(received.join('')).not.toContain('secret-token');
  });

  it('gives up on an owner that never greets', async () => {
    const p = ipcPath(tmpDir());
    const silent = net.createServer(() => {});
    await new Promise<void>((resolve) => silent.listen(p, () => resolve()));
    closers.push(() => silent.close());
    const client = new BrokerClient({ server: SERVER, path: p, readToken: () => null });

    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    const connecting = client.connect();
    vi.advanceTimersByTime(60_000);
    await expect(connecting).rejects.toThrow(/did not greet/);
    expect(errorText(await client.callTool('ping', {}))).toBe(NOT_CONNECTED_TO_OWNER_MESSAGE);
  });

  it('gives up on an owner that hangs up before greeting', async () => {
    const p = ipcPath(tmpDir());
    const rude = net.createServer((sock) => sock.destroy());
    await new Promise<void>((resolve) => rude.listen(p, () => resolve()));
    closers.push(() => rude.close());
    const client = new BrokerClient({ server: SERVER, path: p, readToken: () => null });

    await expect(client.connect()).rejects.toThrow();
  });
});

describe('Bridge', () => {
  const bridges: Bridge[] = [];
  afterEach(() => {
    while (bridges.length > 0) bridges.pop()!.stop();
  });

  function makeBridge(
    dir: string,
    label: string,
    started: string[],
    stopped: string[] = [],
    call?: ToolCaller,
    readToken: () => string | null = () => 'tok',
  ) {
    const bridge = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: (): Leader => {
        started.push(label);
        return {
          callTool: call ?? (async (name) => ok(`${label}:${name}`)),
          stop: () => stopped.push(label),
        };
      },
      readToken,
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(bridge);
    return bridge;
  }

  it('forwards progress and cancel from a follower even after the token file disappears', async () => {
    let token: string | null = 'tok';
    const readToken = () => token;
    const dir = tmpDir();
    let cancelled = false;
    const a = makeBridge(
      dir,
      'a',
      [],
      [],
      async (_name, _args, options) => {
        options?.onProgress?.({ progress: 1, total: 2, message: 'a.jpg' });
        await new Promise<void>((resolve) =>
          options?.signal?.addEventListener(
            'abort',
            () => {
              cancelled = true;
              resolve();
            },
            { once: true },
          ),
        );
        return ok('stopped after first photo');
      },
      readToken,
    );
    const b = makeBridge(dir, 'b', [], [], undefined, readToken);
    await a.start();
    await b.start();
    const controller = new AbortController();
    const progress: unknown[] = [];

    const pending = b.callTool(
      'export_photos',
      {},
      {
        signal: controller.signal,
        onProgress: (value) => {
          progress.push(value);
          token = null;
          controller.abort();
        },
      },
    );

    await vi.waitFor(() => expect(cancelled).toBe(true));
    expect(text(await pending)).toBe('stopped after first photo');
    expect(progress).toEqual([{ progress: 1, total: 2, message: 'a.jpg' }]);
  });

  it('lets a second bridge start and forwards its calls to the owner', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);
    const b = makeBridge(dir, 'b', started);

    await a.start();
    await b.start();

    expect(started).toEqual(['a']);
    expect(text(await b.callTool('get_selection', {}))).toBe('a:get_selection');
    expect(text(await a.callTool('get_selection', {}))).toBe('a:get_selection');
  });

  it('delivers a get_photo_detail reply at the largest size the tools allow to the owner and a forwarded client', async () => {
    const dir = tmpDir();
    const largest = largestDetailReply();
    const a = makeBridge(dir, 'a', [], [], async () => largest);
    const b = makeBridge(dir, 'b', []);
    await a.start();
    await b.start();

    expect(await a.callTool('get_photo_detail', {})).toEqual(largest);
    expect(await b.callTool('get_photo_detail', {})).toEqual(largest);
  });

  it('answers a reply over the limit as too large to the owner and a forwarded client alike', async () => {
    const dir = tmpDir();
    const a = makeBridge(dir, 'a', [], [], async (name) =>
      ok(name === 'search_photos' ? 'x'.repeat(MAX_REPLY_BYTES) : `a:${name}`),
    );
    const b = makeBridge(dir, 'b', []);
    await a.start();
    await b.start();

    for (const reply of [await a.callTool('search_photos', {}), await b.callTool('search_photos', {})]) {
      expect(envelopeOf(reply)).toEqual({
        outcome: 'failed',
        error: 'The result is too large to return; request fewer items with limit and offset.',
      });
    }
    expect(text(await b.callTool('get_selection', {}))).toBe('a:get_selection');
  });

  it('promotes a follower when the owner exits', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    const a = makeBridge(dir, 'a', started, stopped);
    const b = makeBridge(dir, 'b', started, stopped);
    await a.start();
    await b.start();

    a.stop();

    await waitFor(() => started.includes('b'));
    expect(stopped).toEqual(['a']);
    expect(started).toEqual(['a', 'b']);
    expect(text(await b.callTool('ping', {}))).toBe('b:ping');
  });

  it('finishes calls from other bridges before shutting down', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    let release: (() => void) | undefined;
    const a = makeBridge(
      dir,
      'a',
      started,
      stopped,
      (name) => new Promise<ToolResponse>((resolve) => (release = () => resolve(ok(`a:${name}`)))),
    );
    const b = makeBridge(dir, 'b', started, stopped);
    await a.start();
    await b.start();

    const pending = b.callTool('apply_denoise', {});
    await waitFor(() => release !== undefined);
    const done = a.shutdown(2000);
    await new Promise((resolve) => setTimeout(resolve, 50));

    expect(stopped).toEqual([]);
    release?.();
    await done;
    expect(text(await pending)).toBe('a:apply_denoise');
    expect(stopped).toEqual(['a']);
    await waitFor(() => started.includes('b'));
  });

  it('gives up on calls from other bridges after the grace period', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    let called = false;
    const a = makeBridge(dir, 'a', started, stopped, () => {
      called = true;
      return new Promise<ToolResponse>(() => {});
    });
    const b = makeBridge(dir, 'b', started, stopped);
    await a.start();
    await b.start();

    const pending = b.callTool('export_photos', {});
    await waitFor(() => called);
    await a.shutdown(50);

    expect(errorText(await pending)).toBe(OWNER_LOST_MESSAGE);
    expect(stopped).toEqual(['a']);
  });

  it('shuts down at once when no call from another bridge is running', async () => {
    const dir = tmpDir();
    const stopped: string[] = [];
    const a = makeBridge(dir, 'a', [], stopped);
    const b = makeBridge(dir, 'b', [], stopped);
    await a.start();
    await b.start();
    expect(text(await b.callTool('ping', {}))).toBe('a:ping');

    const startedAt = Date.now();
    await a.shutdown(10_000);

    expect(Date.now() - startedAt).toBeLessThan(1000);
    expect(stopped).toEqual(['a']);
  });

  it.each(['startup', 'promotion'])(
    'reports a %s error while retrying and clears it after taking ownership',
    async (when) => {
      const clock = fakeTimers();
      const dir = tmpDir();
      const logs = capturedErrors();
      const owner = when === 'promotion' ? makeBridge(dir, 'owner', []) : undefined;
      await owner?.start();
      let attempts = 0;
      let denied = true;
      const bridge = new Bridge({
        server: SERVER,
        ipcPath: ipcPath(dir),
        acquireLock: () => acquireInstanceLock(58763, 58764, dir),
        startLeader: () => {
          attempts += 1;
          if (denied) throw new Error('EACCES: permission denied, lstat Info.lua');
          return { callTool: async () => ok('second'), stop: () => {} };
        },
        readToken: () => 'tok',
        holderUnresponsive: () => false,
        lockHolder: () => null,
      });
      bridges.push(bridge);

      await bridge.start();
      if (owner) {
        expect(text(await bridge.callTool('ping', {}))).toBe('owner:ping');
        owner.stop();
        await clock.until(() => attempts > 0);
        const failure = await clock.settled(bridge.callTool('ping', {}));
        expect(errorText(failure)).toBe(`${NO_OWNER_MESSAGE} Last error: EACCES: permission denied, lstat Info.lua`);
      }
      expect(logs.filter((line) => line.includes('failed to start as owner'))).toEqual([
        '[bridge] failed to start as owner: EACCES: permission denied, lstat Info.lua',
      ]);
      denied = false;
      const failedAttempts = attempts;
      expect(text(await clock.settled(bridge.callTool('ping', {})))).toBe('second');
      expect(attempts).toBe(failedAttempts + 1);
      bridge.stop();
      expect(errorText(await clock.settled(bridge.callTool('ping', {})))).toBe(NO_OWNER_MESSAGE);
    },
  );

  it.each(['startup', 'promotion'])('wakes calls and stops electing when pairing is lost at %s', async (when) => {
    const clock = fakeTimers();
    const logs = capturedErrors();
    const dir = tmpDir();
    const owner = when === 'promotion' ? makeBridge(dir, 'owner', []) : undefined;
    await owner?.start();
    let attempts = 0;
    const bridge = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => {
        attempts += 1;
        throw new PairingLost('rebuild it');
      },
      readToken: () => 'tok',
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(bridge);

    if (owner) {
      await bridge.start();
      expect(text(await bridge.callTool('ping', {}))).toBe('owner:ping');
      owner.stop();
      await clock.until(() => logs.includes('[bridge] owning bridge went away, re-electing'), 0);
    }
    const pending = bridge.callTool('ping', {}).then(errorText);
    await vi.advanceTimersByTimeAsync(500);
    await clock.until(() => attempts === 1, 0);
    expect(await Promise.race([pending, Promise.resolve('still waiting')])).toBe('rebuild it');
    await vi.advanceTimersByTimeAsync(500);
    expect(attempts).toBe(1);
    expect(errorText(await bridge.callTool('ping', {}))).toBe('rebuild it');
    const next = makeBridge(dir, 'next', []);
    expect(text(await next.callTool('ping', {}))).toBe('next:ping');
  });

  unixOnly('releases the lock without taking the plugin when it cannot serve other bridges', async () => {
    const clock = fakeTimers();
    const dir = tmpDir();
    const blocked = path.join(dir, 'b.sock');
    fs.mkdirSync(blocked, { mode: 0o700 });
    fs.writeFileSync(path.join(blocked, 'keep'), '', { mode: 0o600, flag: 'wx' });
    const started: string[] = [];
    const logs = capturedErrors();
    const bridge = new Bridge({
      server: SERVER,
      ipcPath: blocked,
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => {
        started.push('x');
        return { callTool: async () => ok('x'), stop: () => {} };
      },
      readToken: () => null,
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(bridge);

    await bridge.start();

    expect(started).toEqual([]);
    expect(logs[0]).toMatch(/failed to serve other bridges/);
    expect(() => acquireInstanceLock(58763, 58764, dir).release()).not.toThrow();
    expect(errorText(await clock.settled(bridge.callTool('ping', {})))).toContain(blocked);
  });

  function fakeLock(): { lock: InstanceLock; lose: () => void } {
    let listener: (() => void) | null = null;
    return {
      lock: { release: () => {}, onLost: (l) => (listener = l) },
      lose: () => listener?.(),
    };
  }

  unixOnly('steps down when another bridge reclaims its lock', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const stopped: string[] = [];
    const stale = fakeLock();
    let electionsA = 0;
    const a = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => (electionsA++ === 0 ? stale.lock : acquireInstanceLock(58763, 58764, dir)),
      startLeader: () => {
        started.push('a');
        return { callTool: async (name) => ok(`a:${name}`), stop: () => stopped.push('a') };
      },
      readToken: () => 'tok',
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(a);
    await a.start();
    const b = makeBridge(dir, 'b', started, stopped);
    await b.start();
    expect(started).toEqual(['a', 'b']);

    stale.lose();

    await waitFor(() => stopped.includes('a'));
    expect(stopped).toEqual(['a']);
    expect(text(await a.callTool('ping', {}))).toBe('b:ping');
    expect(fs.existsSync(ipcPath(dir))).toBe(true);
    const c = makeBridge(dir, 'c', started);
    await c.start();
    expect(text(await c.callTool('ping', {}))).toBe('b:ping');
  });

  async function followHungOwner(
    dir: string,
    watch: { holderUnresponsive?: () => boolean; lockHolder?: () => number | null; hungPid?: number },
  ) {
    const hung = fakeLock();
    const a = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => hung.lock,
      startLeader: () => ({ callTool: () => new Promise<ToolResponse>(() => {}), stop: () => {} }),
      readToken: () => 'tok',
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(a);
    await a.start();
    let elections = 0;
    let leading = false;
    const logs = capturedErrors();
    const b = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => {
        if (elections++ === 0) throw new LockHeldError(watch.hungPid ?? process.pid, 58763, 58764);
        return acquireInstanceLock(58763, 58764, dir);
      },
      startLeader: () => {
        leading = true;
        return { callTool: async (name) => ok(`b:${name}`), stop: () => {} };
      },
      readToken: () => 'tok',
      holderUnresponsive: watch.holderUnresponsive ?? (() => false),
      lockHolder: watch.lockHolder ?? (() => null),
    });
    bridges.push(b);
    await b.start();
    expect(leading).toBe(false);
    return { b, logs, elections: () => elections, leading: () => leading };
  }

  it('drops a hung owner once its heartbeat goes stale', async () => {
    const clock = fakeTimers();
    let unresponsive = false;
    const { b, logs, elections } = await followHungOwner(tmpDir(), { holderUnresponsive: () => unresponsive });
    const stuck = b.callTool('export_photos', {});

    unresponsive = true;

    expect(errorText(await clock.settled(stuck))).toBe(OWNER_LOST_MESSAGE);
    await clock.until(() => elections() > 1);
    expect(logs).toContain('[bridge] owning bridge stopped responding, re-electing');
  });

  it('drops a hung owner once another follower has taken its lock', async () => {
    const clock = fakeTimers();
    const hungPid = 111111;
    let holder = hungPid;
    const { b, logs, elections } = await followHungOwner(tmpDir(), {
      holderUnresponsive: () => false,
      lockHolder: () => holder,
      hungPid,
    });
    const stuck = b.callTool('export_photos', {});

    holder = 222222;

    expect(errorText(await clock.settled(stuck))).toBe(OWNER_LOST_MESSAGE);
    await clock.until(() => elections() > 1);
    expect(logs).toContain('[bridge] another bridge took over from the owning bridge, re-electing');
  });

  // A hung owner on Windows keeps its named pipe, so only Unix can take over its listener.
  unixOnly('takes over from a hung owner that still holds its listener', async () => {
    const clock = fakeTimers();
    let unresponsive = false;
    const { b, leading } = await followHungOwner(tmpDir(), { holderUnresponsive: () => unresponsive });

    unresponsive = true;

    await clock.until(leading);
    expect(text(await clock.settled(b.callTool('ping', {})))).toBe('b:ping');
  });

  it('keeps forwarding through a single missed owner beat', async () => {
    const clock = fakeTimers();
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);
    await a.start();
    let checks = 0;
    const b = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => ({ callTool: async () => ok('b'), stop: () => {} }),
      readToken: () => 'tok',
      holderUnresponsive: () => checks++ % 2 === 0,
      lockHolder: () => null,
    });
    bridges.push(b);
    await b.start();

    await clock.until(() => checks >= 10, 1_000);

    expect(text(await clock.settled(b.callTool('ping', {})))).toBe('a:ping');
  });

  it('elects on the first tool call when start was never called', async () => {
    const dir = tmpDir();
    const started: string[] = [];
    const a = makeBridge(dir, 'a', started);

    expect(text(await a.callTool('ping', {}))).toBe('a:ping');
    expect(started).toEqual(['a']);
  });

  it('names the lock holder when it does not serve other bridges', async () => {
    const clock = fakeTimers();
    const dir = tmpDir();
    const lock = acquireInstanceLock(58763, 58764, dir);
    const bridge = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(dir),
      acquireLock: () => acquireInstanceLock(58763, 58764, dir),
      startLeader: () => ({ callTool: async () => ok('x'), stop: () => {} }),
      readToken: () => null,
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(bridge);
    try {
      const resp = await clock.settled(bridge.callTool('ping', {}));
      expect(resp.isError).toBe(true);
      expect(errorText(resp)).toBe(unreachableOwnerMessage(process.pid));
    } finally {
      lock.release();
    }
  });

  it('surfaces a lock error instead of a bare retry hint', async () => {
    const clock = fakeTimers();
    const logs = capturedErrors();
    const bridge = new Bridge({
      server: SERVER,
      ipcPath: ipcPath(tmpDir()),
      acquireLock: () => {
        throw new Error('EACCES: permission denied');
      },
      startLeader: () => ({ callTool: async () => ok('x'), stop: () => {} }),
      readToken: () => null,
      holderUnresponsive: () => false,
      lockHolder: () => null,
    });
    bridges.push(bridge);

    const resp = await clock.settled(bridge.callTool('ping', {}));

    expect(errorText(resp)).toBe(`${NO_OWNER_MESSAGE} Last error: EACCES: permission denied`);
    expect(logs.filter((m) => m.includes('cannot take the bridge lock'))).toHaveLength(1);
  });
});
