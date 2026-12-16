import { describe, it, expect, afterEach, beforeEach, vi } from 'vitest';
import { midGreyJpeg } from '../helpers/jpeg.js';
import { logTimingTo } from '../../src/bridge/timing-log.js';
import { createCallToolHandler, NOT_CONNECTED_MESSAGE } from '../../src/tools/tool-handler.js';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { DISPATCHED_ACTIONS, TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';
import { developAccessByHandler } from '../helpers/lua-reach.js';
import { validateToolArgs } from '../helpers/validate.js';
import { DEVELOP_KEYS, LOCAL_KEYS } from '../../src/develop/develop-keys.js';
import { dataOf, envelopeOf } from '../helpers/envelope.js';

import {
  Dispatcher,
  PluginNotSentError,
  PluginTimeoutError,
  type PluginResponse,
} from '../../src/bridge/dispatcher.js';
import { PluginLiveness } from '../../src/bridge/plugin-liveness.js';

function makeHandler(
  opts: {
    ready?: boolean;
    call?: (action: string, params: unknown, budget?: number) => Promise<PluginResponse>;
  } = {},
) {
  return createCallToolHandler({
    admitted: () => ((opts.ready ?? true) ? 0 : { generation: 0, reason: NOT_CONNECTED_MESSAGE }),
    dispatcher: {
      call: opts.call ?? (async () => ({ id: 'x', result: {} })),
    },
  });
}

describe('writes on the open catalog', () => {
  type Frame = { id: string; action: string };

  it('write_runs_on_whatever_catalog_is_open: a write after the catalog switched is sent and done', async () => {
    let open = 'Main.lrcat';
    const ran: string[] = [];
    const frames: Frame[] = [];
    const dispatcher: Dispatcher = new Dispatcher({
      send: (line) => {
        const frame = JSON.parse(line) as Frame;
        frames.push(frame);
        ran.push(`${frame.action} on ${open}`);
        const result =
          frame.action === 'read_settings_by_input'
            ? { data: { rows: [{ photo_id: '914', settings: { Glow: 60 } }] } }
            : { data: { photo_id: '914', settings: {} } };
        open = 'Work.lrcat';
        queueMicrotask(() => dispatcher.handleResponseLine(JSON.stringify({ id: frame.id, result })));
        return true;
      },
      getToken: () => 't',
      connectionGeneration: () => 0,
    });
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher });

    const envelope = envelopeOf(
      await handler('set_develop_settings', { photo_ids: [914], settings: { GlowStyle: 2 } }),
    );

    expect(envelope.outcome).toBe('done');
    expect(ran).toEqual(['read_settings_by_input on Main.lrcat', 'write_develop_settings on Work.lrcat']);
    expect(Object.keys(frames[1]).sort()).toEqual(
      ['action', 'budget_ms', 'expires_at_ms', 'hello', 'id', 'params', 'reportProgress'].sort(),
    );
  });
});

describe('createCallToolHandler', () => {
  it.each([
    {
      name: 'apply_auto_adjustments',
      args: { photo_ids: [1], tone: true },
      action: 'apply_auto_adjustments',
      result: { data: { results: [{ photo_id: '1', tone: 'applied', status: 'applied' }] } },
      expected: { outcome: 'done', data: { results: [{ photo_id: '1', tone: 'applied', status: 'applied' }] } },
    },
    {
      name: 'apply_denoise',
      args: { photo_ids: [1, 2], amount: 50 },
      action: 'apply_denoise',
      result: {
        data: { results: [{ photo_id: '1', status: 'unchanged' }] },
        remaining: [2],
        stop_cause: 'out_of_time' as const,
      },
      expected: {
        outcome: 'partial',
        data: { results: [{ photo_id: '1', status: 'unchanged' }] },
        remaining: [2],
        error: '1 still to process (resend remaining)',
      },
    },
    {
      name: 'export_photos',
      args: { photo_ids: [1], destination: '/out' },
      action: 'write_exports',
      result: { data: { files: [{ photo_id: '1', path: '/out/1.jpg' }], destination: '/out' } },
      expected: { outcome: 'done', data: { files: [{ photo_id: '1', path: '/out/1.jpg' }], destination: '/out' } },
    },
  ])('returns the foreground $name envelope in one call', async ({ name, args, action, result, expected }) => {
    const call = vi.fn(async () => ({ id: 'x', result }));
    const response = await makeHandler({ call })(name, args);
    expect(envelopeOf(response)).toEqual(expected);
    expect(response.isError).toBe(expected.outcome === 'done' ? undefined : true);
    expect(call).toHaveBeenCalledExactlyOnceWith(action, args, expect.any(Number), undefined);
  });

  it('answers invalid arguments as failed without sending anything to Lightroom', async () => {
    let calls = 0;
    const handler = makeHandler({
      call: async () => {
        calls++;
        return { id: '1', result: {} };
      },
    });

    const result = await handler('set_rating_and_flag', { photo_ids: [914], rating: 6 });

    expect(envelopeOf(result)).toEqual({
      outcome: 'failed',
      error: expect.stringContaining('Invalid arguments for set_rating_and_flag: rating') as unknown,
    });
    expect(calls).toBe(0);
  });

  it('refuses a name with no contract without sending it to Lightroom', async () => {
    let calls = 0;
    const handler = makeHandler({
      call: async () => {
        calls++;
        return { id: '1', result: {} };
      },
    });
    for (const name of ['write_develop_settings', 'set_selection']) {
      expect(envelopeOf(await handler(name, {}))).toEqual({
        outcome: 'failed',
        error: `Unknown tool "${name}". Only listed tools can be called.`,
      });
    }
    expect(calls).toBe(0);
  });

  it('returns isError when plugin not connected', async () => {
    const handler = makeHandler({ ready: false });
    const result = await handler('list_collections', {});
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toMatch(/not connected/i);
    expect(result.content[0].text).not.toMatch(/[\r\n]/);
    expect(result.content[0].text.length).toBeLessThan(160);
    expect(result.content[0].text).toContain("click 'Start Server'");
  });

  it('treats missing arguments as an empty object', async () => {
    const sent: unknown[] = [];
    const handler = makeHandler({
      call: async (_action, params) => {
        sent.push(params);
        return { id: '1', result: { data: {} } };
      },
    });

    expect((await handler('search_photos', undefined)).isError).toBeUndefined();
    expect(sent).toEqual([{}]);
    expect(envelopeOf(await handler('set_rating_and_flag', undefined))).toEqual({
      outcome: 'failed',
      error: expect.stringContaining('required property') as unknown,
    });
  });

  it('leaves an unqueued request unsent at its call minimum', async () => {
    const call = vi.fn(async () => ({ id: '1', result: { data: {} } }));
    const handler = makeHandler({ call });
    expect(envelopeOf(await handler('get_catalog_info', {}, { minimumMs: 30_000 }))).toEqual({
      outcome: 'failed',
      error: 'out_of_time',
    });
    expect(call).not.toHaveBeenCalled();
  });

  it('forwards action and args to dispatcher', async () => {
    let captured: { action: string; params: unknown } | null = null;
    const handler = makeHandler({
      call: async (action, params) => {
        captured = { action, params };
        return { id: '1', result: { data: { ok: true } } };
      },
    });
    await handler('search_photos', { rating: 5 });
    expect(captured).toEqual({ action: 'search_photos', params: { rating: 5 } });
  });

  it('leaves a result whose image field is not image data as plain JSON', async () => {
    const result = { name: 'Portfolio', image: 'cover.jpg' };
    const handler = makeHandler({ call: async () => ({ id: '1', result: { data: result } }) });
    const res = await handler('list_collections', {});

    expect(res.content).toHaveLength(1);
    expect(dataOf(res)).toEqual(result);
  });

  it('catches dispatcher rejections and returns isError', async () => {
    const handler = makeHandler({
      call: async () => {
        throw new Error('plug-in reply could not be read');
      },
    });
    const result = await handler('search_photos', {});
    expect(result.isError).toBe(true);
    expect(envelopeOf(result)).toEqual({ outcome: 'failed', error: 'plug-in reply could not be read' });
  });

  it('handles non-Error throws by stringifying', async () => {
    const handler = makeHandler({
      call: async () => {
        throw 'raw string';
      },
    });
    const result = await handler('set_rating_and_flag', { photo_ids: [914], rating: 3 });
    expect(result.isError).toBe(true);
    expect(envelopeOf(result)).toEqual({ outcome: 'unknown', error: 'raw string' });
  });
});

describe('result envelope at the call boundary', () => {
  const outcomeOf = async (name: string, args: Record<string, unknown>, reply: PluginResponse | Error) => {
    const result = await makeHandler({
      call: async () => {
        if (reply instanceof Error) throw reply;
        return reply;
      },
    })(name, args);
    const body = JSON.parse(result.content[0].text) as { outcome: string; error?: string; data?: unknown };
    return { isError: result.isError === true, ...body };
  };
  const write = ['set_rating_and_flag', { photo_ids: [1], rating: 3 }] as const;
  const read = ['list_collections', {}] as const;

  it.each([
    [
      'a refusal from a write as failed',
      write,
      { id: '1', error: 'Photo not found', effect: 'none' },
      {
        isError: true,
        outcome: 'failed',
        error: 'Photo not found',
      },
    ],
    [
      'an unmarked error from a write as unknown',
      write,
      { id: '1', error: 'Lightroom threw', effect: 'unknown' },
      {
        isError: true,
        outcome: 'unknown',
        error: 'Lightroom threw',
      },
    ],
    [
      'any error from a read as failed',
      read,
      { id: '1', error: 'Lightroom threw', effect: 'unknown' },
      {
        isError: true,
        outcome: 'failed',
        error: 'Lightroom threw',
      },
    ],
    [
      'a handler result without lists as done',
      read,
      { id: '1', result: { data: { collections: [] } } },
      {
        isError: false,
        outcome: 'done',
        data: { collections: [] },
      },
    ],
  ] as const)('reports %s', async (_name, [name, args], reply, envelope) => {
    expect(await outcomeOf(name, args, reply as PluginResponse)).toEqual(envelope);
  });

  it('reports a write timeout as unknown and a read timeout as failed', async () => {
    expect(await outcomeOf(...write, new PluginTimeoutError(30_000, Promise.resolve()))).toEqual({
      isError: true,
      outcome: 'unknown',
      error:
        'Lightroom did not answer within 30s, so the result of set_rating_and_flag is unknown: it may have been applied' +
        ' or may still be running. Read the current state before retrying.',
    });
    expect(await outcomeOf(...read, new PluginTimeoutError(30_000, Promise.resolve()))).toEqual({
      isError: true,
      outcome: 'failed',
      error: 'Plugin response timeout (30s)',
    });
  });

  it('reports a request that never left the server as failed', async () => {
    expect(
      (await outcomeOf(...write, new PluginNotSentError('Failed to send request to plugin (socket dropped)'))).outcome,
    ).toBe('failed');
  });
});

const LONG_TOOLS = [
  'apply_auto_adjustments',
  'apply_denoise',
  'apply_develop_preset',
  'apply_guided_upright',
  'assess_focus',
  'combine_mask',
  'copy_develop_settings',
  'create_mask',
  'create_mask_batch',
  'create_range_mask',
  'create_spot',
  'create_virtual_copies',
  'enhance_photo',
  'export_photo_metadata',
  'export_photos',
  'get_photo_detail',
  'get_subject_box',
  'import_photos',
  'match_photo_style',
  'remove_distracting_people',
  'remove_photos_from_catalog',
  'render_photo',
  'reset_develop_adjustments',
  'rotate_photos',
  'set_develop_settings_batch',
  'set_lens_blur',
  'set_process_version',
  'set_profile',
  'set_reflection_removal',
  'set_treatment',
  'update_ai_settings',
];

