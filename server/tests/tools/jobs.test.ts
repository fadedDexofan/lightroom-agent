import { afterEach, describe, expect, it, vi } from 'vitest';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { Bridge, type BridgeOptions } from '../../src/bridge/bridge.js';
import { acquireInstanceLock } from '../../src/bridge/instance-lock.js';
import { Dispatcher } from '../../src/bridge/dispatcher.js';
import { createToolAccess } from '../../src/tools/tool-access.js';
import { createCallToolHandler, NOT_CONNECTED_MESSAGE } from '../../src/tools/tool-handler.js';
import { dataOf, envelopeOf } from '../helpers/envelope.js';

type Frame = {
  id: string;
  action: string;
  params: Record<string, unknown>;
  budget_ms: number;
  reportProgress: boolean;
};

function leader(send = true) {
  const frames: Frame[] = [];
  let generation: number | null = 1;
  const dispatcher = new Dispatcher({
    send: (line) => {
      frames.push(JSON.parse(line) as Frame);
      return send;
    },
    getToken: () => 'token',
    connectionGeneration: () => generation ?? 0,
  });
  const call = createCallToolHandler({
    dispatcher,
    admitted: () => generation ?? { generation: 0, reason: NOT_CONNECTED_MESSAGE },
  });
  const receive = (message: unknown) => dispatcher.handleResponseLine(JSON.stringify(message));
  const turn = () => new Promise<void>((resolve) => setImmediate(resolve));
  return {
    frames,
    call,
    dispatcher,
    connect: (next: number | null) => {
      generation = next;
    },
    start: async (name: string, args: Record<string, unknown>, signal?: AbortSignal) => {
      const response = await call(name, { ...args, background: true }, { signal });
      expect(envelopeOf(response)).toEqual({ outcome: 'done', data: { job_id: expect.any(String) as unknown } });
      await turn();
      return dataOf(response) as { job_id: string };
    },
    reply: async (result: unknown, index = -1) => {
      receive({ id: frames.at(index)!.id, result });
      await turn();
    },
    progress: (index: number, progress: number, total: number, message: string) =>
      receive({ progressFor: frames[index].id, progress: { progress, total, message } }),
    turn,
  };
}

afterEach(() => {
  vi.useRealTimers();
});

