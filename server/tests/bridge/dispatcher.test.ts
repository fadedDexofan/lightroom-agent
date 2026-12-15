import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, it, expect, afterEach, beforeEach, vi } from 'vitest';
import {
  Dispatcher,
  LATE_REPLY_GRACE_MS,
  PluginNotSentError,
  PluginTimeoutError,
  pluginCaller,
} from '../../src/bridge/dispatcher.js';
import { readToken } from '../../src/bridge/token.js';
import { DETAIL_RENDER_FOLDER } from '../../src/tools/tool-result.js';
import { logTimingTo } from '../../src/bridge/timing-log.js';

interface SentRequest {
  id: string;
  action: string;
  params: unknown;
}

const parseSent = (line: string): SentRequest => JSON.parse(line) as SentRequest;

describe('Dispatcher', () => {
  let sent: string[];
  let canSend: boolean;
  let dispatcher: Dispatcher;
  let logs: string[];

  beforeEach(() => {
    sent = [];
    canSend = true;
    logs = [];
    vi.spyOn(console, 'error').mockImplementation((msg: unknown) => {
      logs.push(String(msg));
    });
    dispatcher = new Dispatcher({
      send: (line) => {
        if (!canSend) return false;
        sent.push(line);
        return true;
      },
      getToken: () => 'test-token',
      connectionGeneration: () => 0,
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('does not send a request with less than a second of its budget left', async () => {
    await expect(dispatcher.call('write_develop_settings', {}, 999)).rejects.toBeInstanceOf(PluginNotSentError);
    await expect(dispatcher.call('write_develop_settings', {}, -5)).rejects.toThrow(/was not sent/);
    expect(sent).toEqual([]);
  });

  it('sends the budget it waits for with every request', () => {
    void dispatcher.call('list_collections', {}, 1000).catch(() => {});
    void dispatcher.call('export_photos', {}, 300_000).catch(() => {});
    const budgets = sent.map((line) => (JSON.parse(line) as { budget_ms: number }).budget_ms);
    dispatcher.rejectPending('done');
    expect(budgets).toEqual([1000, 300_000]);
  });

  it('sends the epoch time its timer expires with every request', async () => {
    vi.useFakeTimers();
    vi.setSystemTime(1_800_000_000_000);
    try {
      const call = dispatcher.call('set_rating_and_flag', {}, 30_000);
      const expiry = (JSON.parse(sent[0]) as { expires_at_ms: number }).expires_at_ms;
      expect(expiry).toBe(1_800_000_030_000);
      vi.setSystemTime(expiry - 1);
      vi.advanceTimersByTime(29_999);
      expect(sent).toHaveLength(1);
      vi.advanceTimersByTime(1);
      await expect(call).rejects.toBeInstanceOf(PluginTimeoutError);
      expect(parseSent(sent[1]).action).toBe('cancel');
    } finally {
      vi.useRealTimers();
    }
  });

  it("logs_the_plugin_round_trip: names the request's id, action and time, answered or timed out, and no heartbeat", async () => {
    vi.useFakeTimers();
    const timings: string[] = [];
    logTimingTo((line) => timings.push(line));
    try {
      const answered = dispatcher.call('list_collections', {}, 30_000);
      const id = parseSent(sent[0]).id;
      vi.advanceTimersByTime(1234);
      dispatcher.handleResponseLine(JSON.stringify({ id, result: {} }));
      await answered;
      const lost = dispatcher.call('export_photos', {}, 2000);
      const lostId = parseSent(sent[1]).id;
      vi.advanceTimersByTime(2000);
      await expect(lost).rejects.toBeInstanceOf(PluginTimeoutError);
      const heartbeat = dispatcher.call('ping', {}, 5000);
      dispatcher.handleResponseLine(JSON.stringify({ id: parseSent(sent[sent.length - 1]).id, result: {} }));
      await heartbeat;
      expect(timings).toEqual([
        `[timing] id=${id} action=list_collections phase=plugin ms=1234`,
        `[timing] id=${lostId} action=export_photos phase=plugin ms=2000`,
      ]);
    } finally {
      logTimingTo(null);
      vi.useRealTimers();
    }
  });

  it.each(['null', '3', '"text"', '[]'])('ignores the non-object JSON line %s', (line) => {
    expect(() => dispatcher.handleResponseLine(line)).not.toThrow();
    expect(logs.at(-1)).toContain('Non-object JSON');
  });

  it('rejects every pending call with the given reason', async () => {
    const first = dispatcher.call('export_photos', {}, 1000);
    const second = dispatcher.call('ping', {}, 1000);

    dispatcher.rejectPending('connection lost');

    await expect(first).rejects.toThrow('connection lost');
    await expect(second).rejects.toThrow('connection lost');
    dispatcher.handleResponseLine(JSON.stringify({ id: parseSent(sent[0]).id, result: {} }));
    expect(logs.at(-1)).toContain('unknown id');
  });

  it('progress does not resolve a pending request or consume its final response', async () => {
    const progress: unknown[] = [];
    const pending = dispatcher.call('export_photos', {}, 1000, { onProgress: (value) => progress.push(value) });
    const id = parseSent(sent[0]).id;

    dispatcher.handleResponseLine(
      JSON.stringify({ progressFor: id, progress: { progress: 1, total: 2, message: 'a.jpg' } }),
    );

    expect(progress).toEqual([{ progress: 1, total: 2, message: 'a.jpg' }]);
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { exported: 2 } }));
    expect((await pending).result).toEqual({ exported: 2 });
  });

  it('cancel names only its active request and ignores cancellation after completion', async () => {
    const controller = new AbortController();
    const pending = dispatcher.call('export_photos', {}, 1000, { signal: controller.signal });
    const id = parseSent(sent[0]).id;

    controller.abort();

    expect(JSON.parse(sent[1])).toEqual({ hello: 'test-token', action: 'cancel', params: { request_id: id } });
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { exported: 1 } }));
    await pending;
    controller.abort();
    expect(sent).toHaveLength(2);
  });

  it('cancel after a finished call sends no control frame', async () => {
    const controller = new AbortController();
    const pending = dispatcher.call('export_photos', {}, 1000, { signal: controller.signal });
    const id = parseSent(sent[0]).id;
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { exported: 1 } }));
    await pending;

    controller.abort();

    expect(sent).toHaveLength(1);
  });

  it('serializes the call as line-delimited JSON with id, action, params', async () => {
    const promise = dispatcher.call('list_collections', { foo: 'bar' }, 1000);
    expect(sent).toHaveLength(1);
    const sentObj = parseSent(sent[0]);
    expect(sentObj.action).toBe('list_collections');
    expect(sentObj.params).toEqual({ foo: 'bar' });
    expect(typeof sentObj.id).toBe('string');

    dispatcher.handleResponseLine(JSON.stringify({ id: sentObj.id, result: { count: 0 } }));
    const resp = await promise;
    expect(resp).toEqual({ id: sentObj.id, result: { count: 0 } });
  });

  it('routes responses to the correct caller by id', async () => {
    const p1 = dispatcher.call('a', {}, 1000);
    const p2 = dispatcher.call('b', {}, 1000);
    const id1 = parseSent(sent[0]).id;
    const id2 = parseSent(sent[1]).id;
    expect(id1).not.toBe(id2);

    // Resolve in reverse order
    dispatcher.handleResponseLine(JSON.stringify({ id: id2, result: 'second' }));
    dispatcher.handleResponseLine(JSON.stringify({ id: id1, result: 'first' }));

    expect((await p1).result).toBe('first');
    expect((await p2).result).toBe('second');
  });

  it('propagates plugin errors through the response', async () => {
    const promise = dispatcher.call('bogus', {}, 1000);
    const id = parseSent(sent[0]).id;
    dispatcher.handleResponseLine(JSON.stringify({ id, error: 'Unknown action' }));
    const resp = await promise;
    expect(resp.error).toBe('Unknown action');
    expect(resp.result).toBeUndefined();
  });

  it('rejects with timeout if no response arrives within timeoutMs', async () => {
    const promise = dispatcher.call('slow', {}, 1000);
    await expect(promise).rejects.toThrow(/timeout/i);
    dispatcher.handleResponseLine(JSON.stringify({ id: parseSent(sent[0]).id, result: {} }));
    expect(logs.at(-1)).toContain('Late response for timed-out id');
  });

  it('asks the plug-in to stop a request that timed out and settles when its late reply arrives', async () => {
    const promise = dispatcher.call('slow', {}, 1000);
    const id = JSON.parse(sent[0]).id as string;
    const error = (await promise.catch((caught: unknown) => caught)) as PluginTimeoutError;

    expect(error).toBeInstanceOf(PluginTimeoutError);
    expect(JSON.parse(sent[1])).toEqual({ hello: 'test-token', action: 'cancel', params: { request_id: id } });
    let settled = false;
    void error.settled.then(() => {
      settled = true;
    });
    await Promise.resolve();
    expect(settled).toBe(false);
    dispatcher.handleResponseLine(JSON.stringify({ id, result: { data: {} } }));
    await error.settled;
    expect(settled).toBe(true);
  });

  it.each(['empty directory', 'JPEG'])('settles only the matched late reply after cleaning its %s', async (kind) => {
    const root = mkdtempSync(join(tmpdir(), 'lragent-late-'));
    vi.useFakeTimers();
    try {
      const base = join(root, DETAIL_RENDER_FOLDER);
      const own = join(base, '1-1');
      const other = join(base, '2-2');
      mkdirSync(own, { recursive: true });
      mkdirSync(other);
      const path = join(own, 'a.jpg');
      const unrelated = join(other, 'b.jpg');
      writeFileSync(unrelated, 'keep');
      const jpeg = kind === 'JPEG';
      if (jpeg) writeFileSync(path, 'late');
      const consume = vi.fn();
      const pending = pluginCaller(dispatcher)(jpeg ? 'render_source' : 'get_subject_box', {}, 1000, { consume });
      const id = parseSent(sent[0]).id;
      vi.advanceTimersByTime(1000);
      const error = await pending.catch((caught: unknown) => caught);
      expect(error).toBeInstanceOf(PluginTimeoutError);
      if (!(error instanceof PluginTimeoutError)) throw error;
      expect(error.timeoutMs).toBe(1000);
      expect(parseSent(sent[1]).params).toEqual({ request_id: id });
      let settled = false;
      void error.settled.then(() => {
        settled = true;
      });
      dispatcher.handleResponseLine(
        JSON.stringify({
          id: 'unrelated',
          created_folders: [other],
          result: { data: { path: unrelated, route: 'export' } },
        }),
      );
      await vi.advanceTimersByTimeAsync(LATE_REPLY_GRACE_MS - 1);
      expect(settled).toBe(false);
      dispatcher.handleResponseLine(
        JSON.stringify({
          id,
          created_folders: [own],
          result: { data: jpeg ? { path, route: 'export' } : { photo_id: '7' } },
        }),
      );
      await error.settled;
      expect(settled).toBe(true);
      expect(consume).not.toHaveBeenCalled();
      expect(existsSync(own)).toBe(false);
      expect(existsSync(unrelated)).toBe(true);
      expect(existsSync(base)).toBe(true);
      await expect(pending).rejects.toBe(error);
    } finally {
      vi.useRealTimers();
      rmSync(root, { recursive: true, force: true });
    }
  });

  it('settles a timed-out request after the late-reply grace when no reply comes', async () => {
    vi.useFakeTimers();
    try {
      const pending = pluginCaller(dispatcher)('slow', {}, 1000);
      const id = parseSent(sent[0]).id;
      const caught = pending.catch((error: unknown) => error);
      vi.advanceTimersByTime(1000);
      const error = (await caught) as PluginTimeoutError;
      let settled = false;
      void error.settled.then(() => {
        settled = true;
      });
      vi.advanceTimersByTime(LATE_REPLY_GRACE_MS - 1);
      await Promise.resolve();
      expect(settled).toBe(false);
      vi.advanceTimersByTime(1);
      await error.settled;
      expect(settled).toBe(true);
      dispatcher.handleResponseLine(JSON.stringify({ id, result: { data: {} } }));
      expect(logs.at(-1)).toContain('unknown id');
    } finally {
      vi.useRealTimers();
    }
  });

  it('settles a timed-out request when the connection is lost before its late reply', async () => {
    vi.useFakeTimers();
    try {
      const pending = dispatcher.call('slow', {}, 1000);
      const caught = pending.catch((error: unknown) => error);
      vi.advanceTimersByTime(1000);
      const error = (await caught) as PluginTimeoutError;
      let settled = false;
      void error.settled.then(() => {
        settled = true;
      });
      await Promise.resolve();
      expect(settled).toBe(false);
      dispatcher.rejectPending('connection lost');
      await error.settled;
      expect(settled).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it('throws synchronously if send returns false', async () => {
    canSend = false;
    await expect(dispatcher.call('x', {}, 1000)).rejects.toThrow(/socket dropped/);
  });

  it('drops responses with unknown id without crashing', () => {
    dispatcher.handleResponseLine(JSON.stringify({ id: 'never-sent', result: 'x' }));
    expect(logs.some((l) => l.includes('unknown id'))).toBe(true);
  });

  it('drops malformed JSON without crashing', () => {
    dispatcher.handleResponseLine('not json {{{');
    expect(logs.some((l) => l.includes('Bad JSON'))).toBe(true);
  });

  it('cleans up pending map after response received', async () => {
    const p = dispatcher.call('x', {}, 1000);
    const id = parseSent(sent[0]).id;
    dispatcher.handleResponseLine(JSON.stringify({ id, result: 'ok' }));
    await p;
    dispatcher.handleResponseLine(JSON.stringify({ id, result: 'ok' }));
    expect(logs.at(-1)).toContain('unknown id');
  });

  it('waits for the timeout the call names', async () => {
    vi.useFakeTimers();
    try {
      const pending = dispatcher.call('export_photos', {}, 60_000);
      let settled = false;
      void pending.catch(() => {
        settled = true;
      });
      vi.advanceTimersByTime(59_999);
      await Promise.resolve();
      expect(settled).toBe(false);
      vi.advanceTimersByTime(1);
      await expect(pending).rejects.toThrow(/timeout \(60s\)/);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('Dispatcher cancels', () => {
  function dispatcherOn(getToken = () => 't') {
    let generation = 0;
    const sent: SentRequest[] = [];
    const dispatcher = new Dispatcher({
      send: (line) => {
        sent.push(parseSent(line));
        return true;
      },
      getToken,
      connectionGeneration: () => generation,
    });
    return {
      dispatcher,
      sent,
      reconnect: () => {
        generation += 1;
      },
    };
  }

  it.each(['timeout', 'abort'])('uses the sent token after its file disappears on %s', async (cause) => {
    const directory = mkdtempSync(join(tmpdir(), 'lragent-cancel-'));
    const file = join(directory, 'token');
    vi.stubEnv('LIGHTROOM_AGENT_TOKEN_PATH', file);
    vi.useFakeTimers();
    try {
      writeFileSync(file, 'sent-token');
      const { dispatcher, sent } = dispatcherOn(readToken);
      const controller = new AbortController();
      const pending = dispatcher.call('export_photos', {}, 1000, { signal: controller.signal });
      expect(sent[0]).toMatchObject({ hello: 'sent-token' });
      const { id } = sent[0];
      rmSync(file);
      if (cause === 'timeout') {
        vi.advanceTimersByTime(1000);
        await expect(pending).rejects.toBeInstanceOf(PluginTimeoutError);
      } else {
        controller.abort();
        const reply = { id, error: 'the call was cancelled before dispatch', effect: 'none' };
        dispatcher.handleResponseLine(JSON.stringify(reply));
        await expect(pending).resolves.toEqual(reply);
      }
      expect(sent[1]).toEqual({ hello: 'sent-token', action: 'cancel', params: { request_id: id } });
    } finally {
      vi.useRealTimers();
      vi.unstubAllEnvs();
      rmSync(directory, { recursive: true, force: true });
    }
  });

  it("writes a caller's cancel to the connection its request went to, and not to a newer one", () => {
    const same = dispatcherOn();
    const kept = new AbortController();
    void same.dispatcher.call('set_rating', {}, 5_000, { signal: kept.signal }).catch(() => {});
    kept.abort();
    expect(same.sent.map((frame) => frame.action)).toEqual(['set_rating', 'cancel']);

    const moved = dispatcherOn();
    const stale = new AbortController();
    void moved.dispatcher.call('set_rating', {}, 5_000, { signal: stale.signal }).catch(() => {});
    moved.reconnect();
    stale.abort();
    expect(moved.sent.map((frame) => frame.action)).toEqual(['set_rating']);
  });

  it("writes no timeout cancel, a ping's included, to a newer connection", async () => {
    vi.useFakeTimers();
    try {
      const { dispatcher, sent, reconnect } = dispatcherOn();
      const ping = dispatcher.call('ping', {}, 1_000).catch((error: unknown) => error);
      reconnect();
      vi.advanceTimersByTime(1_000);

      expect(await ping).toBeInstanceOf(PluginTimeoutError);
      expect(sent.map((frame) => frame.action)).toEqual(['ping']);
    } finally {
      vi.useRealTimers();
    }
  });
});