describe('time budget', () => {
  it('long_tools_get_the_long_budget: exactly these tools are long, and each duration has its budget', async () => {
    expect(
      TOOL_CONTRACTS.filter((contract) => contract.duration === 'long')
        .map((contract) => contract.name)
        .sort(),
    ).toEqual(LONG_TOOLS);
    vi.useFakeTimers();
    try {
      const budgets: [string, number | undefined][] = [];
      const handler = createCallToolHandler({
        admitted: () => 0,
        dispatcher: {
          call: async (action, _params, budget) => {
            budgets.push([action, budget]);
            return { id: '1', result: { data: {} } };
          },
        },
      });
      await handler('export_photos', { photo_ids: [1], destination: '/tmp/out' });
      await handler('get_subject_box', { photo_ids: [1] });
      await handler('list_collections', {});
      expect(budgets).toEqual([
        ['write_exports', 300_000],
        ['get_subject_box', 300_000],
        ['list_collections', 30_000],
      ]);
    } finally {
      vi.useRealTimers();
    }
  });

  it.each([
    ['set_develop_settings', 'read_settings_by_input', { photo_ids: [914], settings: { GlowStyle: 2 } }],
    ['set_crop', 'plan_crop', { photo_ids: [914], aspect: { width: 1, height: 1 } }],
  ])('hands the write of %s the budget left after its pre-read', async (tool, preRead, args) => {
    vi.useFakeTimers();
    try {
      const budgets: [string, number | undefined][] = [];
      const handler = makeHandler({
        call: async (action, _params, budget) => {
          budgets.push([action, budget]);
          if (action !== preRead) return { id: '2', result: { data: { photo_id: '914' } } };
          vi.advanceTimersByTime(5_000);
          if (action === 'plan_crop') {
            return {
              id: '1',
              result: {
                data: {
                  photo_id: '914',
                  settings: { CropLeft: 0.1, CropTop: 0.1, CropRight: 0.9, CropBottom: 0.9, CropAngle: 0 },
                  rectangle: {},
                  angle: 0,
                  size: {},
                },
              },
            };
          }
          return { id: '1', result: { data: { rows: [{ photo_id: '914', settings: { Glow: 60 } }] } } };
        },
      });

      expect(envelopeOf(await handler(tool, args)).outcome).toBe('done');
      expect(budgets).toEqual([
        [preRead, 30_000],
        ['write_develop_settings', 25_000],
      ]);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('Develop call queue', () => {
  type Pending = { action: string; budget?: number; resolve: (reply: PluginResponse) => void };
  function gatedDispatcher() {
    const pending: Pending[] = [];
    const call = async (action: string, _params: unknown, budget?: number) =>
      new Promise<PluginResponse>((resolve) => {
        pending.push({ action, budget, resolve });
      });
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
    const settle = async () => {
      for (let i = 0; i < 5; i++) await Promise.resolve();
    };
    return { pending, handler, settle };
  }
  const done = (id: string): PluginResponse => ({ id, result: { data: {} } });
  const develop = (id: number) =>
    ['set_develop_settings', { photo_ids: [id], settings: { Exposure2012: 0.1 } }] as const;
  const queuedKinds = [
    ['a server-run call', develop(2)],
    ['a plug-in call', ['list_spots', { photo_ids: [2] }]],
  ] as const;

  it('holds the Develop turn after a timed-out call until the plug-in has finished it', async () => {
    let finishLate!: () => void;
    const calls: string[] = [];
    const call = async (action: string) => {
      calls.push(action);
      if (calls.length === 1)
        throw new PluginTimeoutError(
          30_000,
          new Promise<void>((resolve) => {
            finishLate = resolve;
          }),
        );
      return { id: '2', result: { data: {} } };
    };
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
    const settle = async () => {
      for (let i = 0; i < 10; i++) await Promise.resolve();
    };

    const first = await handler(...develop(1));
    const second = handler(...develop(2));
    await settle();

    expect(envelopeOf(first).outcome).toBe('unknown');
    expect(calls).toEqual(['write_develop_settings']);
    finishLate();
    await second;
    expect(calls).toEqual(['write_develop_settings', 'write_develop_settings']);
  });

  it("reads a photo's setting names and their values within one Develop turn", async () => {
    const { pending, handler } = gatedDispatcher();
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'settings-file-test-'));
    try {
      const file = handler('get_develop_settings_file', { photo_ids: [1], folder });
      await vi.waitFor(() => expect(pending).toHaveLength(1));
      const other = handler(...develop(2));
      pending[0].resolve({ id: 'n', result: { data: { photos: [{ photo_id: '1', keys: [{ name: 'A' }] }] } } });
      await vi.waitFor(() => expect(pending).toHaveLength(2));
      expect(pending.map((entry) => entry.action)).toEqual(['get_develop_settings', 'get_develop_settings']);
      pending[1].resolve({
        id: 'v',
        result: { data: { photos: [{ photo_id: '1', settings: { A: 1 }, absent: [] }] } },
      });
      expect(envelopeOf(await file).outcome).toBe('done');
      await vi.waitFor(() => expect(pending).toHaveLength(3));
      pending[2].resolve({ id: 'r', error: 'stop' });
      await other;
    } finally {
      fs.rmSync(folder, { recursive: true, force: true });
    }
  });

  it('sends the next Develop call only after the previous one answered, in arrival order', async () => {
    const { pending, handler, settle } = gatedDispatcher();
    const first = handler(...develop(1));
    const second = handler('list_spots', { photo_ids: [2] });
    const third = handler(...develop(3));
    await settle();
    expect(pending.map((entry) => entry.action)).toEqual(['write_develop_settings']);
    pending[0].resolve(done('1'));
    await first;
    await settle();
    expect(pending.map((entry) => entry.action)).toEqual(['write_develop_settings', 'list_spots']);
    pending[1].resolve(done('2'));
    await second;
    await settle();
    expect(pending).toHaveLength(3);
    pending[2].resolve(done('3'));
    expect((await third).isError).toBeUndefined();
  });

  it.each(queuedKinds)(
    'refuses %s queued until after the plug-in stopped being usable, sending nothing',
    async (_kind, queued) => {
      const pending: Pending[] = [];
      let ready = true;
      const call = async (action: string, _params: unknown, budget?: number) =>
        new Promise<PluginResponse>((resolve) => {
          pending.push({ action, budget, resolve });
        });
      const handler = createCallToolHandler({
        admitted: () => (ready ? 0 : { generation: 1, reason: 'plug-in 0.0.1' }),
        dispatcher: { call },
      });
      const settle = async () => {
        for (let i = 0; i < 5; i++) await Promise.resolve();
      };

      const first = handler(...develop(1));
      const second = handler(queued[0], queued[1]);
      await settle();
      ready = false;
      pending[0].resolve(done('1'));
      await first;

      expect(envelopeOf(await second)).toMatchObject({
        outcome: 'failed',
        error: expect.stringContaining('was lost or replaced') as unknown,
      });
      expect(pending).toHaveLength(1);
    },
  );

  it.each([
    ['list_collections', {}, 'list_collections'],
    ['get_catalog_info', {}, 'get_catalog_info'],
    ['set_rating_and_flag', { photo_ids: [2], rating: 3 }, 'set_rating_and_flag'],
    ['get_photo_preview', { photo_ids: [2] }, 'render_preview'],
  ] as const)(
    'runs %s, which touches no develop state, alongside a queued Develop call',
    async (name, args, action) => {
      const { pending, handler, settle } = gatedDispatcher();
      void handler(...develop(1));
      void handler(name, args);
      await settle();
      expect(pending.map((entry) => entry.action).sort()).toEqual([action, 'write_develop_settings'].sort());
    },
  );

  it("sends a read of a photo's develop settings only after the running Develop call answered", async () => {
    const { pending, handler, settle } = gatedDispatcher();
    const reset = handler('reset_develop_adjustments', { photo_ids: [1], confirm: true });
    const read = handler('get_develop_settings', { photo_ids: [1] });
    await settle();
    expect(pending.map((entry) => entry.action)).toEqual(['reset_develop_adjustments']);
    pending[0].resolve(done('1'));
    await reset;
    await settle();
    expect(pending.map((entry) => entry.action)).toEqual(['reset_develop_adjustments', 'get_develop_settings']);
    pending[1].resolve(done('2'));
    expect((await read).isError).toBeUndefined();
  });

  it('keeps a single photo remaining when its Develop turn expires before dispatch', async () => {
    vi.useFakeTimers();
    try {
      const { handler, pending, settle } = gatedDispatcher();
      const held = handler(...develop(2));
      const waiting = handler('render_photo', { photo_ids: [7] });
      await settle();
      await vi.advanceTimersByTimeAsync(300000);
      const result = envelopeOf(await waiting);
      pending[0].resolve(done('1'));
      await held;
      expect(pending).toHaveLength(1);
      expect(result).toMatchObject({ outcome: 'failed', remaining: [7] });
      expect(result.error).toContain('busy');
    } finally {
      vi.useRealTimers();
    }
  });

  it('waits for Denoise to finish before rendering the saved settings', async () => {
    const { pending, handler, settle } = gatedDispatcher();
    const denoise = handler('apply_denoise', { photo_ids: [1], amount: 40 });
    const render = handler('render_photo', { photo_ids: [1] });
    await settle();
    expect(pending.map(({ action }) => action)).toEqual(['apply_denoise']);
    pending[0].resolve(done('1'));
    await denoise;
    await settle();
    expect(pending.map(({ action }) => action)).toEqual(['apply_denoise', 'render_saved']);
    pending[1].resolve({ id: '2', result: { not_found: [1] } });
    expect(envelopeOf(await render).not_found).toEqual([1]);
  });

  it("reads get_photo_detail's frame after an earlier queued Enhance and refuses an over-limit region before any render", async () => {
    const { pending, handler, settle } = gatedDispatcher();
    const actions = () => pending.map((entry) => entry.action);
    const enhance = handler('enhance_photo', { photo_ids: [7], mode: 'super_resolution', on: true });
    const detail = handler('get_photo_detail', {
      photo_ids: [7],
      max_edge: 128,
      regions: [{ x: 0, y: 0, width: 0.2, height: 0.2 }],
    });
    await settle();
    expect(actions()).toEqual(['enhance_photo']);
    pending[0].resolve(done('1'));
    await enhance;
    await settle();
    expect(actions()).toEqual(['enhance_photo', 'read_render_frame']);
    pending[1].resolve({ id: '2', result: { data: { photo_id: '7', width: 1088, height: 816 } } });

    expect(envelopeOf(await detail)).toEqual({
      outcome: 'failed',
      error:
        'region 1 is 218x164 px, over max_edge 128; this photo allows regions up to width 0.1167 and height 0.1556 (full-resolution frame 1088x816); nothing was rendered',
    });
    expect(actions()).toEqual(['enhance_photo', 'read_render_frame']);
  });

  it('holds a Develop write that arrives after get_photo_detail started until the detail call has finished', async () => {
    const { pending, handler, settle } = gatedDispatcher();
    const actions = () => pending.map((entry) => entry.action);
    const detail = handler('get_photo_detail', {
      photo_ids: [1],
      regions: [{ x: 0, y: 0, width: 0.1, height: 0.1 }],
    });
    await settle();
    expect(actions()).toEqual(['read_render_frame']);
    const write = handler(...develop(1));
    await settle();
    expect(actions()).toEqual(['read_render_frame']);
    pending[0].resolve({ id: '1', result: { data: { photo_id: '1', width: 6000, height: 4000 } } });
    await settle();
    await settle();
    expect(actions()).toEqual(['read_render_frame', 'render_saved']);
    pending[1].resolve({ id: '2', result: { not_found: [1] } });
    await detail;
    await settle();
    expect(actions()).toEqual(['read_render_frame', 'render_saved', 'write_develop_settings']);
    pending[2].resolve(done('3'));
    await write;
  });

  it('runs two simultaneous detail calls one after the other, each reading its frame in its own turn', async () => {
    const { pending, handler, settle } = gatedDispatcher();
    const actions = () => pending.map((entry) => entry.action);
    const detail = { photo_ids: [1], regions: [{ x: 0, y: 0, width: 0.1, height: 0.1 }] };
    const first = handler('get_photo_detail', detail);
    const second = handler('get_photo_detail', detail);
    await settle();
    expect(actions()).toEqual(['read_render_frame']);
    pending[0].resolve({ id: '0', result: { data: { photo_id: '1', width: 6000, height: 4000 } } });
    await settle();
    await settle();
    expect(actions()).toEqual(['read_render_frame', 'render_saved']);
    pending[1].resolve({ id: '1', result: { not_found: [1] } });
    await first;
    await settle();
    expect(actions()).toEqual(['read_render_frame', 'render_saved', 'read_render_frame']);
    pending[2].resolve({ id: '2', result: { data: { photo_id: '1', width: 6000, height: 4000 } } });
    await settle();
    await settle();
    expect(actions()).toEqual(['read_render_frame', 'render_saved', 'read_render_frame', 'render_saved']);
    pending[3].resolve({ id: '3', result: { not_found: [1] } });
    await second;
  });

  it("keeps get_photo_detail's Develop turn after its render timed out until the plug-in has finished it", async () => {
    let finishLate!: () => void;
    const calls: string[] = [];
    const call = async (sent: string) => {
      calls.push(sent);
      if (sent === 'render_saved')
        throw new PluginTimeoutError(
          30_000,
          new Promise<void>((resolve) => {
            finishLate = resolve;
          }),
        );
      if (sent === 'read_render_frame')
        return { id: '1', result: { data: { photo_id: '1', width: 6000, height: 4000 } } };
      return { id: '2', result: { data: {} } };
    };
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
    const settle = async () => {
      for (let i = 0; i < 10; i++) await Promise.resolve();
    };

    const first = await handler('get_photo_detail', {
      photo_ids: [1],
      regions: [{ x: 0, y: 0, width: 0.1, height: 0.1 }],
    });
    const next = handler(...develop(2));
    await settle();

    expect(envelopeOf(first).outcome).not.toBe('done');
    expect(calls).toEqual(['read_render_frame', 'render_saved']);
    finishLate();
    await next;
    expect(calls).toEqual(['read_render_frame', 'render_saved', 'write_develop_settings']);
  });

  it('keeps the Develop turn of set_crop after its plan_crop timed out until the plug-in has finished it', async () => {
    let finishLate!: () => void;
    const calls: string[] = [];
    const call = async (sent: string) => {
      calls.push(sent);
      if (sent === 'plan_crop')
        throw new PluginTimeoutError(
          30_000,
          new Promise<void>((resolve) => {
            finishLate = resolve;
          }),
        );
      return { id: '2', result: { data: {} } };
    };
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
    const settle = async () => {
      for (let i = 0; i < 10; i++) await Promise.resolve();
    };

    const first = await handler('set_crop', { photo_ids: [1], aspect: { width: 1, height: 1 } });
    const next = handler(...develop(2));
    await settle();

    expect(envelopeOf(first)).toMatchObject({
      outcome: 'failed',
      error: expect.stringContaining('nothing was written') as unknown,
    });
    expect(calls).toEqual(['plan_crop']);
    finishLate();
    await next;
    expect(calls).toEqual(['plan_crop', 'write_develop_settings']);
  });

  it.each(queuedKinds)(
    'gives up on %s without sending anything when its turn does not come within the budget',
    async (_kind, queued) => {
      vi.useFakeTimers();
      try {
        const { pending, handler, settle } = gatedDispatcher();
        void handler(...develop(1));
        const waiting = handler(queued[0], queued[1]);
        await settle();
        vi.advanceTimersByTime(30_000);
        const result = await waiting;
        expect(result.isError).toBe(true);
        expect(envelopeOf(result)).toMatchObject({
          outcome: 'failed',
          error: expect.stringContaining('busy with set_develop_settings') as unknown,
        });
        expect(pending).toHaveLength(1);
      } finally {
        vi.useRealTimers();
      }
    },
  );

  it('gives up without sending anything when the turn comes with under a second of the budget left', async () => {
    vi.useFakeTimers();
    try {
      const sent: string[] = [];
      const dispatcher = new Dispatcher({
        send: (line) => {
          sent.push(line);
          return true;
        },
        getToken: () => 'token',
        connectionGeneration: () => 0,
      });
      const handler = createCallToolHandler({ admitted: () => 0, dispatcher });
      const first = handler(...develop(1));
      const waiting = handler(...develop(2));
      for (let i = 0; i < 5; i++) await Promise.resolve();
      vi.advanceTimersByTime(29_500);
      dispatcher.handleResponseLine(JSON.stringify(done((JSON.parse(sent[0]) as { id: string }).id)));
      await first;
      const result = await waiting;
      expect(envelopeOf(result)).toMatchObject({
        outcome: 'failed',
        error: expect.stringContaining(
          'Only 500 ms of the time budget were left, so write_develop_settings was not sent',
        ) as unknown,
      });
      expect(sent).toHaveLength(1);
    } finally {
      vi.useRealTimers();
    }
  });

  it('names the timed-out call still finishing when the next call gives up waiting for it', async () => {
    vi.useFakeTimers();
    try {
      const calls: string[] = [];
      const call = async (action: string) => {
        calls.push(action);
        throw new PluginTimeoutError(30_000, new Promise<void>(() => {}));
      };
      const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
      await handler(...develop(1));
      const waiting = handler(...develop(2));
      for (let i = 0; i < 10; i++) await Promise.resolve();
      vi.advanceTimersByTime(30_000);
      expect(envelopeOf(await waiting)).toMatchObject({
        outcome: 'failed',
        error: expect.stringContaining(
          'busy with set_develop_settings, still finishing in Lightroom after it timed out',
        ) as unknown,
      });
      expect(calls).toEqual(['write_develop_settings']);
    } finally {
      vi.useRealTimers();
    }
  });

  it('gives up without sending anything when the client aborts while waiting', async () => {
    const { pending, handler, settle } = gatedDispatcher();
    void handler(...develop(1));
    const controller = new AbortController();
    const waiting = handler(
      'set_develop_settings',
      { photo_ids: [2], settings: { Exposure2012: 0.2 } },
      { signal: controller.signal },
    );
    await settle();
    controller.abort();
    expect(envelopeOf(await waiting)).toMatchObject({
      outcome: 'failed',
      error: expect.stringContaining('cancelled') as unknown,
    });
    expect(pending).toHaveLength(1);
  });

  it('logs_queue_wait_and_tool_time: each call logs its wait for the Develop turn and its whole time', async () => {
    vi.useFakeTimers();
    const logs: string[] = [];
    logTimingTo((line) => logs.push(line));
    try {
      const { pending, handler, settle } = gatedDispatcher();
      const first = handler(...develop(1));
      const second = handler(...develop(2));
      await settle();
      vi.advanceTimersByTime(10_000);
      pending[0].resolve(done('1'));
      await first;
      await settle();
      vi.advanceTimersByTime(250);
      pending[1].resolve(done('2'));
      await second;
      expect(logs.map((line) => line.replace(/call=\d+ /, ''))).toEqual([
        '[timing] tool=set_develop_settings phase=queue_wait ms=0',
        '[timing] tool=set_develop_settings phase=tool ms=10000',
        '[timing] tool=set_develop_settings phase=queue_wait ms=10000',
        '[timing] tool=set_develop_settings phase=tool ms=10250',
      ]);
    } finally {
      vi.useRealTimers();
      logTimingTo(null);
      vi.restoreAllMocks();
    }
  });

  it('logs_one_call_id_per_invocation: overlapping calls join their plug-in requests by call id', async () => {
    const logs: string[] = [];
    logTimingTo((line) => logs.push(line));
    try {
      const frames: { id: string }[] = [];
      const dispatcher = new Dispatcher({
        send: (line) => {
          frames.push(JSON.parse(line) as { id: string });
          return true;
        },
        getToken: () => 't',
        connectionGeneration: () => 0,
      });
      const handler = createCallToolHandler({ admitted: () => 0, dispatcher });
      const first = handler('list_collections', {});
      const second = handler('get_catalog_info', {});
      for (let i = 0; i < 20; i++) await Promise.resolve();
      dispatcher.handleResponseLine(JSON.stringify({ id: frames[1].id, result: { data: {} } }));
      await second;
      dispatcher.handleResponseLine(JSON.stringify({ id: frames[0].id, result: { data: {} } }));
      await first;
      const callOf = (part: string) => logs.find((line) => line.includes(part))?.match(/^\[timing\] call=(\d+) /)?.[1];
      expect(callOf('tool=list_collections phase=tool')).toBeDefined();
      expect(callOf(`id=${frames[0].id} action=list_collections`)).toBe(callOf('tool=list_collections phase=tool'));
      expect(callOf(`id=${frames[1].id} action=get_catalog_info`)).toBe(callOf('tool=get_catalog_info phase=tool'));
      expect(callOf('tool=list_collections phase=tool')).not.toBe(callOf('tool=get_catalog_info phase=tool'));
    } finally {
      logTimingTo(null);
    }
  });

  it('hands the plug-in the budget left after the wait', async () => {
    vi.useFakeTimers();
    try {
      const { pending, handler, settle } = gatedDispatcher();
      const first = handler(...develop(1));
      void handler(...develop(2));
      await settle();
      vi.advanceTimersByTime(10_000);
      pending[0].resolve(done('1'));
      await first;
      await settle();
      expect(pending[1].budget).toBe(20_000);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('export_photos admission', () => {
  type Sent = { action: string; params: Record<string, unknown>; resolve: (reply: PluginResponse) => void };
  function lightroom() {
    const sent: Sent[] = [];
    const call = async (action: string, params: unknown) =>
      new Promise<PluginResponse>((resolve) => {
        sent.push({ action, params: params as Record<string, unknown>, resolve });
      });
    const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
    const settle = async () => {
      for (let i = 0; i < 20; i++) await Promise.resolve();
    };
    const actions = () => sent.map(({ action }) => action);
    return { sent, handler, settle, actions };
  }
  const RUNNING = 'export_photos is already running; wait for it to finish, then call again';
  const refused = (id: string): PluginResponse => ({ id, error: RUNNING, effect: 'none' });
  const sdr = { photo_ids: [1], destination: '/out' };
  const hdr = { photo_ids: [1, 2], destination: '/out', format: 'avif', settings: { enableHDRDisplay: true } };
  const reset = ['reset_develop_adjustments', { photo_ids: [9], confirm: true }] as const;

  it('sdr_export_skips_the_develop_queue: is refused at once while a Develop call holds the queue and the lock', async () => {
    const { sent, handler, settle, actions } = lightroom();
    void handler(...reset);
    await settle();
    const exporting = handler('export_photos', sdr);
    await settle();
    expect(actions()).toEqual(['reset_develop_adjustments', 'write_exports']);
    expect(sent[1].params).toEqual(sdr);
    sent[1].resolve(refused('2'));
    expect(envelopeOf(await exporting)).toEqual({ outcome: 'failed', error: RUNNING });
  });

  it('hdr_export_waits_for_its_mode_read: reads HDREditMode behind the Develop call, then exports with the modes', async () => {
    const { sent, handler, settle, actions } = lightroom();
    void handler(...reset);
    await settle();
    const exporting = handler('export_photos', hdr);
    await settle();
    expect(actions()).toEqual(['reset_develop_adjustments', 'write_exports']);
    sent[1].resolve({ id: '2', result: { data: { needs_hdr_modes: true } } });
    await settle();
    expect(actions()).toEqual(['reset_develop_adjustments', 'write_exports']);

    sent[0].resolve({ id: '1', result: { data: {} } });
    await settle();
    expect(actions()).toEqual(['reset_develop_adjustments', 'write_exports', 'read_settings_by_input']);
    expect(sent[2].params).toEqual({ photo_ids: [1, 2], keys: [['HDREditMode'], ['HDREditMode']] });
    const rows = [
      { photo_id: '1', settings: { HDREditMode: 1 } },
      { photo_id: '2', settings: {} },
    ];
    sent[2].resolve({ id: '3', result: { data: { rows } } });
    await settle();
    expect(actions()).toEqual([
      'reset_develop_adjustments',
      'write_exports',
      'read_settings_by_input',
      'write_exports',
    ]);
    expect(sent[3].params).toEqual({ ...hdr, hdr_modes: rows });
    const files = [{ photo_id: '1', path: '/out/a.avif' }];
    const failed = [{ photo_id: '2', reason: 'HDR output needs an HDR edit, and this photo has no HDREditMode' }];
    sent[3].resolve({ id: '4', result: { data: { files }, failed } });
    expect(envelopeOf(await exporting)).toMatchObject({ outcome: 'partial', data: { files }, failed });
  });

  it.each([
    ['without HDR output', sdr, false],
    ['with HDR output', hdr, false],
    ['with HDR output, the first export ending before the refusal arrives', hdr, true],
  ] as const)(
    'overlapping_exports_are_refused_at_once: %s, the second is not queued and reads no modes',
    async (_what, args, firstEnds) => {
      const { sent, handler, settle, actions } = lightroom();
      const first = handler('export_photos', sdr);
      await settle();
      const second = handler('export_photos', args);
      await settle();
      expect(actions()).toEqual(['write_exports', 'write_exports']);
      if (firstEnds) {
        sent[0].resolve({ id: '1', result: { data: { files: [{ photo_id: '1', path: '/out/a.jpg' }] } } });
        await first;
      }
      sent[1].resolve(refused('2'));
      expect(envelopeOf(await second)).toEqual({ outcome: 'failed', error: RUNNING });
      await settle();
      expect(actions()).toEqual(['write_exports', 'write_exports']);
    },
  );
});

describe("plug-in actions that touch a photo's develop state", () => {
  const { accessOf, defines } = developAccessByHandler(
    path.resolve(process.cwd(), '..', 'plugin', 'LightroomAgent.lrplugin'),
  );

  it('are found through the helper modules a handler reads with, and catalog work is not', () => {
    expect([...accessOf('develop/HandlerCrop.read')]).toEqual(['reads']);
    expect([...accessOf('masks/HandlerMasks.listMasks')]).toEqual(['reads']);
    expect([...accessOf('develop/HandlerDevelop.resetDevelopAdjustments')]).toContain('session');
    expect([...accessOf('develop/HandlerTreatment.set')]).toContain('writes');
    expect([...accessOf('catalog/HandlerUndo.undoLastStep')]).toEqual(['writes']);
    expect([...accessOf('catalog/HandlerVirtualCopies.create')]).toContain('writes');
    expect([...accessOf('develop/HandlerRotate.rotate')]).toContain('writes');
    expect([...accessOf('spots/HandlerSpots.update')]).toContain('writes');
    expect([...accessOf('catalog/HandlerOrganization.setRatingAndFlag')]).toEqual([]);
    expect([...accessOf('catalog/HandlerCollections.listCollections')]).toEqual([]);
    expect([...accessOf('export/HandlerPreview.renderPreview')]).toEqual([]);
  });

  it('resolve every dispatched handler to a function the scan has read', () => {
    expect(defines('develop/HandlerDevelop.noSuchHandler')).toBe(false);
    expect(DISPATCHED_ACTIONS.filter((action) => !defines(action.plugin)).map((action) => action.plugin)).toEqual([]);
  });

  it('scans_follow_the_loader_into_subfolders: finds Develop reached through the loader and a misplaced SDK write', () => {
    const plugin = fs.mkdtempSync(path.join(os.tmpdir(), 'lua-reach-'));
    try {
      const write = (file: string, lines: string[]) => {
        fs.mkdirSync(path.dirname(path.join(plugin, file)), { recursive: true });
        fs.writeFileSync(path.join(plugin, file), `${lines.join('\n')}\n`);
      };
      write('develop/DevelopSession.lua', [
        'local DevelopSession = {}',
        'function DevelopSession.run(work) return work() end',
        'return DevelopSession',
      ]);
      write('develop/HandlerReset.lua', [
        'local PluginLoader = require "PluginLoader"',
        'local DevelopSession = PluginLoader.load "develop/DevelopSession"',
        'local HandlerReset = {}',
        'function HandlerReset.reset() return DevelopSession.run(function() end) end',
        'return HandlerReset',
      ]);
      write('catalog/PhotoNotes.lua', [
        'local PhotoNotes = {}',
        'function PhotoNotes.note(photo) photo:applyDevelopSettings({}) end',
        'return PhotoNotes',
      ]);
      write('catalog/HandlerNotes.lua', [
        'local PluginLoader = require "PluginLoader"',
        'local PhotoNotes = PluginLoader.load("catalog/PhotoNotes")',
        'local HandlerNotes = {}',
        'function HandlerNotes.note(args) PhotoNotes.note(args.photo) end',
        'return HandlerNotes',
      ]);

      const scan = developAccessByHandler(plugin);

      expect(scan.defines('develop/HandlerReset.reset')).toBe(true);
      expect([...scan.accessOf('develop/HandlerReset.reset')]).toEqual(['session']);
      expect([...scan.accessOf('catalog/HandlerNotes.note')]).toEqual(['writes']);
    } finally {
      fs.rmSync(plugin, { recursive: true, force: true });
    }
  });

  it('run in the Develop queue: every action whose handler reads, writes or opens Develop is marked', () => {
    const unmarked = DISPATCHED_ACTIONS.filter(
      (action) => accessOf(action.plugin).size > 0 && action.develop === undefined,
    ).map((action) => `${action.name} (${[...accessOf(action.plugin)].join(', ')})`);
    expect(unmarked).toEqual([]);
  });

  it('are marked reads only where the handler reads develop state', () => {
    const idle = DISPATCHED_ACTIONS.filter(
      (action) => action.develop === 'reads' && !accessOf(action.plugin).has('reads'),
    );
    expect(idle.map((action) => action.name)).toEqual([]);
  });
});

describe('get_subject_box', () => {
  it.each([
    [
      'a box',
      {
        photo_id: '156874',
        box: { x: 0.5861, y: 0.2699, width: 0.3385, height: 0.2458 },
      },
    ],
    ['an absence decided before the export', { photo_id: '156874', absent: 'no_subject', detail: 'no Subject mask' }],
    [
      'an absence after the export',
      {
        photo_id: '156874',
        absent: 'digest_not_in_sidecar',
        detail: 'no block',
      },
    ],
  ])('passes %s through unchanged', async (_what, data) => {
    const calls: [string, unknown][] = [];
    const result = await makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        return { id: '1', result: { data } };
      },
    })('get_subject_box', { photo_ids: ['156874'] });
    expect(calls).toEqual([['get_subject_box', { photo_ids: ['156874'] }]]);
    expect(envelopeOf(result)).toEqual({ outcome: 'done', data });
  });
});

describe('set_develop_settings precision', () => {
  it('writes a value finer than Lightroom keeps rounded to its precision and says so', async () => {
    const calls: [string, unknown][] = [];
    const result = await makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        return { id: '1', result: { data: { photo_id: '914' } } };
      },
    })('set_develop_settings', {
      photo_ids: [914],
      settings: { Exposure2012: 0.333333, Contrast2012: 10.4, SharpenRadius: 1.25, Texture: 6 },
    });
    expect(calls).toEqual([
      [
        'write_develop_settings',
        {
          photo_id: 914,
          settings: { Exposure2012: 0.33, Contrast2012: 10, SharpenRadius: 1.3, Texture: 6 },
        },
      ],
    ]);
    expect(envelopeOf(result)).toEqual({
      outcome: 'done',
      data: { photo_id: '914' },
      warnings: [
        'Rounded to the precision Lightroom keeps: Exposure2012 0.333333 -> 0.33, Contrast2012 10.4 -> 10, SharpenRadius 1.25 -> 1.3',
      ],
    });
  });

  it('writes values already at their precision unchanged and without a warning', async () => {
    const calls: unknown[] = [];
    const result = await makeHandler({
      call: async (_action, params) => {
        calls.push(params);
        return { id: '1', result: { data: { photo_id: '914' } } };
      },
    })('set_develop_settings', {
      photo_ids: [914],
      settings: { Exposure2012: -1.25, WhiteBalance: 'Auto', CropAngle: 1.25 },
    });
    expect(calls).toEqual([
      { photo_id: 914, settings: { Exposure2012: -1.25, WhiteBalance: 'Auto', CropAngle: 1.25 } },
    ]);
    expect(envelopeOf(result).warnings).toBeUndefined();
  });
});

describe('create_develop_preset precision', () => {
  const created = { id: '1', result: { data: { name: 'look v1', visible_in_develop: false } } };

  it('create_develop_preset_rounds_values: sends values rounded to their precision and says so', async () => {
    const calls: [string, unknown][] = [];
    const result = await makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        return created;
      },
    })('create_develop_preset', {
      preset_name: 'look v1',
      values: { Exposure2012: 0.333333, Contrast2012: 10, Temperature: 5500.04, Tint: 10 },
    });
    expect(calls).toEqual([
      [
        'write_develop_preset',
        { preset_name: 'look v1', values: { Exposure2012: 0.33, Contrast2012: 10, Temperature: 5500, Tint: 10 } },
      ],
    ]);
    expect(envelopeOf(result)).toEqual({
      outcome: 'done',
      data: { name: 'look v1', visible_in_develop: false },
      warnings: [
        'Rounded to the precision Lightroom keeps: Exposure2012 0.333333 -> 0.33, Temperature 5500.04 -> 5500',
      ],
    });
  });

  it('sends a source photo and keys to the plug-in as given', async () => {
    const calls: unknown[] = [];
    const args = { photo_ids: [914], preset_name: 'look v1', settings: ['Exposure2012'] };
    const result = await makeHandler({
      call: async (_action, params) => {
        calls.push(params);
        return created;
      },
    })('create_develop_preset', args);
    expect(calls).toEqual([args]);
    expect(envelopeOf(result)).toEqual({ outcome: 'done', data: { name: 'look v1', visible_in_develop: false } });
  });
});