describe('background jobs', () => {
  it('admits a job before its first reply and keeps its operation independent of the client', async () => {
    const { start, call, frames, reply } = leader();
    const client = new AbortController();
    const job = await start('apply_denoise', { photo_ids: [1], amount: 42 }, client.signal);
    client.abort();
    expect(frames.map((frame) => frame.params)).toEqual([{ photo_ids: [1], amount: 42 }]);
    await reply({ data: { results: [{ photo_id: '1', status: 'applied' }] } });
    expect(dataOf(await call('get_job', job))).toEqual({
      ...job,
      state: 'finished',
      result: { outcome: 'done', data: { results: [{ photo_id: '1', status: 'applied' }] } },
    });
  });

  it('runs three Denoise slices with fresh budgets and cumulative progress', async () => {
    vi.useFakeTimers({ toFake: ['Date'] });
    const { start, call, reply, progress, frames } = leader();
    const job = await start('apply_denoise', {
      photo_ids: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
      amount: 42,
      restore_selection: false,
    });
    const poll = async () => dataOf(await call('get_job', job));
    progress(0, 2, 10, 'three.jpg');
    expect(await poll()).toEqual({ ...job, state: 'running', progress: { done: 2, total: 10, message: 'three.jpg' } });
    const first = [{ photo_id: '1' }, { photo_id: '2' }, { photo_id: '3' }, { photo_id: '4' }];
    vi.setSystemTime(Date.now() + 245000);
    await reply({
      data: { results: first },
      warnings: ['computing'],
      remaining: [5, 6, 7, 8, 9, 10],
      stop_cause: 'out_of_time',
    });
    expect(frames[1]).toMatchObject({
      action: 'apply_denoise',
      params: { photo_ids: [5, 6, 7, 8, 9, 10], amount: 42, restore_selection: false },
      budget_ms: 300000,
      reportProgress: true,
    });
    progress(1, 1, 6, 'six.jpg');
    expect(await poll()).toEqual({ ...job, state: 'running', progress: { done: 5, total: 10, message: 'six.jpg' } });
    await reply({
      data: { results: [{ photo_id: '5' }, { photo_id: '6' }, { photo_id: '7' }, { photo_id: '8' }] },
      warnings: ['computing'],
      remaining: [9, 10],
      stop_cause: 'out_of_time',
    });
    expect(frames[2].params.photo_ids).toEqual([9, 10]);
    await reply({
      data: { results: [{ photo_id: '9' }, { photo_id: '10' }] },
      warnings: ['computing', 'view changed'],
    });
    expect(await poll()).toEqual({
      ...job,
      state: 'finished',
      result: {
        outcome: 'done',
        warnings: ['computing', 'view changed'],
        data: {
          results: [
            { photo_id: '1' },
            { photo_id: '2' },
            { photo_id: '3' },
            { photo_id: '4' },
            { photo_id: '5' },
            { photo_id: '6' },
            { photo_id: '7' },
            { photo_id: '8' },
            { photo_id: '9' },
            { photo_id: '10' },
          ],
        },
      },
    });
    expect(frames).toHaveLength(3);
  });

  it('resumes only the unstarted inputs of Auto even after unknown, failed and missing photos', async () => {
    const { start, call, reply, frames } = leader();
    const job = await start('apply_auto_adjustments', { photo_ids: [1, 2, 3, '/4.jpg', 5], tone: true });
    await reply({
      unknown: [{ photo_id: '1', reason: 'unsettled' }],
      failed: [{ photo_id: '2', reason: 'offline' }],
      not_found: [3],
      remaining: ['/4.jpg', 5],
      stop_cause: 'out_of_time',
    });
    expect(frames[1]?.params).toEqual({ photo_ids: ['/4.jpg', 5], tone: true });
    await reply({ data: { results: [{ photo_id: '4', status: 'applied' }] }, remaining: [5], stop_cause: 'cancelled' });
    expect(frames).toHaveLength(2);
    expect(envelopeOf(await call('get_job', job))).toEqual({
      outcome: 'done',
      data: {
        ...job,
        state: 'finished',
        result: {
          outcome: 'unknown',
          data: { results: [{ photo_id: '4', status: 'applied' }] },
          unknown: [{ photo_id: '1', reason: 'unsettled' }],
          failed: [{ photo_id: '2', reason: 'offline' }],
          not_found: [3],
          remaining: [5],
          error:
            '1 failed, 1 with an unknown outcome (read their state before retrying), 1 not found, 1 still to process (resend remaining)',
        },
      },
    });
  });

  it('stops on a Lightroom cancel without resending remaining', async () => {
    const { start, call, reply, frames } = leader();
    const job = await start('apply_denoise', { photo_ids: [1, 2], amount: 50 });
    await reply({ data: { results: [{ photo_id: '1' }] }, remaining: [2], stop_cause: 'cancelled' });
    expect(frames).toHaveLength(1);
    expect(dataOf(await call('get_job', job))).toEqual({
      ...job,
      state: 'finished',
      result: {
        outcome: 'partial',
        data: { results: [{ photo_id: '1' }] },
        remaining: [2],
        error: '1 still to process (resend remaining)',
      },
    });
  });

  it('aborts the running slice, accepts its last reply and sends no further slice', async () => {
    const { start, call, frames, dispatcher, turn } = leader();
    const job = await start('apply_denoise', { photo_ids: [1, 2, 3], amount: 50 });
    expect(envelopeOf(await call('cancel_job', job)).outcome).toBe('done');
    expect(frames[1]).toMatchObject({ action: 'cancel', params: { request_id: frames[0].id } });
    dispatcher.handleResponseLine(
      JSON.stringify({
        id: frames[0].id,
        result: {
          data: { results: [{ photo_id: '1' }] },
          unknown: [{ photo_id: '2', reason: 'in flight' }],
          remaining: [3],
          stop_cause: 'out_of_time',
        },
      }),
    );
    await turn();
    expect(frames).toHaveLength(2);
    expect(dataOf(await call('get_job', job))).toMatchObject({
      state: 'finished',
      result: {
        outcome: 'unknown',
        data: { results: [{ photo_id: '1' }] },
        unknown: [{ photo_id: '2', reason: 'in flight' }],
        remaining: [3],
      },
    });
  });

  it('keeps every export input remaining when the folder read cannot be sent', async () => {
    const { start, call, frames } = leader(false);
    const job = await start('export_photos', { photo_ids: [1, 2], destination: '/out', on_existing: 'overwrite' });
    expect(frames.map(({ action }) => action)).toEqual(['read_export_folders']);
    expect(dataOf(await call('get_job', job))).toEqual({
      ...job,
      state: 'finished',
      result: {
        outcome: 'failed',
        remaining: [1, 2],
        error:
          '2 still to process (resend remaining); Failed to send request to plugin (socket dropped); nothing was written',
      },
    });
  });

  it('does not mark a rejected overwrite preset as an unsent export', async () => {
    const { start, call, frames, dispatcher, turn } = leader();
    const job = await start('export_photos', {
      photo_ids: [1, 2],
      export_preset: 'Delivery',
      on_existing: 'overwrite',
    });
    dispatcher.handleResponseLine(JSON.stringify({ id: frames[0].id, effect: 'none', error: 'Invalid preset' }));
    await turn();
    expect(frames.map(({ action }) => action)).toEqual(['read_export_folders']);
    expect(dataOf(await call('get_job', job))).toEqual({
      ...job,
      state: 'finished',
      result: { outcome: 'failed', error: 'Invalid preset; nothing was written' },
    });
  });

  it('runs only one export slice and retains the delivery paths', async () => {
    const { start, call, frames, reply } = leader();
    const job = await start('export_photos', { photo_ids: [1, 2], destination: '/out' });
    expect(frames[0]).toMatchObject({ action: 'write_exports', params: { photo_ids: [1, 2], destination: '/out' } });
    await reply({
      data: { files: [{ photo_id: '1', path: '/out/1.jpg' }], destination: '/out' },
      remaining: [2],
      stop_cause: 'out_of_time',
    });
    expect(frames).toHaveLength(1);
    expect(dataOf(await call('get_job', job))).toEqual({
      ...job,
      state: 'finished',
      result: {
        outcome: 'partial',
        data: { files: [{ photo_id: '1', path: '/out/1.jpg' }], destination: '/out' },
        remaining: [2],
        error: '1 still to process (resend remaining)',
      },
    });
  });

  it('checks admission and argument rules and exposes only get_job to a read-only client', async () => {
    const { call, connect, frames } = leader();
    const access = createToolAccess({ toolsets: ['core', 'develop'], readOnly: true });
    const names = access.tools.tools.map((tool) => tool.name);
    expect(names).toContain('get_job');
    expect(names).not.toContain('cancel_job');
    expect(envelopeOf(await access.restrict(call)('cancel_job', { job_id: 'x' })).error).toContain('READ_ONLY');
    expect(envelopeOf(await call('apply_auto_adjustments', { photo_ids: [1], background: true })).error).toContain(
      'tone or white_balance',
    );
    connect(null);
    expect(
      envelopeOf(await call('apply_auto_adjustments', { photo_ids: [1], tone: true, background: true })).error,
    ).toContain('not connected');
    expect(frames).toEqual([]);
  });
});

