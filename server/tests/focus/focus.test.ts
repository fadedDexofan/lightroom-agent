import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  PluginNotSentError,
  PluginTimeoutError,
  REQUEST_CANCELLED,
  type PluginResponse,
} from '../../src/bridge/dispatcher.js';
import { assessFocus, FOCUS_PHOTO_SECONDS } from '../../src/focus/assess-focus.js';
import type { FocusWorker } from '../../src/focus/focus-worker.js';
import { stdioFocusWorker } from '../../src/focus/stdio-focus-worker.js';
import { BATCH_REPLY_RESERVE_MS } from '../../src/tools/input-batch.js';
import { isReadOnlyTool } from '../../src/tools/tool-contracts.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { finishReply } from '../../src/tools/tool-result.js';
import { VERSION } from '../../src/version.js';
import { envelopeOf } from '../helpers/envelope.js';
import { onHost, restoreHost } from '../helpers/host-platform.js';

const FAKE_WORKER = fileURLToPath(new URL('../helpers/fake-focus-worker.ts', import.meta.url));
const BUDGET_MS = BATCH_REPLY_RESERVE_MS + 30_000;

interface Photo {
  file: string;
  capture_seconds?: number;
  orientation?: string;
  master?: number;
}

let scratch: string | undefined;

afterEach(() => {
  restoreHost();
  vi.restoreAllMocks();
  if (scratch) fs.rmSync(scratch, { recursive: true, force: true });
  scratch = undefined;
});

function scratchFolder(): string {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'assess-focus-'));
  return scratch;
}

function catalog(photos: Record<number, Photo>) {
  const actions: string[] = [];
  const call = async (action: string, params: unknown): Promise<PluginResponse> => {
    actions.push(action);
    if (action !== 'read_focus_sources') return { id: 'test', result: { data: { photos: [{ photo_id: '1' }] } } };
    const given = (params as { photo_ids: (number | string)[] }).photo_ids;
    const ids = given.filter((id, index) => given.findIndex((other) => String(other) === String(id)) === index);
    const found = ids.filter((id) => photos[Number(id)] !== undefined);
    return {
      id: 'test',
      result: {
        data: {
          photos: found.map((id) => {
            const photo = photos[Number(id)];
            const original = photo.master ?? Number(id);
            const source = photos[original];
            return {
              input: id,
              photo_id: String(id),
              path: `/shoot/${original}/${source.file}.CR3`,
              orientation: source.orientation ?? 'AB',
              ...(photo.capture_seconds === undefined ? {} : { capture_seconds: photo.capture_seconds }),
              ...(photo.master === undefined ? {} : { master_photo_id: String(photo.master) }),
            };
          }),
        },
        not_found: ids.filter((id) => photos[Number(id)] === undefined),
      },
    };
  };
  return { actions, dispatcher: { call } };
}

const fakeWorker = (version = VERSION, pidFile?: string) =>
  stdioFocusWorker({ command: process.execPath, args: [FAKE_WORKER, version, ...(pidFile ? [pidFile] : [])] });

async function assessed(
  photos: Record<number, Photo>,
  ids: (number | string)[],
  budgetMs = BUDGET_MS,
  pidFile?: string,
) {
  const { actions, dispatcher } = catalog(photos);
  const reply = await assessFocus({ photo_ids: ids }, dispatcher, budgetMs, undefined, fakeWorker(VERSION, pidFile));
  return { actions, result: finishReply(true, reply) };
}

function exited(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return false;
  } catch {
    return true;
  }
}