type StoredPhoto = Record<string, unknown> | 'unread' | 'remaining';

function storedRead(stored: Record<string, StoredPhoto>, action: string, params: unknown): PluginResponse | undefined {
  const { photo_ids: inputs, keys } = params as { photo_ids: (string | number)[]; keys: string[][] };
  const idOf = (input: string | number) => /^\/(\d+)\.arw$/.exec(String(input))?.[1] ?? String(input);
  const valuesOf = (index: number, photo: Record<string, unknown>) =>
    Object.fromEntries(keys[index].flatMap((key) => (key in photo ? [[key, photo[key]]] : [])));
  if (action === 'read_settings_by_input') {
    return {
      id: 'r',
      result: {
        data: {
          rows: inputs.map((input, index) => {
            const id = idOf(input);
            const photo = stored[id];
            if (photo === undefined) return { not_found: true };
            if (photo === 'remaining') return { remaining: true };
            if (photo === 'unread')
              return { photo_id: id, failed: `Lightroom returned no saved settings for photo ${id}` };
            return { photo_id: id, settings: valuesOf(index, photo) };
          }),
        },
      },
    };
  }
  return undefined;
}

describe('set_develop_settings rules on stored values', () => {
  function photoWith(stored: Record<string, unknown>) {
    const calls: [string, unknown][] = [];
    const handler = makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        return storedRead({ 914: stored }, action, params) ?? { id: '1', result: { data: { photo_id: '914' } } };
      },
    });
    return {
      calls,
      write: (settings: Record<string, unknown>) => handler('set_develop_settings', { photo_ids: [914], settings }),
    };
  }

  it('hdr_keys_are_sent_unrounded: forwards in-range HDR and SDR values as given, with no rounding warning', async () => {
    const settings = { HDRMaxValue: 2.345, SDRBrightness: 12.4, SDRBlend: -0.5, Exposure2012: 0.333333 };
    const { calls, write } = photoWith({});
    const result = await write(settings);
    expect(calls).toEqual([
      [
        'write_develop_settings',
        { photo_id: 914, settings: { HDRMaxValue: 2.345, SDRBrightness: 12.4, SDRBlend: -0.5, Exposure2012: 0.33 } },
      ],
    ]);
    expect(envelopeOf(result).warnings).toEqual([
      'Rounded to the precision Lightroom keeps: Exposure2012 0.333333 -> 0.33',
    ]);
  });

  it('answers a write the plug-in refused with nothing written failed, with no data', async () => {
    const busy = 'The catalog stayed busy with another write for 10 s, so Lightroom did not run Set Develop Settings';
    const result = await makeHandler({
      call: async () => ({ id: '1', error: busy, effect: 'none' }),
    })('set_develop_settings', { photo_ids: [914], settings: { Exposure2012: 0.5 } });

    expect(envelopeOf(result)).toEqual({ outcome: 'failed', error: busy });
  });

  it('answers an input that is not in the catalog not_found, reading it and writing nothing', async () => {
    const calls: string[] = [];
    const result = await makeHandler({
      call: async (action, params) => {
        calls.push(action);
        return storedRead({}, action, params) ?? { id: '1', result: { data: {} } };
      },
    })('set_develop_settings', { photo_ids: [404], settings: { GlowStyle: 2 } });
    expect(envelopeOf(result)).toMatchObject({ not_found: [404] });
    expect(calls).toHaveLength(1);
  });

  it.each<[string, StoredPhoto, Record<string, unknown>]>([
    ['not read within the time budget is remaining', 'remaining', { remaining: ['/914.arw'] }],
    [
      'whose read returned nothing is failed under the id it was read as',
      'unread',
      {
        failed: [
          {
            photo_id: '914',
            reason:
              'its stored settings were not read: Lightroom returned no saved settings for photo 914; nothing was written',
          },
        ],
      },
    ],
  ])('answers an input whose stored settings were %s, writing nothing', async (_what, stored, parts) => {
    const calls: string[] = [];
    const result = await makeHandler({
      call: async (action, params) => {
        calls.push(action);
        return storedRead({ 914: stored }, action, params) ?? { id: '1', result: { data: {} } };
      },
    })('set_develop_settings', { photo_ids: ['/914.arw'], settings: { GlowStyle: 2 } });
    expect(envelopeOf(result)).toMatchObject(parts);
    expect(calls).toEqual(['read_settings_by_input']);
  });

  it('refuses a Glow style while the photo has no Glow, reading the stored amount first', async () => {
    const { calls, write } = photoWith({ Glow: 0 });
    const result = await write({ GlowStyle: 2 });
    expect(envelopeOf(result)).toEqual({
      outcome: 'failed',
      error: expect.stringContaining('GlowStyle needs Glow above 0') as unknown,
    });
    expect(calls).toEqual([['read_settings_by_input', { photo_ids: [914], keys: [['Glow']] }]]);
  });

  it('writes a Glow style when the stored amount or the same write gives Glow', async () => {
    const stored = photoWith({ Glow: 60 });
    expect(envelopeOf(await stored.write({ GlowStyle: 2 })).outcome).toBe('done');
    expect(stored.calls.map(([action]) => action)).toEqual(['read_settings_by_input', 'write_develop_settings']);
    const same = photoWith({ Glow: 0 });
    expect(envelopeOf(await same.write({ Glow: 40, GlowStyle: 3, GlowDirection: 90 })).outcome).toBe('done');
    expect(same.calls.map(([action]) => action)).toEqual(['write_develop_settings']);
  });

  it('refuses a Glow direction unless the style is directional', async () => {
    const { calls, write } = photoWith({ Glow: 60, GlowStyle: 1 });
    expect(envelopeOf(await write({ GlowDirection: 90 })).error).toContain(
      'GlowDirection needs GlowStyle 3 (motion) or 4 (streak)',
    );
    expect(calls.map(([action]) => action)).toEqual(['read_settings_by_input']);
  });

  it.each([[[0, 0, 128, 140, 96, 90, 255, 255]], [[10, 0, 255, 255]], [[0, 0, 250, 255]]])(
    'refuses the point curve %j, which does not start at 0, end at 255 and increase, before anything is sent',
    async (curve) => {
      const { calls, write } = photoWith({});
      expect(envelopeOf(await write({ ToneCurvePV2012: curve }))).toEqual({
        outcome: 'failed',
        error: expect.stringContaining(
          'a ToneCurvePV2012 curve must start at input 0, end at input 255 and have strictly increasing inputs',
        ) as unknown,
      });
      expect(calls).toEqual([]);
    },
  );

  it('refuses a Defringe hue pair closer than 10, against the stored endpoint when only one is written', async () => {
    const { calls, write } = photoWith({ DefringePurpleHueLo: 30, DefringePurpleHueHi: 60 });
    expect(envelopeOf(await write({ DefringePurpleHueLo: 55 })).error).toContain(
      'DefringePurpleHueHi must be at least 10 above DefringePurpleHueLo',
    );
    expect(envelopeOf(await write({ DefringePurpleHueLo: 50 })).outcome).toBe('done');
    expect(envelopeOf(await write({ DefringeGreenHueLo: 45, DefringeGreenHueHi: 50 })).error).toContain(
      'DefringeGreenHueHi must be at least 10 above DefringeGreenHueLo',
    );
    expect(calls.filter(([action]) => action === 'write_develop_settings')).toHaveLength(1);
  });

  it('refuses a B&W mix on a color photo and writes it once the photo is black and white', async () => {
    const color = photoWith({ ConvertToGrayscale: false });
    const refusal = envelopeOf(await color.write({ GrayMixerRed: -40 })).error;
    expect(refusal).toContain('GrayMixer keys need ConvertToGrayscale true');
    expect(refusal).toContain('set_treatment black_and_white first');
    expect(color.calls).toEqual([['read_settings_by_input', { photo_ids: [914], keys: [['ConvertToGrayscale']] }]]);
    const grey = photoWith({ ConvertToGrayscale: true });
    expect(envelopeOf(await grey.write({ GrayMixerRed: -40, GrayMixerBlue: 20 })).outcome).toBe('done');
    expect(grey.calls.map(([action]) => action)).toEqual(['read_settings_by_input', 'write_develop_settings']);
  });

  it('checks crop edges against the stored opposite edge', async () => {
    const { write } = photoWith({ CropLeft: 0.1, CropRight: 0.5 });
    expect(envelopeOf(await write({ CropLeft: 0.6 })).error).toContain('CropLeft must be less than CropRight');
    expect(envelopeOf(await write({ CropLeft: 0.6, CropRight: 0.9 })).outcome).toBe('done');
  });

  it('publishes every rule in the tool description', () => {
    const tool = TOOL_CONTRACTS.find((contract) => contract.name === 'set_develop_settings');
    for (const text of [
      'GlowStyle needs Glow above 0',
      'GlowDirection needs GlowStyle 3 (motion) or 4 (streak)',
      'DefringePurpleHueHi must be at least 10 above DefringePurpleHueLo',
      'CropLeft must be less than CropRight',
      'GrayMixer keys need ConvertToGrayscale true',
      'set_treatment black_and_white first',
    ]) {
      expect(tool?.description).toContain(text);
    }
  });
});