describe('job outcomes across queue turns', () => {
  it.each(['lost', 'unsent'])('keeps the first four photos when the second slice is %s', async (mode) => {
    const { start, call, frames, dispatcher, connect, reply, turn } = leader();
    const job = await start('apply_denoise', { photo_ids: [1, 2, 3, 4, 5, '/six.jpg'], amount: 50 });
    if (mode === 'unsent') connect(2);
    await reply({
      data: { results: [{ photo_id: '1' }, { photo_id: '2' }, { photo_id: '3' }, { photo_id: '4' }] },
      remaining: [5, '/six.jpg'],
      stop_cause: 'out_of_time',
    });
    if (mode === 'lost') {
      expect(frames[1]?.params.photo_ids).toEqual([5, '/six.jpg']);
      connect(null);
      dispatcher.rejectPending('socket lost');
      await turn();
    } else expect(frames).toHaveLength(1);
    const record = dataOf(await call('get_job', job));
    expect(record).toMatchObject({
      ...job,
      state: 'finished',
      result: {
        data: { results: [{ photo_id: '1' }, { photo_id: '2' }, { photo_id: '3' }, { photo_id: '4' }] },
        ...(mode === 'lost'
          ? {
              outcome: 'unknown',
              unknown: [
                { photo_id: '5', reason: 'socket lost' },
                { path: '/six.jpg', reason: 'socket lost' },
              ],
            }
          : { outcome: 'partial', remaining: [5, '/six.jpg'] }),
      },
    });
  });

  it('aborts while queued with every input remaining', async () => {
    const { start, call, frames, reply, turn } = leader();
    const blocking = call('apply_auto_adjustments', { photo_ids: [1], tone: true });
    const job = await start('apply_denoise', { photo_ids: [2, '3'], amount: 42 });
    expect(dataOf(await call('get_job', job))).toEqual({ ...job, state: 'queued' });
    await call('cancel_job', job);
    await turn();
    expect(dataOf(await call('get_job', job))).toMatchObject({
      state: 'finished',
      result: { outcome: 'failed', remaining: [2, '3'] },
    });
    await reply({ data: { results: [{ photo_id: '1' }] } });
    await blocking;
    expect(frames).toHaveLength(1);
  });

  it('yields the next turn and stops on expiry in the queue without resending', async () => {
    vi.useFakeTimers({ toFake: ['Date', 'setTimeout', 'clearTimeout'] });
    const { start, call, frames, dispatcher, reply, turn } = leader();
    const job = await start('apply_denoise', { photo_ids: [1, 2], amount: 42 });
    const blocking = call('apply_auto_adjustments', { photo_ids: [3], tone: true });
    await turn();
    await reply({ data: { results: [{ photo_id: '1' }] }, remaining: [2], stop_cause: 'out_of_time' });
    expect(frames[1].action).toBe('apply_auto_adjustments');
    expect(dataOf(await call('get_job', job))).toEqual({ ...job, state: 'queued' });
    await vi.advanceTimersByTimeAsync(300000);
    await blocking;
    dispatcher.rejectPending('closed');
    await turn();
    expect(dataOf(await call('get_job', job))).toMatchObject({
      state: 'finished',
      result: {
        outcome: 'partial',
        data: { results: [{ photo_id: '1' }] },
        remaining: [2],
        error: expect.stringContaining('busy') as unknown,
      },
    });
    expect(frames.map((f) => f.action)).toEqual(['apply_denoise', 'apply_auto_adjustments', 'cancel']);
  });

  it('retains only the last 50 completions for 30 minutes and loses jobs on leader replacement', async () => {
    vi.useFakeTimers({ toFake: ['Date'] });
    const { start, call, reply } = leader();
    const jobs: { job_id: string }[] = [];
    for (let i = 0; i < 51; i++) {
      const job = await start('apply_denoise', { photo_ids: [1], amount: 42 });
      await reply({ data: { results: [{ photo_id: '1' }] } });
      jobs.push(job);
    }
    const missing = async (index: number) =>
      expect(envelopeOf(await call('get_job', jobs[index]))).toMatchObject({
        outcome: 'failed',
        not_found: [jobs[index].job_id],
      });
    await missing(0);
    expect(envelopeOf(await leader().call('get_job', jobs[1]))).toMatchObject({
      outcome: 'failed',
      not_found: [jobs[1].job_id],
    });
    vi.setSystemTime(Date.now() + 1799999);
    expect(dataOf(await call('get_job', jobs[1]))).toMatchObject({ state: 'finished' });
    vi.setSystemTime(Date.now() + 1);
    await missing(50);
  });
});