describe('assess_focus', () => {
  it('assess_focus_reports_every_worker_state: each worker answer, a crash and the batch limit reach the agent, and nothing is written', async () => {
    const photos: Record<number, Photo> = {
      1: { file: 'blur-0.4', capture_seconds: 0 },
      2: { file: 'no_bird', capture_seconds: 1 },
      3: { file: 'no_confident_eye', capture_seconds: 2 },
      4: { file: 'undecodable', capture_seconds: 3 },
      5: { file: 'unreadable', capture_seconds: 10 },
      6: { file: 'blur-0.3' },
      7: { file: 'blur-0.1', capture_seconds: 11, orientation: 'DA' },
      8: { file: 'crash', capture_seconds: 20 },
      9: { file: 'blur-0.2', capture_seconds: 21 },
    };
    const { actions, result } = await assessed(photos, [9, 8, 7, 6, 5, 4, 3, 2, 1, 99]);
    expect(result).toMatchObject({
      outcome: 'partial',
      data: {
        bursts: [
          {
            ranked: [{ photo_id: '1', rank: 1, blur_on_edges: 0.4 }],
            not_assessed: [
              { photo_id: '2', reason: 'no_bird' },
              { photo_id: '3', reason: 'no_confident_eye' },
              { photo_id: '4', reason: 'undecodable', detail: 'rawler cannot decode this file' },
            ],
          },
          { ranked: [{ photo_id: '7', rank: 1, blur_on_edges: 0.1 }], not_assessed: [] },
        ],
      },
      failed: [
        { photo_id: '6', reason: expect.stringContaining('no capture time') as unknown },
        { photo_id: '5', reason: 'unreadable: cannot read /shoot/5/unreadable.CR3' },
        { photo_id: '8', reason: expect.stringMatching(/stopped.*status 101.*panicked/) as unknown },
      ],
      remaining: [9],
      not_found: [99],
    });
    expect(actions).toEqual(['read_focus_sources']);
    expect(isReadOnlyTool('assess_focus')).toBe(true);

    const handler = createCallToolHandler({ admitted: () => 0, dispatcher: catalog({}).dispatcher });
    const tooMany = envelopeOf(
      await handler('assess_focus', { photo_ids: Array.from({ length: 501 }, (_, index) => index + 1) }),
    );
    expect(tooMany).toMatchObject({ outcome: 'failed', error: expect.stringContaining('500') as unknown });
  });

  it('a_timeout_keeps_returned_scores: A scored, B started and C not started when the budget runs out', async () => {
    const pidFile = path.join(scratchFolder(), 'worker.pid');
    const photos: Record<number, Photo> = {
      1: { file: 'blur-0.3', capture_seconds: 0 },
      2: { file: 'hang', capture_seconds: 1 },
      3: { file: 'blur-0.2', capture_seconds: 2 },
    };
    const { result } = await assessed(photos, [1, 2, 3], BATCH_REPLY_RESERVE_MS + 1500, pidFile);
    expect(result).toMatchObject({
      outcome: 'partial',
      data: { bursts: [{ ranked: [{ photo_id: '1', rank: 1, blur_on_edges: 0.3 }], not_assessed: [] }] },
      failed: [{ photo_id: '2', reason: expect.stringMatching(/time ran out.*stopped/) as unknown }],
      remaining: [3],
    });
    const pid = Number(fs.readFileSync(pidFile, 'utf8'));
    await vi.waitFor(() => expect(exited(pid)).toBe(true));
  });

  it('per_photo_bound_stops_an_overrun: with ample batch time a photo gets 15 s, then fails with the overrun cause, keeping completed and remaining photos', async () => {
    const pidFile = path.join(scratchFolder(), 'worker.pid');
    const limits: number[] = [];
    const recorded: FocusWorker = {
      start: async (timeoutMs) => {
        const session = await fakeWorker(VERSION, pidFile).start(timeoutMs);
        return {
          assess: (source, limitMs) => {
            limits.push(limitMs);
            return session.assess(source, limitMs);
          },
          stop: () => session.stop(),
        };
      },
    };
    const { dispatcher } = catalog({
      1: { file: 'blur-0.4', capture_seconds: 0 },
      2: { file: 'hang', capture_seconds: 1 },
      3: { file: 'blur-0.2', capture_seconds: 2 },
    });
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] });
    let reply;
    try {
      let settled = false;
      const call = assessFocus(
        { photo_ids: [1, 2, 3] },
        dispatcher,
        BATCH_REPLY_RESERVE_MS + 120_000,
        undefined,
        recorded,
      );
      void call.finally(() => {
        settled = true;
      });
      while (limits.length < 2) await new Promise((resolve) => setImmediate(resolve));
      expect(limits).toEqual([FOCUS_PHOTO_SECONDS * 1000, FOCUS_PHOTO_SECONDS * 1000]);
      await vi.advanceTimersByTimeAsync(FOCUS_PHOTO_SECONDS * 1000 - 1);
      expect(settled).toBe(false);
      await vi.advanceTimersByTimeAsync(1);
      reply = await call;
    } finally {
      vi.useRealTimers();
    }
    expect(finishReply(true, reply)).toMatchObject({
      outcome: 'partial',
      data: { bursts: [{ ranked: [{ photo_id: '1', rank: 1, blur_on_edges: 0.4 }], not_assessed: [] }] },
      failed: [
        { photo_id: '2', reason: `The focus worker took more than ${FOCUS_PHOTO_SECONDS} s on it, so it was stopped` },
      ],
      remaining: [3],
    });
    const pid = Number(fs.readFileSync(pidFile, 'utf8'));
    await vi.waitFor(() => expect(exited(pid)).toBe(true));
  });

  it('virtual_copies_share_their_master_result: one assessment and one place per original, led by the master or the first requested copy', async () => {
    const sent: { path: string; orientation: string }[] = [];
    const recorded: FocusWorker = {
      start: async (timeoutMs) => {
        const session = await fakeWorker().start(timeoutMs);
        return {
          assess: (source, limitMs) => {
            sent.push({ path: source.path, orientation: source.orientation });
            return session.assess(source, limitMs);
          },
          stop: () => session.stop(),
        };
      },
    };
    const { dispatcher } = catalog({
      1: { file: 'blur-0.2', capture_seconds: 0, orientation: 'DA' },
      2: { file: 'copy', capture_seconds: 0, orientation: 'BC', master: 1 },
      3: { file: 'copy', capture_seconds: 0, master: 1 },
      4: { file: 'blur-0.6', capture_seconds: 1 },
      5: { file: 'copy', capture_seconds: 1, orientation: 'CD', master: 4 },
      6: { file: 'copy', capture_seconds: 1, master: 4 },
      7: { file: 'no_bird', capture_seconds: 2 },
      12: { file: 'copy', capture_seconds: 2, master: 7 },
      8: { file: 'unreadable', capture_seconds: 10 },
      9: { file: 'copy', capture_seconds: 10, master: 8 },
      10: { file: 'blur-0.5' },
      11: { file: 'copy', master: 10 },
    });
    const reply = await assessFocus(
      { photo_ids: [3, 1, 2, 6, 5, 7, 12, 9, 8, 11, 10] },
      dispatcher,
      BUDGET_MS,
      undefined,
      recorded,
    );
    expect(finishReply(true, reply)).toEqual({
      outcome: 'partial',
      data: {
        bursts: [
          {
            ranked: [
              { photo_id: '6', rank: 1, blur_on_edges: 0.6, same_original: ['5'] },
              { photo_id: '1', rank: 2, blur_on_edges: 0.2, same_original: ['3', '2'] },
            ],
            not_assessed: [{ photo_id: '7', reason: 'no_bird', same_original: ['12'] }],
          },
        ],
      },
      error: '4 failed',
      failed: [
        { photo_id: '11', reason: expect.stringContaining('no capture time') as unknown },
        { photo_id: '10', reason: expect.stringContaining('no capture time') as unknown },
        { photo_id: '9', reason: 'unreadable: cannot read /shoot/8/unreadable.CR3' },
        { photo_id: '8', reason: 'unreadable: cannot read /shoot/8/unreadable.CR3' },
      ],
    });
    expect(sent).toEqual([
      { path: '/shoot/1/blur-0.2.CR3', orientation: 'DA' },
      { path: '/shoot/4/blur-0.6.CR3', orientation: 'AB' },
      { path: '/shoot/7/no_bird.CR3', orientation: 'AB' },
      { path: '/shoot/8/unreadable.CR3', orientation: 'AB' },
    ]);
  });

  it('a_stopped_original_stops_every_copy: a lost worker fails each requested photo of its original, and the originals not started stay remaining by input', async () => {
    const { result } = await assessed(
      {
        1: { file: 'blur-0.3', capture_seconds: 0 },
        2: { file: 'crash', capture_seconds: 1 },
        3: { file: 'copy', capture_seconds: 1, master: 2 },
        4: { file: 'blur-0.2', capture_seconds: 2 },
        5: { file: 'copy', capture_seconds: 2, master: 4 },
      },
      [1, 3, 2, 5, 4],
    );
    expect(result).toMatchObject({
      outcome: 'partial',
      data: { bursts: [{ ranked: [{ photo_id: '1', rank: 1, blur_on_edges: 0.3 }], not_assessed: [] }] },
      failed: [
        { photo_id: '3', reason: expect.stringMatching(/stopped.*status 101/) as unknown },
        { photo_id: '2', reason: expect.stringMatching(/stopped.*status 101/) as unknown },
      ],
      remaining: [5, 4],
    });
  });

  it('a_deadline_leaves_every_copy_remaining: an original not started in time leaves each of its requested photos remaining', async () => {
    let clock = 0;
    vi.spyOn(performance, 'now').mockImplementation(() => clock);
    const sent: string[] = [];
    const stub: FocusWorker = {
      start: async () => ({
        assess: async (source) => {
          sent.push(source.path);
          clock += BUDGET_MS;
          return { kind: 'assessed', blurOnEdges: 0.4 };
        },
        stop: () => {},
      }),
    };
    const { dispatcher } = catalog({
      1: { file: 'blur-0.4', capture_seconds: 0 },
      2: { file: 'blur-0.1', capture_seconds: 1 },
      3: { file: 'copy', capture_seconds: 1, master: 2 },
    });
    const reply = await assessFocus({ photo_ids: [3, 1, 2] }, dispatcher, BUDGET_MS, undefined, stub);
    expect(finishReply(true, reply)).toMatchObject({
      outcome: 'partial',
      data: { bursts: [{ ranked: [{ photo_id: '1', rank: 1, blur_on_edges: 0.4 }], not_assessed: [] }] },
      remaining: [3, 2],
    });
    expect(sent).toEqual(['/shoot/1/blur-0.4.CR3']);
  });

  it('keeps the first spelling of a repeated input, as the catalog resolver does', async () => {
    const { result } = await assessed({}, [73, '73']);
    expect(result).toEqual({ outcome: 'failed', error: '1 not found', not_found: [73] });
  });

  it('catalog_read_timeout_keeps_inputs_remaining: a source read past its deadline names the cause and leaves every input remaining', async () => {
    const late = {
      call: (): Promise<PluginResponse> => Promise.reject(new PluginTimeoutError(4000, Promise.resolve())),
    };
    const reply = await assessFocus({ photo_ids: [1, '2', 3] }, late, BUDGET_MS, undefined, fakeWorker());
    expect(finishReply(true, reply)).toEqual({
      outcome: 'failed',
      error: expect.stringMatching(/3 still to process.*paths.*Plugin response timeout \(4s\)/) as unknown,
      remaining: [1, '2', 3],
    });
    const unsent = { call: (): Promise<PluginResponse> => Promise.reject(new PluginNotSentError(REQUEST_CANCELLED)) };
    await expect(assessFocus({ photo_ids: [1] }, unsent, BUDGET_MS, undefined, fakeWorker())).rejects.toThrow(
      PluginNotSentError,
    );
  });

  it('bursts_follow_the_validated_grouping: photos 3 s apart form one burst ranked worst first, ties in capture order', async () => {
    const photos: Record<number, Photo> = {
      1: { file: 'blur-0.5', capture_seconds: 0 },
      2: { file: 'blur-0.2', capture_seconds: 3 },
      3: { file: 'blur-0.2', capture_seconds: 6 },
      4: { file: 'no_bird', capture_seconds: 4 },
      5: { file: 'blur-0.9', capture_seconds: 10 },
    };
    const pidFile = path.join(scratchFolder(), 'worker.pid');
    const { result } = await assessed(photos, [3, 5, 1, 4, 2], BUDGET_MS, pidFile);
    await vi.waitFor(() => expect(exited(Number(fs.readFileSync(pidFile, 'utf8')))).toBe(true));
    expect(result).toEqual({
      outcome: 'done',
      data: {
        bursts: [
          {
            ranked: [
              { photo_id: '1', rank: 1, blur_on_edges: 0.5 },
              { photo_id: '2', rank: 2, blur_on_edges: 0.2 },
              { photo_id: '3', rank: 3, blur_on_edges: 0.2 },
            ],
            not_assessed: [{ photo_id: '4', reason: 'no_bird' }],
          },
          { ranked: [{ photo_id: '5', rank: 1, blur_on_edges: 0.9 }], not_assessed: [] },
        ],
      },
    });
  });

  it.skipIf(process.platform === 'win32')(
    'starts the installed worker with the detector and keypoint models in that order',
    async () => {
      onHost('darwin', 'arm64');
      const home = scratchFolder();
      vi.spyOn(os, 'homedir').mockReturnValue(home);
      const folder = path.join(home, '.config', 'lightroom-agent', 'focus');
      fs.mkdirSync(folder, { recursive: true });
      const models = ['bird_detect_v1_dyn.onnx', 'eye_pose_v0_dyn.onnx'].map((name) => path.join(folder, name));
      for (const model of models) fs.writeFileSync(model, 'model');
      const argsFile = path.join(home, 'args.txt');
      fs.writeFileSync(
        path.join(folder, 'focus-worker-darwin-arm64'),
        `#!/bin/sh\nprintf '%s\\n' "$@" > '${argsFile}'\nexec '${process.execPath}' '${FAKE_WORKER}' '${VERSION}'\n`,
        { mode: 0o755 },
      );
      const handler = createCallToolHandler({
        admitted: () => 0,
        dispatcher: catalog({ 1: { file: 'blur-0.5', capture_seconds: 0 } }).dispatcher,
      });
      expect(envelopeOf(await handler('assess_focus', { photo_ids: [1] }))).toEqual({
        outcome: 'done',
        data: { bursts: [{ ranked: [{ photo_id: '1', rank: 1, blur_on_edges: 0.5 }], not_assessed: [] }] },
      });
      expect(fs.readFileSync(argsFile, 'utf8').trimEnd().split('\n')).toEqual(models);
    },
  );

  it.each([
    ['darwin', 'x64'],
    ['linux', 'x64'],
  ])(
    'names the platforms that have a worker when %s-%s has none, before reading the catalog',
    async (platform, arch) => {
      onHost(platform, arch);
      const { actions, dispatcher } = catalog({ 1: { file: 'blur-0.5', capture_seconds: 0 } });
      const handler = createCallToolHandler({ admitted: () => 0, dispatcher });
      expect(envelopeOf(await handler('assess_focus', { photo_ids: [1] }))).toEqual({
        outcome: 'failed',
        error: `No focus worker is built for ${platform}-${arch}, only for darwin-arm64, win32-x64`,
      });
      expect(actions).toEqual([]);
    },
  );

  it('bursts_measure_gaps_in_whole_seconds: capture times are cut to whole seconds before the 3 s gap is measured', async () => {
    const photos: Record<number, Photo> = {
      1: { file: 'blur-0.1', capture_seconds: 10 },
      2: { file: 'blur-0.2', capture_seconds: 13.4 },
      3: { file: 'blur-0.3', capture_seconds: 20.6 },
      4: { file: 'blur-0.4', capture_seconds: 24 },
    };
    const { result } = await assessed(photos, [1, 2, 3, 4]);
    expect(result).toMatchObject({
      outcome: 'done',
      data: {
        bursts: [
          { ranked: [{ photo_id: '2' }, { photo_id: '1' }] },
          { ranked: [{ photo_id: '3' }] },
          { ranked: [{ photo_id: '4' }] },
        ],
      },
    });
  });

  it('missing_or_mismatched_component_fails_the_call: the call names the install or reinstall command, and other tools are unaffected', async () => {
    onHost('darwin', 'arm64');
    vi.spyOn(os, 'homedir').mockReturnValue(scratchFolder());
    const { actions, dispatcher } = catalog({ 1: { file: 'blur-0.5', capture_seconds: 0 } });
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher });
    expect(envelopeOf(await handler('assess_focus', { photo_ids: [1] }))).toEqual({
      outcome: 'failed',
      error: expect.stringMatching(/not installed.*Install it with `lightroom-agent install-focus`/) as unknown,
    });
    expect(actions).toEqual([]);
    expect(envelopeOf(await handler('get_photo_metadata', { photo_ids: [1] })).outcome).toBe('done');

    await expect(
      assessFocus({ photo_ids: [1] }, dispatcher, BUDGET_MS, undefined, fakeWorker('0.0.1')),
    ).rejects.toThrow(
      `version 0.0.1 and this server is ${VERSION}. Reinstall it with \`lightroom-agent install-focus\``,
    );
    await expect(
      assessFocus({ photo_ids: [1] }, dispatcher, BUDGET_MS, undefined, fakeWorker('startup_failed')),
    ).rejects.toThrow(/detector\.onnx cannot be loaded.*Reinstall it with `lightroom-agent install-focus`/);
    expect(actions).toEqual(['read_photo_metadata']);
  });
});