describe('a read before the write that does not come back', () => {
  const lost = (action: string, failure: () => PluginResponse) =>
    makeHandler({
      call: async (called) => {
        if (called === action) return failure();
        throw new Error(`${called} must not be sent`);
      },
    });

  it.each([
    [
      'times out',
      () => {
        throw new PluginTimeoutError(30_000, Promise.resolve());
      },
    ],
    ['answers an error', () => ({ id: '1', error: 'Lightroom is busy', effect: 'unknown' as const })],
  ])('answers failed, nothing written, when the pre-read %s', async (_case, failure) => {
    const develop = lost('read_settings_by_input', failure);
    const crop = lost('plan_crop', failure);

    for (const result of [
      await develop('set_develop_settings', { photo_ids: [914], settings: { GlowStyle: 2 } }),
      await crop('set_crop', { photo_ids: [914], aspect: { width: 1, height: 1 } }),
    ]) {
      expect(envelopeOf(result)).toMatchObject({
        outcome: 'failed',
        error: expect.stringContaining('nothing was written') as unknown,
      });
    }
  });
});

describe('set_develop_settings_batch', () => {
  function batchWith(stored: Record<string, StoredPhoto>, write?: () => never) {
    const calls: [string, unknown][] = [];
    const handler = makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        const read = storedRead(stored, action, params);
        if (read) return read;
        if (write) write();
        return { id: '1', result: { data: { results: [{ photo_id: '1', settings: {} }] } } };
      },
    });
    return { calls, run: (photos: unknown[]) => handler('set_develop_settings_batch', { photos }) };
  }

  it('writes each photo its own rounded settings in one plug-in call, naming the photo in each rounding warning', async () => {
    const { calls, run } = batchWith({});
    const result = await run([
      { photo_id: 1, settings: { Exposure2012: 0.333333 } },
      { photo_id: 2, settings: { Temperature: 5200 } },
    ]);
    expect(calls).toEqual([
      [
        'write_develop_settings_batch',
        {
          photos: [
            { photo_id: 1, settings: { Exposure2012: 0.33 } },
            { photo_id: 2, settings: { Temperature: 5200 } },
          ],
        },
      ],
    ]);
    expect(envelopeOf(result).warnings).toEqual([
      'Rounded to the precision Lightroom keeps on photo 1: Exposure2012 0.333333 -> 0.33',
    ]);
  });

  it('batch_hdr_keys_are_sent_unrounded: forwards in-range HDR and SDR values as given', async () => {
    const { calls, run } = batchWith({});
    const result = await run([{ photo_id: 1, settings: { HDRMaxValue: 4.567, SDRContrast: 33.3 } }]);
    expect(calls).toEqual([
      [
        'write_develop_settings_batch',
        { photos: [{ photo_id: 1, settings: { HDRMaxValue: 4.567, SDRContrast: 33.3 } }] },
      ],
    ]);
    expect(envelopeOf(result).warnings).toBeUndefined();
  });

  it('asks for the companions of each input independently', async () => {
    const { calls, run } = batchWith({ 1: { Glow: 20 }, 2: { ConvertToGrayscale: true } });
    await run([
      { photo_id: 1, settings: { GlowStyle: 2 } },
      { photo_id: 2, settings: { GrayMixerRed: 10 } },
    ]);
    expect(calls[0]).toEqual([
      'read_settings_by_input',
      { photo_ids: [1, 2], keys: [['Glow'], ['ConvertToGrayscale']] },
    ]);
  });

  it('sends a photo refused on a rule against its stored values marked refused, so the plug-in still resolves every input', async () => {
    const { calls, run } = batchWith({ 1: { Glow: 0 }, 2: { Glow: 60 } });
    await run([
      { photo_id: 1, settings: { GlowStyle: 2 } },
      { photo_id: 2, settings: { GlowStyle: 2 } },
    ]);
    expect(calls[0]).toEqual(['read_settings_by_input', { photo_ids: [1, 2], keys: [['Glow'], ['Glow']] }]);
    expect(calls[1]).toEqual([
      'write_develop_settings_batch',
      {
        photos: [
          {
            photo_id: 1,
            refused: expect.stringContaining('Refused before writing: GlowStyle needs Glow above 0') as unknown,
          },
          { photo_id: 2, settings: { GlowStyle: 2 } },
        ],
      },
    ]);
  });

  it('refuses a photo listed twice by the same identifier before sending anything', async () => {
    const { calls, run } = batchWith({});
    const result = await run([
      { photo_id: 1, settings: { Exposure2012: 1 } },
      { photo_id: 1, settings: { Exposure2012: 2 } },
    ]);
    expect(envelopeOf(result).outcome).toBe('failed');
    expect(calls).toEqual([]);
  });

  it.each<[string, () => never, string, Record<string, unknown>]>([
    [
      'lost after it was sent',
      () => {
        throw new Error('Plugin request timed out after 60000 ms');
      },
      'unknown',
      {
        failed: [{ photo_id: '1', reason: expect.stringContaining('Refused before writing') as unknown }],
        unknown: [
          {
            photo_id: '2',
            reason: 'the write was sent and its reply was lost (Plugin request timed out after 60000 ms)',
          },
        ],
      },
    ],
    [
      'never sent',
      () => {
        throw new PluginNotSentError('Failed to send request to plugin (socket dropped)');
      },
      'failed',
      {},
    ],
  ])('answers a batch whose write was %s by photo', async (_what, write, outcome, lists) => {
    const { run } = batchWith({ 1: { Glow: 0 }, 2: { Glow: 60 } }, write);
    const envelope = envelopeOf(
      await run([
        { photo_id: 1, settings: { GlowStyle: 2 } },
        { photo_id: 2, settings: { GlowStyle: 2 } },
      ]),
    );
    expect(envelope.outcome).toBe(outcome);
    expect(envelope).toMatchObject(lists);
  });

  const STYLE = { GlowStyle: 2 };
  const written = (calls: [string, unknown][]) =>
    (calls.find(([action]) => action === 'write_develop_settings_batch')?.[1] as { photos: unknown[] } | undefined)
      ?.photos;

  it('judges each input on the stored values of the photo it names, an id and a path of one photo included', async () => {
    const { calls, run } = batchWith({ 1: { Glow: 10 }, 2: { Glow: 0 }, 3: { Glow: 60 } });
    await run([
      { photo_id: 1, settings: STYLE },
      { photo_id: '/1.arw', settings: STYLE },
      { photo_id: 2, settings: STYLE },
      { photo_id: 3, settings: STYLE },
    ]);
    expect(written(calls)).toEqual([
      { photo_id: 1, settings: STYLE },
      { photo_id: '/1.arw', settings: STYLE },
      { photo_id: 2, refused: expect.stringContaining('GlowStyle needs Glow above 0') as unknown },
      { photo_id: 3, settings: STYLE },
    ]);
  });

  it('writes the other inputs when one input is not in the catalog, sending it for the plug-in to resolve', async () => {
    const { calls, run } = batchWith({ 2: { Glow: 60 } });
    await run([
      { photo_id: 404, settings: STYLE },
      { photo_id: 2, settings: { Exposure2012: 1 } },
    ]);
    expect(written(calls)).toEqual([
      { photo_id: 404, refused: 'not found when its stored settings were read' },
      { photo_id: 2, settings: { Exposure2012: 1 } },
    ]);
  });

  it('holds back an input whose stored settings were not read in time and fails one whose read returned nothing', async () => {
    const { calls, run } = batchWith({ 1: 'remaining', 2: 'unread', 3: { Glow: 60 } });
    await run([
      { photo_id: 1, settings: STYLE },
      { photo_id: 2, settings: STYLE },
      { photo_id: 3, settings: STYLE },
    ]);
    expect(written(calls)).toEqual([
      { photo_id: 1, remaining: true },
      {
        photo_id: 2,
        refused:
          'its stored settings were not read: Lightroom returned no saved settings for photo 2; nothing was written',
      },
      { photo_id: 3, settings: STYLE },
    ]);
  });

  it('keeps the split by input when the write reply is lost after a cancel', async () => {
    const controller = new AbortController();
    const calls: string[] = [];
    const handler = makeHandler({
      call: async (action, params) => {
        calls.push(action);
        const read = storedRead({ 1: { Glow: 0 }, 2: { Glow: 60 } }, action, params);
        if (read) return read;
        controller.abort();
        throw new Error('Lost link');
      },
    });
    const envelope = envelopeOf(
      await handler(
        'set_develop_settings_batch',
        {
          photos: [
            { photo_id: 1, settings: STYLE },
            { photo_id: 2, settings: STYLE },
          ],
        },
        { signal: controller.signal },
      ),
    );
    expect(envelope).toMatchObject({
      outcome: 'unknown',
      failed: [{ photo_id: '1', reason: expect.stringContaining('GlowStyle needs Glow above 0') as unknown }],
      unknown: [{ photo_id: '2', reason: 'the write was sent and its reply was lost (Lost link)' }],
    });
  });

  it('names a lost photo by the id its stored settings were read under, else by its path', async () => {
    const { run } = batchWith({ 1: { Glow: 0 } }, () => {
      throw new Error('Lost link');
    });
    const envelope = envelopeOf(
      await run([
        { photo_id: '/1.arw', settings: STYLE },
        { photo_id: '/2.arw', settings: { Exposure2012: 1 } },
      ]),
    );
    expect(envelope).toMatchObject({
      failed: [{ photo_id: '1', reason: expect.stringContaining('GlowStyle needs Glow above 0') as unknown }],
      unknown: [{ path: '/2.arw', reason: 'the write was sent and its reply was lost (Lost link)' }],
    });
  });

  it('refuses a key another tool writes, naming the photo it is in', () => {
    expect(
      validateToolArgs('set_develop_settings_batch', {
        photos: [
          { photo_id: 1, settings: { Exposure2012: 1 } },
          { photo_id: 2, settings: { ConvertToGrayscale: true } },
        ],
      }),
    ).toContain('photo 2 (photos[1])');
  });
});