it('expires a record 30 minutes after completion even when the plug-in is offline', async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  const { start, call, reply, connect } = leader();
  const job = await start('apply_auto_adjustments', { photo_ids: [1], tone: true });
  vi.setSystemTime(Date.now() + 200000);
  await reply({ data: { results: [{ photo_id: '1' }] } });
  connect(null);
  vi.setSystemTime(Date.now() + 1799999);
  expect(dataOf(await call('get_job', job))).toMatchObject({ state: 'finished' });
  vi.setSystemTime(Date.now() + 1);
  expect(envelopeOf(await call('get_job', job))).toMatchObject({ outcome: 'failed', not_found: [job.job_id] });
});

it('keeps all export inputs remaining if cancelled while waiting to read HDR modes', async () => {
  const { start, call, reply, frames, turn } = leader();
  const blocking = call('apply_denoise', { photo_ids: [1], amount: 42 });
  await turn();
  const job = await start('export_photos', {
    photo_ids: [2],
    destination: '/out',
    settings: { enableHDRDisplay: true },
  });
  await reply({ data: { needs_hdr_modes: true } });
  await call('cancel_job', job);
  await turn();
  expect(dataOf(await call('get_job', job))).toMatchObject({
    state: 'finished',
    result: { outcome: 'failed', remaining: [2] },
  });
  expect(frames.map((f) => f.action)).toEqual(['apply_denoise', 'write_exports']);
  await reply({ data: { results: [{ photo_id: '1' }] } }, 0);
  await blocking;
});

