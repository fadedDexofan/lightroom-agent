import { describe, it, expect, afterEach } from 'vitest';
import { PluginSocket } from '../../src/bridge/plugin-socket.js';
import { Dispatcher } from '../../src/bridge/dispatcher.js';
import { FakePlugin } from '../helpers/fake-plugin.js';

interface Harness {
  plugin: FakePlugin;
  request: PluginSocket;
  response: PluginSocket;
  dispatcher: Dispatcher;
}

const TOKEN = 'rebind-test-token';

async function waitFor(check: () => boolean, timeoutMs: number, label: string): Promise<void> {
  const start = Date.now();
  while (!check()) {
    if (Date.now() - start > timeoutMs) {
      throw new Error(`waitFor(${label}) timed out after ${timeoutMs}ms`);
    }
    await new Promise((r) => setTimeout(r, 25));
  }
}

const CALL_TIMEOUT_MS = 5_000;

async function startHarness(options?: {
  rebindDelayMs?: number;
  exclusivePort?: boolean;
  handler?: (action: string, params: unknown) => unknown;
}): Promise<Harness> {
  const plugin = new FakePlugin({
    token: TOKEN,
    rebindDelayMs: options?.rebindDelayMs ?? 0,
    exclusivePort: options?.exclusivePort ?? false,
    handler: options?.handler ?? ((action: string) => ({ echoed: action, count: 0, has_more: false })),
  });
  await plugin.start();

  const request = new PluginSocket({
    port: plugin.requestPort,
    label: 'request',
    reconnectDelayMs: 50,
  });
  const response = new PluginSocket({
    port: plugin.responsePort,
    label: 'response',
    reconnectDelayMs: 50,
    onLine: (line) => dispatcher.handleResponseLine(line),
  });
  const dispatcher = new Dispatcher({
    send: (line) => request.send(line),
    getToken: () => TOKEN,
    connectionGeneration: () => 0,
  });

  request.connect();
  response.connect();

  await waitFor(() => request.isConnected() && response.isConnected(), 3_000, 'both sockets connected');

  return { plugin, request, response, dispatcher };
}

async function teardown(h: Harness | null): Promise<void> {
  if (!h) return;
  h.request.stop();
  h.response.stop();
  await h.plugin.stop();
}

describe('plugin rebind cycle', () => {
  let harness: Harness | null = null;

  afterEach(async () => {
    await teardown(harness);
    harness = null;
  });

  it('delivers many sequential responses across the post-rebind connection', async () => {
    harness = await startHarness();
    for (let i = 0; i < 5; i++) {
      const resp = await harness.dispatcher.call('ping', { i }, CALL_TIMEOUT_MS);
      expect(resp.error).toBeUndefined();
      expect((resp.result as { data: { echoed: string } }).data.echoed).toBe('ping');
    }
  }, 20_000);

  it.each([
    ['a forced rebind on request connect', {}],
    ['a 200 ms close/re-listen gap on the response port', { rebindDelayMs: 200 }],
    ['close/rebind on the same port with SO_REUSEADDR disabled', { exclusivePort: true }],
  ])(
    'delivers the first response despite %s',
    async (_name, options) => {
      harness = await startHarness(options);
      const resp = await harness.dispatcher.call('list_collections', { limit: 5 }, CALL_TIMEOUT_MS);
      expect(resp.error).toBeUndefined();
      expect((resp.result as { data: unknown }).data).toEqual({
        echoed: 'list_collections',
        count: 0,
        has_more: false,
      });
    },
    20_000,
  );

  it.each([
    ['', {}],
    [' with SO_REUSEADDR disabled', { exclusivePort: true }],
  ])(
    'delivers responses across 50 sequential rebind cycles%s',
    async (_name, options) => {
      harness = await startHarness(options);
      for (let i = 0; i < 50; i++) {
        await harness.plugin.triggerRebind();
        const resp = await harness.dispatcher.call('stress', { i }, CALL_TIMEOUT_MS);
        expect(resp.error).toBeUndefined();
        expect((resp.result as { data: { echoed: string } }).data.echoed).toBe('stress');
      }
    },
    60_000,
  );
});