describe('develop keys added from the installed parameter table', () => {
  const BOUNDS: [string, number, number][] = [
    ['ShadowTint', -100, 100],
    ['RedHue', -100, 100],
    ['RedSaturation', -100, 100],
    ['GreenHue', -100, 100],
    ['GreenSaturation', -100, 100],
    ['BlueHue', -100, 100],
    ['BlueSaturation', -100, 100],
    ['PerspectiveX', -100, 100],
    ['PerspectiveY', -100, 100],
    ['VignetteAmount', -100, 100],
    ['VignetteMidpoint', 0, 100],
    ['PostCropVignetteHighlightContrast', 0, 100],
    ['CurveRefineSaturation', 0, 100],
  ];

  it.each(BOUNDS)('accepts %s from %d to %d and refuses a value just outside', (key, low, high) => {
    const write = (value: number) =>
      validateToolArgs('set_develop_settings', { photo_ids: [914], settings: { [key]: value } });
    expect(write(low)).toBeNull();
    expect(write(high)).toBeNull();
    expect(write(low - 1)).toContain(key);
    expect(write(high + 1)).toContain(key);
  });

  it('publishes the dependencies observed live as notes in the settings schema', () => {
    const settings = (
      TOOL_CONTRACTS.find((contract) => contract.name === 'set_develop_settings')!.inputSchema as unknown as {
        properties: { settings: { properties: Record<string, { description?: string }> } };
      }
    ).properties.settings.properties;
    expect(settings.VignetteMidpoint.description).toContain('Renders nothing while VignetteAmount is 0');
    expect(settings.PostCropVignetteHighlightContrast.description).toContain(
      'PostCropVignetteStyle is 3 (Paint Overlay)',
    );
  });

  it('refuses GlowDirectionalSoftness, which rendered nothing under GlowStyle 1 or 3 on Lightroom 16.0.1', () => {
    expect(
      validateToolArgs('set_develop_settings', { photo_ids: [914], settings: { GlowDirectionalSoftness: 80 } }),
    ).toContain('GlowDirectionalSoftness');
  });
});

describe('the AI compute wait', () => {
  it.each(['apply_develop_preset', 'create_mask', 'combine_mask', 'create_mask_batch', 'copy_develop_settings'])(
    '%s states a wait of 30 s',
    (name) => {
      expect(TOOL_CONTRACTS.find((contract) => contract.name === name)?.description).toMatch(
        /computing 30 s (after|later)/,
      );
    },
  );
});

describe('set_develop_settings and keys another tool writes', () => {
  it('refuses ConvertToGrayscale before anything is read or written and points to set_treatment', async () => {
    const calls: string[] = [];
    const result = await makeHandler({
      call: async (action) => {
        calls.push(action);
        return { id: '1', result: { data: {} } };
      },
    })('set_develop_settings', { photo_ids: [914], settings: { ConvertToGrayscale: true, Exposure2012: 1 } });
    expect(envelopeOf(result)).toEqual({
      outcome: 'failed',
      error: expect.stringContaining('ConvertToGrayscale is written by set_treatment') as unknown,
    });
    expect(calls).toEqual([]);
  });

  it('still reads the key but refuses it in a named copy list with the same words', () => {
    expect(validateToolArgs('get_develop_settings', { photo_ids: [914], keys: ['ConvertToGrayscale'] })).toBeNull();
    expect(
      validateToolArgs('copy_develop_settings', {
        source_photo_id: 914,
        photo_ids: [915],
        settings: ['ConvertToGrayscale', 'Exposure2012'],
      }),
    ).toContain('ConvertToGrayscale is written by set_treatment');
    expect(validateToolArgs('copy_develop_settings', { source_photo_id: 914, photo_ids: [915] })).toBeNull();
  });
});