it('does not launch work after the caller aborted during admission', async () => {
  const client = new AbortController();
  const send = vi.fn(async () => ({ id: 'x', result: {} }));
  const call = createCallToolHandler({
    dispatcher: { call: send },
    admitted: () => 1,
    settleReadiness: async () => client.abort(),
  });
  expect(
    envelopeOf(
      await call('apply_denoise', { photo_ids: [1], amount: 42, background: true }, { signal: client.signal }),
    ),
  ).toEqual({ outcome: 'failed', error: 'Request cancelled' });
  expect(send).not.toHaveBeenCalled();
});

it('refuses a forwarded background start on a temporary leader', async () => {
  const send = vi.fn(async () => ({ id: 'x', result: {} }));
  const call = createCallToolHandler({ dispatcher: { call: send }, admitted: () => 1, oneShot: true });
  expect(envelopeOf(await call('apply_denoise', { photo_ids: [1], amount: 42, background: true }))).toEqual({
    outcome: 'failed',
    error: 'background requires a long-lived MCP server.',
  });
  expect(send).not.toHaveBeenCalled();
});

it('preserves prior results when Lightroom refuses a later slice', async () => {
  const { start, call, dispatcher, frames, reply, turn } = leader();
  const job = await start('apply_auto_adjustments', { photo_ids: [1, 2], tone: true });
  await reply({ data: { results: [{ photo_id: '1' }] }, remaining: [2], stop_cause: 'out_of_time' });
  dispatcher.handleResponseLine(JSON.stringify({ id: frames[1].id, error: 'crop tool open', effect: 'none' }));
  await turn();
  expect(dataOf(await call('get_job', job))).toMatchObject({
    state: 'finished',
    result: {
      outcome: 'partial',
      data: { results: [{ photo_id: '1' }] },
      failed: [{ photo_id: '2', reason: 'crop tool open' }],
    },
  });
});

it.each([
  ['apply_auto_adjustments', { tone: true }, false],
  ['apply_denoise', { amount: 42 }, true],
  ['export_photos', { destination: '/out' }, false],
] as const)(
  'returns the unstarted inputs when %s is cancelled after send but before the handler',
  async (name, args, later) => {
    const { start, call, frames, reply, dispatcher, turn } = leader();
    const job = await start(name, { ...args, photo_ids: later ? [1, 2, '/3.jpg'] : [2, '/3.jpg'] });
    if (later)
      await reply({ data: { results: [{ photo_id: '1' }] }, remaining: [2, '/3.jpg'], stop_cause: 'out_of_time' });
    const frame = frames.at(-1)!;
    await call('cancel_job', job);
    dispatcher.handleResponseLine(
      JSON.stringify({ id: frame.id, error: 'cancelled before start', effect: 'none', cancelled_before_start: true }),
    );
    await turn();
    expect(dataOf(await call('get_job', job))).toEqual({
      ...job,
      state: 'finished',
      result: {
        ...(later ? { outcome: 'partial', data: { results: [{ photo_id: '1' }] } } : { outcome: 'failed' }),
        remaining: [2, '/3.jpg'],
        error: '2 still to process (resend remaining); cancelled before start',
      },
    });
  },
);