describe('set_crop', () => {
  const planned = {
    photo_id: '914',
    crop_basis: { relative_to: 'photo', orientation: 'AB', width: 1500, height: 1000 },
    settings: { CropLeft: 0.15, CropTop: 0.1, CropRight: 0.92, CropBottom: 0.9, CropAngle: 8.000000001 },
    rectangle: { left: 0.1166, top: 0.1843, right: 0.9534, bottom: 0.8157 },
    angle: 8,
    size: { width: 1255, height: 631 },
  };

  function photo(opts: { plan?: unknown; write?: (settings: Record<string, unknown>) => unknown } = {}) {
    const calls: [string, unknown][] = [];
    const handler = makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        if (action === 'plan_crop') return { id: '1', result: { data: opts.plan ?? planned } };
        const { settings } = params as { settings: Record<string, unknown> };
        return { id: '1', result: opts.write?.(settings) ?? { data: { photo_id: '914', settings } } };
      },
    });
    return { calls, crop: (args: Record<string, unknown>) => handler('set_crop', { photo_ids: [914], ...args }) };
  }

  it('answers failed with not_found and writes nothing for a photo the catalog does not have', async () => {
    const calls: string[] = [];
    const handler = makeHandler({
      call: async (action) => {
        calls.push(action);
        return { id: '1', result: { not_found: [914] } };
      },
    });

    expect(envelopeOf(await handler('set_crop', { photo_ids: [914], aspect: { width: 1, height: 1 } }))).toEqual({
      outcome: 'failed',
      error: '1 not found',
      not_found: [914],
    });
    expect(calls).toEqual(['plan_crop']);
  });

  it('answers a write the plug-in refused with nothing written failed, with no data and no frame', async () => {
    const busy = 'The catalog stayed busy with another write for 10 s, so Lightroom did not run Set Develop Settings';
    const handler = makeHandler({
      call: async (action) =>
        action === 'plan_crop' ? { id: '1', result: { data: planned } } : { id: '1', error: busy, effect: 'none' },
    });

    const result = envelopeOf(await handler('set_crop', { photo_ids: [914], aspect: { width: 2, height: 1 } }));

    expect(result).toEqual({ outcome: 'failed', error: busy });
  });

  it('plans in the frame module, writes the planned keys at Lightroom precision, reads them back and answers the frame', async () => {
    const { calls, crop } = photo();

    const result = await crop({ aspect: { width: 2, height: 1 }, center: { x: 0.5, y: 0.5 }, angle: 8 });

    expect(calls.map(([action]) => action)).toEqual(['plan_crop', 'write_develop_settings']);
    expect(calls[1][1]).toEqual({
      photo_id: 914,
      crop_basis: planned.crop_basis,
      settings: { CropLeft: 0.15, CropTop: 0.1, CropRight: 0.92, CropBottom: 0.9, CropAngle: 8 },
    });
    expect(envelopeOf(result)).toEqual({
      outcome: 'done',
      data: {
        photo_id: '914',
        rectangle: planned.rectangle,
        angle: 8,
        size: { width: 1255, height: 631 },
        settings: { CropLeft: 0.15, CropTop: 0.1, CropRight: 0.92, CropBottom: 0.9, CropAngle: 8 },
      },
    });
  });

  it('rounds the requested angle to the precision Lightroom keeps before planning and says so', async () => {
    const { calls, crop } = photo();

    const result = await crop({ rectangle: { left: 0.1, top: 0.1, right: 0.9, bottom: 0.9 }, angle: 8.00004 });

    expect(calls[0]).toEqual([
      'plan_crop',
      { photo_id: 914, rectangle: { left: 0.1, top: 0.1, right: 0.9, bottom: 0.9 }, angle: 8 },
    ]);
    expect(envelopeOf(result).warnings).toEqual(['Rounded to the precision Lightroom keeps: CropAngle 8.00004 -> 8']);
  });

  it('plans an angle Lightroom was seen to keep finer than a hundredth as given, with no warning', async () => {
    const { calls, crop } = photo();

    const result = await crop({ rectangle: { left: 0.1, top: 0.1, right: 0.9, bottom: 0.9 }, angle: 0.0037 });

    expect(calls[0]).toEqual([
      'plan_crop',
      { photo_id: 914, rectangle: { left: 0.1, top: 0.1, right: 0.9, bottom: 0.9 }, angle: 0.0037 },
    ]);
    expect(envelopeOf(result).warnings).toBeUndefined();
  });

  it('passes on the frame warning from the write gate', async () => {
    const { crop } = photo({
      write: (settings) => ({
        data: { photo_id: '914', settings },
        warnings: ['Upright, Transform or manual distortion is active'],
      }),
    });

    const result = await crop({ aspect: { width: 1, height: 1 } });

    expect(envelopeOf(result).warnings).toEqual(['Upright, Transform or manual distortion is active']);
  });

  it('refuses a planned frame turned past the range Lightroom keeps before writing', async () => {
    const { calls, crop } = photo({ plan: { ...planned, settings: { ...planned.settings, CropAngle: 47.5 } } });

    const result = await crop({ aspect: { width: 4, height: 5 }, angle: 20, relative_to: 'crop' });

    expect(envelopeOf(result)).toEqual({
      outcome: 'failed',
      error: 'This frame needs CropAngle 47.5, outside the range -45 to 45 Lightroom keeps; nothing was written',
    });
    expect(calls.map(([action]) => action)).toEqual(['plan_crop']);
  });

  const adjusted = [{ photo_id: '914', key: 'CropLeft', requested: 0.15, stored: 0 }];
  const missing = [{ photo_id: '914', reason: 'Lightroom shows no CropLeft after the write' }];
  it.each([
    {
      reply: 'an adjusted write',
      write: {
        data: { photo_id: '914', settings: { CropLeft: 0 }, adjusted },
        problem: 'Lightroom stored other values than written',
      },
      answered: {
        outcome: 'partial',
        data: { photo_id: '914', settings: { CropLeft: 0 }, adjusted },
        error: 'Lightroom stored other values than written',
      },
    },
    {
      reply: 'an unknown write',
      write: { data: { photo_id: '914', settings: {} }, unknown: missing },
      answered: {
        outcome: 'unknown',
        data: { photo_id: '914', settings: {} },
        error: '1 with an unknown outcome (read their state before retrying)',
        unknown: missing,
      },
    },
    {
      reply: 'a missing photo',
      write: { not_found: [914] },
      answered: { outcome: 'failed', error: '1 not found', not_found: [914] },
    },
  ])('crop_frame_only_when_done: answers $reply without the planned frame', async ({ write, answered }) => {
    const { crop } = photo({ write: () => ({ ...write, warnings: ['Upright is active'] }) });

    expect(envelopeOf(await crop({ aspect: { width: 2, height: 1 } }))).toEqual({
      ...answered,
      warnings: ['Upright is active'],
    });
  });

  it('crop_keeps_the_writers_fields: a done write keeps not_stored beside the planned frame', async () => {
    const notStored = [{ photo_id: '914', keys: ['CropAngle'] }];
    const unturned = { ...planned, settings: { ...planned.settings, CropAngle: 0 }, angle: 0 };
    const { CropLeft, CropTop, CropRight, CropBottom } = planned.settings;
    const stored = { CropLeft, CropTop, CropRight, CropBottom };
    const { crop } = photo({
      plan: unturned,
      write: () => ({
        data: { photo_id: '914', settings: stored, not_stored: notStored },
        warnings: ['Lightroom stores no CropAngle for photo 914'],
      }),
    });

    expect(envelopeOf(await crop({ aspect: { width: 2, height: 1 } }))).toEqual({
      outcome: 'done',
      data: {
        photo_id: '914',
        rectangle: unturned.rectangle,
        angle: 0,
        size: unturned.size,
        settings: stored,
        not_stored: notStored,
      },
      warnings: ['Lightroom stores no CropAngle for photo 914'],
    });
  });

  it('binds the rounded write to the original frame of a crop-relative plan', async () => {
    const crop_basis = {
      relative_to: 'crop',
      orientation: 'AB',
      width: 1500,
      height: 1000,
      crop: { CropLeft: 0.2, CropRight: 0.8, CropTop: 0, CropBottom: 1, CropAngle: 0 },
    };
    const { calls, crop } = photo({ plan: { ...planned, crop_basis } });

    const result = await crop({ aspect: { width: 4, height: 5 }, relative_to: 'crop' });

    expect(calls[1]).toEqual([
      'write_develop_settings',
      {
        photo_id: 914,
        settings: { CropLeft: 0.15, CropTop: 0.1, CropRight: 0.92, CropBottom: 0.9, CropAngle: 8 },
        crop_basis,
      },
    ]);
    expect(envelopeOf(result).data).not.toHaveProperty('crop_basis');
    expect(calls[0][1]).toEqual({ photo_id: 914, relative_to: 'crop', aspect: { width: 4, height: 5 }, angle: 0 });
    expect(
      validateToolArgs('set_crop', { photo_ids: [1], aspect: { width: 4, height: 5 }, relative_to: 'frame' }),
    ).toContain('relative_to');
  });

  it('names the reference frame in every frame property instead of a fixed one', () => {
    const properties = TOOL_CONTRACTS.find((contract) => contract.name === 'set_crop')?.inputSchema
      .properties as Record<string, { description: string }>;
    for (const name of ['rectangle', 'center', 'scale']) {
      expect(properties[name].description).toContain('reference frame relative_to selects');
    }
    expect(properties.scale.description).toContain('stays inside the current crop');
  });

  it('reads the current crop through get_crop', async () => {
    const calls: string[] = [];
    const read = {
      photo_id: '914',
      rectangle: { left: 0.1, top: 0.2, right: 0.9, bottom: 0.8 },
      angle: 2,
      size: { width: 1200, height: 600 },
    };
    const result = await makeHandler({
      call: async (action) => {
        calls.push(action);
        return { id: '1', result: { data: read } };
      },
    })('get_crop', { photo_ids: [914] });

    expect(calls).toEqual(['get_crop']);
    expect(envelopeOf(result)).toEqual({ outcome: 'done', data: read });
  });

  it('is pointed to from set_develop_settings for a crop stated in the displayed frame', () => {
    const tool = TOOL_CONTRACTS.find((contract) => contract.name === 'set_develop_settings');
    expect(tool?.description).toContain('set_crop');
  });
});

describe('get_develop_settings_file', () => {
  const STORED: Record<string, Record<string, unknown>> = {
    '1': { Exposure2012: 0.5, Contrast2012: 10 },
    '2': { Exposure2012: -1, ToneCurveName2012: 'Linear' },
    '3': { Exposure2012: 0 },
    '4': { Exposure2012: 2 },
  };
  function settingsOf(onRead: (id: string) => void = () => {}) {
    const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
      const { photo_ids, keys } = params as { photo_ids: (string | number)[]; keys?: string[] };
      const id = String(photo_ids[0]);
      const stored = STORED[id];
      if (!keys) {
        return {
          id: 's',
          result: { data: { photos: [{ photo_id: id, keys: Object.keys(stored).map((name) => ({ name })) }] } },
        };
      }
      onRead(id);
      return {
        id: 's',
        result: {
          data: {
            photos: [
              {
                photo_id: id,
                settings: Object.fromEntries(keys.filter((key) => key in stored).map((key) => [key, stored[key]])),
                absent: keys.filter((key) => !(key in stored)),
              },
            ],
          },
        },
      };
    });
    return { handler: makeHandler({ call }), call };
  }
  type Answer = { folder: string; file: { path: string; bytes: number }; photo_count: number };
  async function inFolder(run: (folder: string) => Promise<void>) {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'settings-file-test-'));
    try {
      await run(folder);
    } finally {
      fs.rmSync(folder, { recursive: true, force: true });
    }
  }

  it('keeps unavailable settings in the file and reports the partial read once', async () => {
    await inFolder(async (folder) => {
      const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
        const { photo_ids } = params as { photo_ids: number[] };
        const photo_id = String(photo_ids[0]);
        return {
          id: 's',
          result: {
            data: {
              photos: [{ photo_id, settings: { Exposure2012: 1 }, unavailable: ['IncrementalTint'], absent: [] }],
            },
            warnings: ['Open in Develop'],
            problem: 'Some settings are unavailable',
          },
        };
      });
      const reply = envelopeOf(
        await makeHandler({ call })('get_develop_settings_file', {
          photo_ids: [1, 2],
          keys: ['Exposure2012', 'IncrementalTint'],
          folder,
        }),
      );
      expect(reply.outcome).toBe('partial');
      expect(reply.warnings).toEqual(['Open in Develop']);
      const written = JSON.parse(fs.readFileSync((reply.data as Answer).file.path, 'utf8')) as { photos: unknown[] };
      expect(written.photos[1]).toEqual({
        photo_id: '2',
        settings: { Exposure2012: 1 },
        unavailable: ['IncrementalTint'],
        absent: [],
      });
    });
  });

  it('develop_settings_written_to_one_file: the listed keys, or every setting, of each photo in one JSON file', async () => {
    await inFolder(async (folder) => {
      const listed = settingsOf();
      const envelope = envelopeOf(
        await listed.handler('get_develop_settings_file', {
          photo_ids: [2, 1],
          keys: ['Exposure2012', 'ToneCurveName2012'],
          folder,
        }),
      );
      expect(envelope.outcome).toBe('done');
      const answer = envelope.data as Answer;
      expect(answer).toMatchObject({ folder, photo_count: 2 });
      expect(path.dirname(answer.file.path)).toBe(folder);
      const written = fs.readFileSync(answer.file.path);
      expect(written.length).toBe(answer.file.bytes);
      expect(JSON.parse(written.toString('utf8'))).toEqual({
        photos: [
          { photo_id: '2', settings: { Exposure2012: -1, ToneCurveName2012: 'Linear' }, absent: [] },
          { photo_id: '1', settings: { Exposure2012: 0.5 }, absent: ['ToneCurveName2012'] },
        ],
      });
      expect(listed.call).toHaveBeenCalledTimes(2);

      const whole = settingsOf();
      const all = dataOf(await whole.handler('get_develop_settings_file', { photo_ids: [1, 2], folder })) as Answer;
      expect(all.file.path).not.toBe(answer.file.path);
      expect(JSON.parse(fs.readFileSync(all.file.path, 'utf8'))).toEqual({
        photos: [
          { photo_id: '1', settings: STORED['1'], absent: [] },
          { photo_id: '2', settings: STORED['2'], absent: [] },
        ],
      });
      expect(whole.call.mock.calls.map(([action, params]) => [action, params])).toEqual([
        ['get_develop_settings', { photo_ids: [1] }],
        ['get_develop_settings', { photo_ids: ['1'], keys: ['Exposure2012', 'Contrast2012'] }],
        ['get_develop_settings', { photo_ids: [2] }],
        ['get_develop_settings', { photo_ids: ['2'], keys: ['Exposure2012', 'ToneCurveName2012'] }],
      ]);
    });
  });

  it('a_settings_file_cut_short_by_the_budget_is_valid_and_lists_remaining: the file holds the photos read in time', async () => {
    await inFolder(async (folder) => {
      vi.useFakeTimers();
      try {
        const { handler, call } = settingsOf((id) => {
          if (id === '2') vi.advanceTimersByTime(20_001);
        });
        const envelope = envelopeOf(
          await handler('get_develop_settings_file', { photo_ids: [1, 2, 3, 4], keys: ['Exposure2012'], folder }),
        );
        expect(envelope.outcome).toBe('partial');
        expect(envelope.remaining).toEqual([3, 4]);
        const answer = envelope.data as Answer;
        expect(answer.photo_count).toBe(2);
        expect(fs.readdirSync(folder)).toEqual([path.basename(answer.file.path)]);
        expect(JSON.parse(fs.readFileSync(answer.file.path, 'utf8'))).toEqual({
          photos: [
            { photo_id: '1', settings: { Exposure2012: 0.5 }, absent: [] },
            { photo_id: '2', settings: { Exposure2012: -1 }, absent: [] },
          ],
        });
        expect(call).toHaveBeenCalledTimes(2);
      } finally {
        vi.useRealTimers();
      }
    });
  });

  it('answers its first photo failed when that read fails only at the start limit, writing a file of no photos, so the resend reaches the next', async () => {
    await inFolder(async (folder) => {
      vi.useFakeTimers();
      try {
        const { handler, call } = settingsOf();
        const reading = call.getMockImplementation()!;
        call.mockImplementation(async (action, params) => {
          const id = (params as { photo_ids: number[] }).photo_ids[0];
          if (id !== 1) return reading(action, params);
          vi.advanceTimersByTime(20_001);
          return { id: 's', result: { failed: [{ photo_id: '1', reason: 'no time left' }] } };
        });
        const first = envelopeOf(
          await handler('get_develop_settings_file', { photo_ids: [1, 2], keys: ['Exposure2012'], folder }),
        );
        expect(first.failed).toEqual([{ photo_id: '1', reason: 'no time left' }]);
        expect(first.remaining).toEqual([2]);
        const answer = first.data as Answer;
        expect(answer).toMatchObject({ folder, photo_count: 0 });
        const written = fs.readFileSync(answer.file.path);
        expect(written.length).toBe(answer.file.bytes);
        expect(JSON.parse(written.toString('utf8'))).toEqual({ photos: [] });
        const second = envelopeOf(
          await handler('get_develop_settings_file', { photo_ids: first.remaining, keys: ['Exposure2012'], folder }),
        );
        expect(second.outcome).toBe('done');
        expect((second.data as Answer).photo_count).toBe(1);
      } finally {
        vi.useRealTimers();
      }
    });
  });

  it('refuses a folder it cannot make before reading anything', async () => {
    await inFolder(async (folder) => {
      const notAFolder = path.join(folder, 'taken');
      fs.writeFileSync(notAFolder, 'not ours');
      const { handler, call } = settingsOf();
      const envelope = envelopeOf(
        await handler('get_develop_settings_file', { photo_ids: [1, 2], keys: ['Exposure2012'], folder: notAFolder }),
      );
      expect(envelope.outcome).toBe('failed');
      expect(envelope.error).toContain(notAFolder);
      expect(fs.readFileSync(notAFolder, 'utf8')).toBe('not ours');
      expect(call).not.toHaveBeenCalled();
    });
  });

  it('keeps what it read when the file cannot be written, leaving the read and unread photos remaining', async () => {
    await inFolder(async (folder) => {
      vi.useFakeTimers();
      const opened = vi
        .spyOn(fsp, 'open')
        .mockRejectedValue(Object.assign(new Error('EACCES: permission denied, open'), { code: 'EACCES' }));
      try {
        const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
          const id = (params as { photo_ids: number[] }).photo_ids[0];
          if (id === 2) vi.advanceTimersByTime(20_001);
          if (id === 9) return { id: 's', result: { not_found: [9] } };
          if (id === 7) return { id: 's', result: { failed: [{ photo_id: '7', reason: 'unreadable' }] } };
          return { id: 's', result: { data: { photos: [{ photo_id: String(id), settings: {}, absent: ['A'] }] } } };
        });
        const envelope = envelopeOf(
          await makeHandler({ call })('get_develop_settings_file', {
            photo_ids: [1, 9, 7, 2, 3],
            keys: ['A'],
            folder,
          }),
        );
        expect(envelope.outcome).toBe('failed');
        expect(envelope.data).toBeUndefined();
        expect(envelope.not_found).toEqual([9]);
        expect(envelope.failed).toEqual([{ photo_id: '7', reason: 'unreadable' }]);
        expect(envelope.remaining).toEqual([1, 2, 3]);
        expect(envelope.error).toContain('Stopped at the settings file: EACCES: permission denied, open');
        expect(envelope.warnings).toBeUndefined();
        expect(fs.readdirSync(folder)).toEqual([]);
      } finally {
        opened.mockRestore();
        vi.useRealTimers();
      }
    });
  });

  it('acts on a photo named twice once: a repeated input is not read again, a path after its id is read once more', async () => {
    await inFolder(async (folder) => {
      const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
        const input = (params as { photo_ids: unknown[] }).photo_ids[0];
        if (input === '/photos/1.cr2') {
          return {
            id: 's',
            result: {
              data: { photos: [{ photo_id: '1', settings: {}, unavailable: ['A'], absent: [] }] },
              problem: 'A is unavailable',
              warnings: ['Open in Develop'],
            },
          };
        }
        const id = String(input);
        return { id: 's', result: { data: { photos: [{ photo_id: id, settings: { A: Number(id) }, absent: [] }] } } };
      });
      const reply = envelopeOf(
        await makeHandler({ call })('get_develop_settings_file', {
          photo_ids: [1, '/photos/1.cr2', 1, 2],
          keys: ['A'],
          folder,
        }),
      );
      expect(reply.outcome).toBe('done');
      expect(reply.warnings).toBeUndefined();
      const answer = reply.data as Answer;
      expect(answer.photo_count).toBe(2);
      expect(JSON.parse(fs.readFileSync(answer.file.path, 'utf8'))).toEqual({
        photos: [
          { photo_id: '1', settings: { A: 1 }, absent: [] },
          { photo_id: '2', settings: { A: 2 }, absent: [] },
        ],
      });
      expect(call.mock.calls.map(([, params]) => (params as { photo_ids: unknown[] }).photo_ids[0])).toEqual([
        1,
        '/photos/1.cr2',
        2,
      ]);
    });
  });

  it('settings_file_reads_a_photo_once: a second path to a photo already written is looked up, not read again', async () => {
    await inFolder(async (folder) => {
      const resolved: Record<string, string> = { '/photos/a.cr2': '1', '/photos/./a.cr2': '1', '/photos/b.cr2': '2' };
      const { call } = settingsOf();
      const resolving = vi.fn(async (action: string, params: unknown) => {
        const { photo_ids, keys } = params as { photo_ids: string[]; keys?: string[] };
        return call(action, { photo_ids: [resolved[photo_ids[0]] ?? photo_ids[0]], ...(keys ? { keys } : {}) });
      });
      const answer = dataOf(
        await makeHandler({ call: resolving })('get_develop_settings_file', {
          photo_ids: ['/photos/a.cr2', '/photos/./a.cr2', '/photos/b.cr2'],
          folder,
        }),
      ) as Answer;
      expect(answer.photo_count).toBe(2);
      expect(JSON.parse(fs.readFileSync(answer.file.path, 'utf8'))).toEqual({
        photos: [
          { photo_id: '1', settings: STORED['1'], absent: [] },
          { photo_id: '2', settings: STORED['2'], absent: [] },
        ],
      });
      expect(resolving.mock.calls.map(([, params]) => params)).toEqual([
        { photo_ids: ['/photos/a.cr2'] },
        { photo_ids: ['1'], keys: ['Exposure2012', 'Contrast2012'] },
        { photo_ids: ['/photos/./a.cr2'] },
        { photo_ids: ['/photos/b.cr2'] },
        { photo_ids: ['2'], keys: ['Exposure2012', 'ToneCurveName2012'] },
      ]);
    });
  });

  it('settings_file_not_written_before_first_dispatch: a batch that sent no read leaves no file', async () => {
    await inFolder(async (folder) => {
      const call = vi.fn(async (): Promise<PluginResponse> => {
        throw new PluginNotSentError('Failed to send request to plugin (socket dropped)');
      });
      const envelope = envelopeOf(
        await makeHandler({ call })('get_develop_settings_file', { photo_ids: [1, 2], keys: ['A'], folder }),
      );
      expect(envelope.remaining).toEqual([1, 2]);
      expect(envelope.error).toContain('Stopped at 1: Failed to send request to plugin (socket dropped)');
      expect(envelope.data).toBeUndefined();
      expect(fs.readdirSync(folder)).toEqual([]);
    });
  });

  it('settings_file_not_written_when_the_request_cannot_be_prepared: an unreadable token sends nothing and leaves no file', async () => {
    await inFolder(async (folder) => {
      const sent: string[] = [];
      const dispatcher = new Dispatcher({
        send: (line) => {
          sent.push(line);
          return true;
        },
        getToken: () => {
          throw new Error("ENOENT: no such file or directory, open '/missing/token'");
        },
        connectionGeneration: () => 0,
      });
      const envelope = envelopeOf(
        await createCallToolHandler({ admitted: () => 0, dispatcher })('get_develop_settings_file', {
          photo_ids: [1],
          keys: ['A'],
          folder,
        }),
      );
      expect(sent).toEqual([]);
      expect(envelope.outcome).toBe('failed');
      expect(envelope.error).toContain("ENOENT: no such file or directory, open '/missing/token'");
      expect(envelope.remaining).toEqual([1]);
      expect(fs.readdirSync(folder)).toEqual([]);
    });
  });

  const realTemporaryRoot = os.tmpdir();
  let temporaryRoot = realTemporaryRoot;
  beforeEach(() => {
    temporaryRoot = fs.mkdtempSync(path.join(realTemporaryRoot, 'settings-file-test-'));
    vi.spyOn(os, 'tmpdir').mockReturnValue(temporaryRoot);
  });
  afterEach(() => {
    vi.mocked(os.tmpdir).mockRestore();
    fs.rmSync(temporaryRoot, { recursive: true, force: true });
  });
  const freshTemporaryFolders = () =>
    new Set(fs.readdirSync(temporaryRoot).filter((name) => /^lightroom-agent-[A-Za-z0-9]{6}$/.test(name)));

  it('writes no file and makes no folder when no photo can be read', async () => {
    await inFolder(async (folder) => {
      const before = freshTemporaryFolders();
      const missing = path.join(folder, 'missing');
      const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
        const id = (params as { photo_ids: number[] }).photo_ids[0];
        return id === 1
          ? { id: 's', result: { not_found: [1] } }
          : { id: 's', error: 'The catalog could not be read', effect: 'none' };
      });
      const handler = makeHandler({ call });
      for (const args of [{}, { folder: missing }]) {
        const envelope = envelopeOf(
          await handler('get_develop_settings_file', { photo_ids: [1, 2], keys: ['A'], ...args }),
        );
        expect(envelope.outcome).toBe('failed');
        expect(envelope.data).toBeUndefined();
        expect(envelope.not_found).toEqual([1]);
      }
      expect(fs.existsSync(missing)).toBe(false);
      expect([...freshTemporaryFolders()].filter((name) => !before.has(name))).toEqual([]);
    });
  });

  it('leaves no temporary folder when the call is cancelled', async () => {
    const before = freshTemporaryFolders();
    const controller = new AbortController();
    const call = vi.fn(async (): Promise<PluginResponse> => {
      controller.abort();
      return { id: 's', result: { data: { photos: [{ photo_id: '1', settings: {}, absent: ['A'] }] } } };
    });
    await createCallToolHandler({ admitted: () => 0, dispatcher: { call } })(
      'get_develop_settings_file',
      { photo_ids: [1, 2], keys: ['A'] },
      { signal: controller.signal },
    );
    expect([...freshTemporaryFolders()].filter((name) => !before.has(name))).toEqual([]);
  });

  it('counts the time spent on the folder against the budget', async () => {
    await inFolder(async (folder) => {
      vi.useFakeTimers();
      const stat = fsp.stat.bind(fsp);
      const mkdir = fsp.mkdir.bind(fsp);
      const stated = vi.spyOn(fsp, 'stat').mockImplementation(async (...args: Parameters<typeof fsp.stat>) => {
        vi.advanceTimersByTime(20_001);
        return stat(...args);
      });
      const made = vi.spyOn(fsp, 'mkdir').mockImplementation(async (...args: Parameters<typeof fsp.mkdir>) => {
        vi.advanceTimersByTime(20_001);
        return mkdir(...args);
      });
      try {
        const { handler, call } = settingsOf();
        const envelope = envelopeOf(
          await handler('get_develop_settings_file', { photo_ids: [1, 2], keys: ['Exposure2012'], folder }),
        );
        expect(envelope.remaining).toEqual([1, 2]);
        expect(call).not.toHaveBeenCalled();
      } finally {
        stated.mockRestore();
        made.mockRestore();
        vi.useRealTimers();
      }
    });
  });

  it('stops at a photo Lightroom had no time to start, leaving it and the rest remaining', async () => {
    await inFolder(async (folder) => {
      const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
        const id = (params as { photo_ids: number[] }).photo_ids[0];
        if (id === 2) return { id: 's', result: { remaining: [2] } };
        return { id: 's', result: { data: { photos: [{ photo_id: String(id), settings: {}, absent: ['A'] }] } } };
      });
      const envelope = envelopeOf(
        await makeHandler({ call })('get_develop_settings_file', { photo_ids: [1, 2, 3], keys: ['A'], folder }),
      );
      expect(envelope.remaining).toEqual([2, 3]);
      expect(envelope.error).toContain('Stopped at 2: Lightroom had no time left to start it');
      expect(envelope.warnings).toBeUndefined();
      expect((envelope.data as Answer).photo_count).toBe(1);
      expect(call).toHaveBeenCalledTimes(2);
    });
  });
});