it.each(['reply', 'grace', 'plugin timeout'])('leader shutdown cancels jobs and waits for %s', async (end) => {
  const { dispatcher, frames, turn } = leader();
  const windows = process.platform === 'win32';
  const directory = mkdtempSync(join(windows ? tmpdir() : '/tmp', 'jobs-'));
  const stop = vi.fn();
  let releaseReply: (() => void) | undefined;
  const options: BridgeOptions = {
    ipcPath: windows ? `\\\\.\\pipe\\${basename(directory)}` : join(directory, 'bridge.sock'),
    server: { version: '1', build: 'server', plugin: 'plugin' },
    acquireLock: () => acquireInstanceLock(1, 2, directory),
    startLeader: (jobs) => {
      const call = createCallToolHandler({ dispatcher, admitted: () => 1, jobs });
      return {
        stop,
        callTool: async (name, args, options) => {
          const result = await call(name, args, options);
          if (name === 'cancel_job') await new Promise<void>((resolve) => (releaseReply = resolve));
          return result;
        },
      };
    },
    readToken: () => 'token',
    holderUnresponsive: () => false,
    lockHolder: () => process.pid,
  };
  const bridge = new Bridge(options);
  const follower = new Bridge(options);
  try {
    await bridge.start();
    await follower.start();
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] });
    const start = () => bridge.callTool('apply_denoise', { photo_ids: [1, 2], amount: 42, background: true });
    expect(envelopeOf(await start()).outcome).toBe('done');
    const second = dataOf(await start());
    await turn();
    const shutdown = bridge.shutdown(5000);
    await turn();
    expect(frames[1]).toMatchObject({ action: 'cancel', params: { request_id: frames[0].id } });
    expect(stop).not.toHaveBeenCalled();
    expect(dataOf(await bridge.callTool('get_job', second))).toMatchObject({
      state: 'finished',
      result: { remaining: [1, 2] },
    });
    expect(envelopeOf(await start()).outcome).toBe('failed');
    const late = follower.callTool('apply_auto_adjustments', { photo_ids: [3], tone: true });
    const pending = follower.callTool('cancel_job', second);
    const finished = {
      outcome: 'done',
      data: { state: 'finished', result: { outcome: 'failed', remaining: [1, 2] } },
    };
    expect(envelopeOf(await follower.callTool('get_job', second))).toMatchObject(finished);
    expect(releaseReply).toBeDefined();
    await vi.advanceTimersByTimeAsync(2000);
    if (end !== 'plugin timeout') {
      dispatcher.handleResponseLine(
        JSON.stringify({ id: frames[0].id, result: { remaining: [2], stop_cause: 'out_of_time' } }),
      );
      await turn();
      expect(stop).not.toHaveBeenCalled();
    }
    if (end !== 'grace') {
      releaseReply?.();
      expect(envelopeOf(await pending)).toMatchObject(finished);
    }
    if (end !== 'reply') {
      await vi.advanceTimersByTimeAsync(2999);
      expect(stop).not.toHaveBeenCalled();
      await vi.advanceTimersByTimeAsync(1);
      expect(stop).toHaveBeenCalledOnce();
    }
    await shutdown;
    if (end === 'grace') expect(envelopeOf(await pending).outcome).toBe('unknown');
    expect.soft(envelopeOf(await late)).toEqual({
      outcome: 'failed',
      error: 'The bridge is shutting down. Nothing was sent to Lightroom.',
    });
    expect(stop).toHaveBeenCalledOnce();
    expect(frames.map((frame) => frame.action)).toEqual(['apply_denoise', 'cancel']);
  } finally {
    releaseReply?.();
    dispatcher.rejectPending('closed');
    follower.stop();
    bridge.stop();
    rmSync(directory, { recursive: true, force: true });
  }
});