describe('describe_develop_keys', () => {
  it('answers failed with not_found for a photo the catalog does not have', async () => {
    const handler = makeHandler({ call: async () => ({ id: '1', result: { not_found: [914] } }) });

    expect(envelopeOf(await handler('describe_develop_keys', { photo_ids: [914] }))).toEqual({
      outcome: 'failed',
      error: '1 not found',
      not_found: [914],
    });
  });

  function lightroom(ranges: Record<string, [number, number]>, localRanges: Record<string, [number, number]> = {}) {
    const calls: [string, unknown][] = [];
    const handler = makeHandler({
      call: async (action, params) => {
        calls.push([action, params]);
        return {
          id: '1',
          result: {
            data: {
              photo_id: '914',
              lightroom: { version: '16.0', build: '16.0.0 build 202611041403' },
              process_version: 'Version 6',
              ranges,
              local_ranges: localRanges,
            },
          },
        };
      },
    });
    return {
      calls,
      describe: (args: Record<string, unknown>) => handler('describe_develop_keys', { photo_ids: [914], ...args }),
    };
  }

  type Described = {
    keys: { key: string; kind: string; values?: unknown[]; range?: unknown; live?: unknown; differs?: boolean }[];
    local: { key: string; range: unknown; live: unknown; differs?: boolean }[];
  };

  it('asks Lightroom for the range of every number key and reports it beside the table range', async () => {
    const { calls, describe } = lightroom({
      Exposure2012: [-5, 5],
      Contrast2012: [-50, 50],
      Temperature: [1500, 50000],
    });

    const result = await describe({});

    const numberKeys = DEVELOP_KEYS.filter((key) => key.kind === 'number').map((key) => key.name);
    expect(calls).toEqual([['read_develop_ranges', { photo_id: 914, keys: numberKeys }]]);
    const data = dataOf(result) as Described & Record<string, unknown>;
    expect(data.lightroom).toEqual({ version: '16.0', build: '16.0.0 build 202611041403' });
    expect(data.process_version).toBe('Version 6');
    const byKey = new Map(data.keys.map((entry) => [entry.key, entry]));
    expect(byKey.get('Exposure2012')).toEqual({ key: 'Exposure2012', kind: 'number', range: [-5, 5], live: [-5, 5] });
    expect(byKey.get('Contrast2012')).toEqual({
      key: 'Contrast2012',
      kind: 'number',
      range: [-100, 100],
      live: [-50, 50],
      differs: true,
    });
    expect(byKey.get('Temperature')).toEqual({
      key: 'Temperature',
      kind: 'number',
      range: 'photo',
      live: [1500, 50000],
    });
    expect(byKey.get('Texture')).toEqual({ key: 'Texture', kind: 'number', range: [-100, 100], live: null });
    expect(byKey.get('WhiteBalance')).toMatchObject({ key: 'WhiteBalance', kind: 'enum' });
    expect(byKey.get('WhiteBalance')).not.toHaveProperty('live');
    expect(data.keys).toHaveLength(DEVELOP_KEYS.length);
  });

  it('treats a live range within 1e-9 of the table as the same and a larger difference as differing', async () => {
    const { describe } = lightroom({ Contrast2012: [-100, 100.0000000001], Texture: [-100, 100.001] });

    const byKey = new Map((dataOf(await describe({})) as Described).keys.map((entry) => [entry.key, entry]));

    expect(byKey.get('Contrast2012')).toEqual({
      key: 'Contrast2012',
      kind: 'number',
      range: [-100, 100],
      live: [-100, 100.0000000001],
    });
    expect(byKey.get('Texture')).toEqual({
      key: 'Texture',
      kind: 'number',
      range: [-100, 100],
      live: [-100, 100.001],
      differs: true,
    });
  });

  it('reads local ranges only on a mask, and says so without one', async () => {
    const withMask = lightroom({}, { local_Exposure: [-4, 4], local_glow: [0, 100] });
    const local = (dataOf(await withMask.describe({ mask_id: 'M1' })) as Described).local;
    expect(withMask.calls[0][1]).toMatchObject({ mask_id: 'M1', local_keys: LOCAL_KEYS.map((key) => key.name) });
    expect(local.find((entry) => entry.key === 'local_Exposure')).toEqual({
      key: 'local_Exposure',
      range: [-4, 4],
      live: [-4, 4],
    });
    expect(local.find((entry) => entry.key === 'local_glow')).toEqual({
      key: 'local_glow',
      range: [-100, 100],
      live: [0, 100],
      differs: true,
    });

    const without = lightroom({});
    const result = await without.describe({});
    expect((dataOf(result) as Described).local.every((entry) => entry.live === null)).toBe(true);
    expect(envelopeOf(result).warnings).toEqual([expect.stringContaining('mask_id')]);
  });
});

describe('a call bound to the connection admitted on its arrival', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });
  const CONNECTION_CHANGED_MESSAGE =
    'The Lightroom connection this call arrived on was lost or replaced, so nothing more of it was sent. ' +
    'Read the state before calling again.';
  const IDENTITY = { version: '1.2.3', build: '0123456789abcdef' };
  type Frame = { generation: number; id: string; action: string; params: unknown };
  const flush = async () => {
    for (let i = 0; i < 20; i++) await Promise.resolve();
  };
  const develop = (id: number) =>
    ['set_develop_settings', { photo_ids: [id], settings: { Exposure2012: 0.1 } }] as const;

  function connection() {
    const frames: Frame[] = [];
    const logs: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((message: unknown) => {
      logs.push(String(message));
    });
    let liveness!: PluginLiveness;
    const dispatcher = new Dispatcher({
      send: (line) => {
        const frame = JSON.parse(line) as Frame;
        frames.push({ ...frame, generation: liveness.connectionGeneration() });
        return true;
      },
      getToken: () => 't',
      connectionGeneration: () => liveness.connectionGeneration(),
    });
    liveness = new PluginLiveness({
      dispatcher,
      connected: () => true,
      reporter: { report: () => {}, clear: () => {} },
      heartbeatIntervalMs: 30_000,
      heartbeatTimeoutMs: 10_000,
      probeTimeoutMs: 5_000,
      recoveryIntervalMs: 5_000,
      plugin: IDENTITY,
    });
    const handler = createCallToolHandler({
      dispatcher,
      admitted: () =>
        liveness.admitted() ?? {
          generation: liveness.connectionGeneration(),
          reason: liveness.incompatibility()?.build ?? 'Plugin ports connected but unresponsive',
        },
      settleReadiness: () => liveness.settled(),
    });
    const answer = (frame: Frame, result: unknown) =>
      dispatcher.handleResponseLine(JSON.stringify({ id: frame.id, result }));
    const connect = async (identity = IDENTITY) => {
      liveness.check();
      answer(frames.filter((frame) => frame.action === 'ping').at(-1)!, { data: { pong: true, ...identity } });
      await flush();
    };
    const reconnect = async (identity = IDENTITY) => {
      liveness.reset();
      await connect(identity);
    };
    const sentOn = (generation: number) =>
      frames.filter((frame) => frame.generation === generation).map((frame) => frame.action);
    return { frames, logs, liveness, dispatcher, handler, answer, connect, reconnect, sentOn };
  }

  it.each([
    ['the new connection answers first', true],
    ['the restart is confirmed first', false],
  ])(
    'refuses a queued call whose turn comes after its connection was replaced (%s), sending it nothing, and serves a call that arrives later',
    async (_order, reconnectFirst) => {
      const c = connection();
      await c.connect();
      const first = c.handler(...develop(1));
      await flush();
      const queued = c.handler(...develop(2));
      await flush();

      if (reconnectFirst) await c.reconnect();
      else c.liveness.reset();
      c.dispatcher.rejectPending('The Lightroom plug-in restarted during this call');

      expect(envelopeOf(await first).outcome).toBe('unknown');
      expect(envelopeOf(await queued)).toEqual({ outcome: 'failed', error: CONNECTION_CHANGED_MESSAGE });
      if (!reconnectFirst) await c.connect();
      expect(c.sentOn(1)).toEqual(['ping']);
      const fresh = c.handler(...develop(3));
      await flush();
      expect(c.sentOn(1)).toEqual(['ping', 'write_develop_settings']);
      c.answer(c.frames.at(-1)!, { data: {} });
      expect((await fresh).isError).toBeUndefined();
    },
  );

  it('refuses at once, without waiting for the held Develop turn, while the plug-in is of another build', async () => {
    const c = connection();
    await c.connect();
    const held = c.handler(...develop(1));
    await flush();
    await c.reconnect({ ...IDENTITY, build: 'fedcba9876543210' });
    let answered = false;

    const refused = c.handler(...develop(2)).then((response) => {
      answered = true;
      return response;
    });
    await flush();

    expect(answered).toBe(true);
    expect(envelopeOf(await refused).error).toContain('fedcba9876543210');
    c.dispatcher.rejectPending('restarted');
    await held;
  });

  it.each([
    ['reset', CONNECTION_CHANGED_MESSAGE],
    ['unresponsive', 'Plugin ports connected but unresponsive'],
  ])('withdraws set_crop after its plan when the connection is %s', async (cause, message) => {
    vi.useFakeTimers();
    try {
      const c = connection();
      await c.connect();
      const crop = c.handler('set_crop', { photo_ids: [914], aspect: { width: 2, height: 1 } });
      await flush();
      const plan = c.frames.find((frame) => frame.action === 'plan_crop')!;

      if (cause === 'reset') c.liveness.reset();
      else {
        c.liveness.check();
        await vi.advanceTimersByTimeAsync(5_000);
      }
      c.answer(plan, {
        data: {
          photo_id: '914',
          settings: { CropLeft: 0.1, CropTop: 0.1, CropRight: 0.9, CropBottom: 0.9, CropAngle: 0 },
          rectangle: { left: 0.1, top: 0.1, right: 0.9, bottom: 0.9 },
          angle: 0,
          size: { width: 100, height: 50 },
        },
      });

      const result = envelopeOf(await crop);
      expect(result.outcome).toBe('failed');
      expect(result.error).toContain(message);
      expect(c.frames.map((frame) => frame.action)).not.toContain('write_develop_settings');
    } finally {
      vi.useRealTimers();
    }
  });

  it('answers a call the plug-in restart cut short unknown, releases its turn, replays nothing and ignores its old id', async () => {
    const c = connection();
    await c.connect();
    const cut = c.handler(...develop(1));
    await flush();
    const cutFrame = c.frames.at(-1)!;

    await c.reconnect();
    c.dispatcher.rejectPending('The Lightroom plug-in restarted during this call');
    expect(envelopeOf(await cut).outcome).toBe('unknown');
    const next = c.handler(...develop(2));
    await flush();
    c.answer(cutFrame, { data: {} });
    c.answer(c.frames.at(-1)!, { data: {} });

    expect((await next).isError).toBeUndefined();
    expect(c.sentOn(1)).toEqual(['ping', 'write_develop_settings']);
    expect(c.logs).toContain(`Response for unknown id: ${cutFrame.id}`);
  });

  it.each([
    {
      kind: 'normal',
      action: 'write_develop_settings',
      call: develop(1),
      budget: 30_000,
      reply: { result: { data: {} } },
    },
    {
      kind: 'malformed folder',
      action: 'get_subject_box',
      call: ['get_subject_box', { photo_ids: [1] }] as const,
      budget: 300_000,
      reply: { created_folders: [42], result: { data: { photo_id: '1' } } },
    },
    {
      kind: 'malformed file',
      action: 'render_saved',
      call: ['render_photo', { photo_ids: [1] }] as const,
      budget: 300_000,
      reply: { created_folders: [], result: { data: { path: 42 } } },
    },
  ])(
    'answers a timed-out call unknown and holds its turn until the $kind late reply settles',
    async ({ kind, action, call, budget, reply }) => {
      vi.useFakeTimers();
      try {
        const c = connection();
        await c.connect();
        const late = c.handler(call[0], call[1]);
        await flush();
        const lateFrame = c.frames.at(-1)!;
        expect(lateFrame.action).toBe(action);
        vi.advanceTimersByTime(budget);
        expect(envelopeOf(await late).outcome).toBe('unknown');

        const count = c.frames.length;
        const next = c.handler(...develop(2));
        await flush();
        expect(c.frames).toHaveLength(count);
        c.dispatcher.handleResponseLine(JSON.stringify({ id: lateFrame.id, ...reply }));
        await flush();

        expect(c.frames).toHaveLength(count + 1);
        expect(c.frames.at(-1)?.action).toBe('write_develop_settings');
        c.answer(c.frames.at(-1)!, { data: {} });
        expect((await next).isError).toBeUndefined();
        expect(c.logs.some((line) => line.includes('Late reply cleanup failed') && line.includes('TypeError'))).toBe(
          kind !== 'normal',
        );
      } finally {
        vi.useRealTimers();
      }
    },
  );

  it('keeps the previews a batch finished and lists the rest as remaining when the connection changes mid-batch', async () => {
    const c = connection();
    await c.connect();
    const image = midGreyJpeg(8, 8).toString('base64');
    const batch = c.handler('get_photo_previews', { photo_ids: [1, 2, 3] });
    await flush();

    c.answer(c.frames.at(-1)!, { data: { photo_id: 1, image: { data: image, mime_type: 'image/jpeg' } } });
    c.liveness.reset();
    const result = envelopeOf(await batch);

    expect(result).toMatchObject({ outcome: 'partial', remaining: [2, 3] });
    expect(c.frames.filter((frame) => frame.action === 'render_preview')).toHaveLength(1);
  });
});

describe('photo-by-photo profile and snapshot writes', () => {
  it.each([
    {
      tool: 'set_profile',
      args: { amount: 70 },
      action: 'write_profile',
      results: [
        { photo_id: '1', profile: 'Artistic 01', amount: 70 },
        { photo_id: '3', profile: 'Artistic 01', amount: 70 },
      ],
    },
    {
      tool: 'create_develop_snapshot',
      args: { name: 'pick' },
      action: 'create_develop_snapshot',
      results: [
        { photo_id: '1', snapshot: { id: '7', name: 'pick' } },
        { photo_id: '3', snapshot: { id: '8', name: 'pick' } },
      ],
    },
  ])('$tool gives each of three photos its own outcome', async ({ tool, args, action, results }) => {
    const failed = [{ photo_id: '2', reason: 'refused for this photo' }];
    const calls: [string, unknown][] = [];
    const handler = makeHandler({
      call: async (sent, params) => {
        calls.push([sent, params]);
        return { id: '1', result: { data: { results }, failed } };
      },
    });

    const envelope = envelopeOf(await handler(tool, { photo_ids: ['1', '2', '3'], ...args }));

    expect(calls).toEqual([[action, expect.objectContaining({ photo_ids: ['1', '2', '3'] })]]);
    expect(envelope).toMatchObject({ outcome: 'partial', data: { results }, failed });
  });
});
