import { afterAll, describe, expect, it, vi } from 'vitest';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { envelopeOf } from '../helpers/envelope.js';
import { png } from '../helpers/reference-files.js';
import { jpegOfPixels, paddedJpeg } from '../helpers/jpeg.js';
import { runWasiCommand } from '../../src/catalog/wasi-command.js';
import type * as WasiCommand from '../../src/catalog/wasi-command.js';

vi.mock('../../src/catalog/wasi-command.js', async (importOriginal) => {
  const real = await importOriginal<typeof WasiCommand>();
  return { ...real, runWasiCommand: vi.fn(real.runWasiCommand) };
});
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { DETAIL_RENDER_FOLDER } from '../../src/export/photo-detail.js';
import { TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';
import {
  PluginNotSentError,
  PluginTimeoutError,
  type CallOptions,
  type PluginResponse,
} from '../../src/bridge/dispatcher.js';

function jpegOf(width: number, height: number): Promise<Buffer> {
  const data = Buffer.alloc(width * height * 4);
  let seed = 11;
  for (let i = 0; i < data.length; i++) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    data[i] = seed >> 23;
  }
  return jpegOfPixels({ width, height, data });
}

const tempRoots: string[] = [];
afterAll(() => tempRoots.splice(0).forEach((root) => rmSync(root, { recursive: true, force: true })));

function renderedFile(contents: Buffer): string {
  const root = mkdtempSync(join(tmpdir(), 'lragent-render-test-'));
  tempRoots.push(root);
  const folder = join(root, DETAIL_RENDER_FOLDER, 'call-1');
  mkdirSync(folder, { recursive: true });
  const file = join(folder, 'a.jpg');
  writeFileSync(file, contents);
  return file;
}

const LEFT_ON_PHOTO = ['one Export history step', 'the exported mark'];
const DEFAULT_FILL = 'Lightroom may fill in default settings on this photo shortly after the call.';
const LEFT = `; the render left one Export history step and the exported mark on the photo; ${DEFAULT_FILL}`;
const source = (path: string): PluginResponse => ({
  id: 'r',
  result: { data: { photo_id: '914', path, route: 'export', left_on_photo: LEFT_ON_PHOTO }, warnings: [DEFAULT_FILL] },
});

type Call = (action: string, params: unknown, timeoutMs?: number, options?: CallOptions) => Promise<PluginResponse>;

function handlerFor(answer: Call) {
  const calls: [string, unknown][] = [];
  const call: Call = async (action, params, timeoutMs, options) => {
    calls.push([action, params]);
    return answer(action, params, timeoutMs, options);
  };
  return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), calls };
}

describe('render_photo', () => {
  it('is a write of the core toolset that never destroys anything', () => {
    const contract = TOOL_CONTRACTS.find((tool) => tool.name === 'render_photo');
    expect(contract?.toolset).toBe('core');
    expect(contract?.annotations).toEqual({ readOnlyHint: false, destructiveHint: false, openWorldHint: false });
  });

  it.each<[unknown, number]>([
    [undefined, 1728],
    ['review', 1728],
    ['cull', 864],
    [640.5, 640],
  ])(
    'asks the plug-in for one saved rendition of size %o at a long edge of %o, naming itself for the lock',
    async (size, edge) => {
      const path = renderedFile(await jpegOf(48, 32));
      const { handler, calls } = handlerFor(async () => source(path));
      await handler('render_photo', { photo_ids: ['/p/a.arw'], ...(size === undefined ? {} : { size }) });
      expect(calls).toEqual([['render_saved', { photo_id: '/p/a.arw', long_edge: edge, tool: 'render_photo' }]]);
    },
  );

  function privateReply(file: Buffer, width = 48, height = 32): PluginResponse {
    return {
      id: 'r',
      result: {
        data: {
          photo_id: '914',
          route: 'private',
          width,
          height,
          left_on_photo: [],
          image: { mime_type: 'image/jpeg', data: file.toString('base64') },
        },
      },
    };
  }

  it('decodes the private JPEG and returns it unchanged without any export effects', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () => privateReply(file));
    vi.mocked(runWasiCommand).mockClear();
    const response = await handler('render_photo', { photo_ids: ['/p/a.arw'] });
    expect(envelopeOf(response)).toEqual({
      outcome: 'done',
      data: {
        photo_id: '914',
        route: 'private',
        width: 48,
        height: 32,
        bytes: file.length,
        jpeg_quality: 80,
        left_on_photo: [],
      },
    });
    expect(response.content[1]).toEqual({ type: 'image', mimeType: 'image/jpeg', data: file.toString('base64') });
    expect(calls).toHaveLength(1);
    expect(runWasiCommand).toHaveBeenCalledOnce();
  });

  it.each([
    ['an unreadable JPEG', (file: Buffer) => privateReply(file.subarray(0, -30))],
    ['a size that disagrees with the decoded pixels', (file: Buffer) => privateReply(file, 47)],
    ['a PNG in place of a JPEG', () => privateReply(png(48, 32, () => [80, 80, 80]))],
    [
      'a corrupt scan with an intact JPEG header and end marker',
      (file: Buffer) => {
        const broken = Buffer.from(file);
        broken[broken.indexOf(Buffer.from([0xff, 0xda])) + 5] = 42;
        return privateReply(broken);
      },
    ],
  ] as const)('exports the resolved photo once after the private renderer returns %s', async (_what, invalid) => {
    const file = await jpegOf(48, 32);
    const path = renderedFile(file);
    const { handler, calls } = handlerFor(async (action) => (action === 'render_saved' ? invalid(file) : source(path)));
    const response = await handler('render_photo', { photo_ids: ['/p/a.arw'], size: 64 });
    expect(calls).toEqual([
      ['render_saved', { photo_id: '/p/a.arw', long_edge: 64, tool: 'render_photo' }],
      ['render_source', { photo_id: '914', long_edge: 64, tool: 'render_photo' }],
    ]);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'done',
      warnings: [DEFAULT_FILL],
      data: { route: 'export', left_on_photo: LEFT_ON_PHOTO, width: 48, height: 32 },
    });
    expect(existsSync(dirname(path))).toBe(false);
  });

  it("takes the rendition's size from its JPEG header without decoding it", async () => {
    const file = await jpegOf(48, 32);
    const { handler } = handlerFor(async () => source(renderedFile(file)));
    vi.mocked(runWasiCommand).mockClear();

    const response = await handler('render_photo', { photo_ids: [914], size: 'review' });

    expect(runWasiCommand).not.toHaveBeenCalled();
    expect(envelopeOf(response)).toMatchObject({ outcome: 'done', data: { width: 48, height: 32 } });
  });

  it('answers a rendition cut inside its image data as its decoder does, naming what the render left', async () => {
    const whole = await jpegOf(48, 32);
    const { handler } = handlerFor(async () => source(renderedFile(whole.subarray(0, whole.length - 30))));

    const response = await handler('render_photo', { photo_ids: [914], size: 'review' });

    expect(envelopeOf(response)).toMatchObject({
      outcome: 'unknown',
      error: `The JPEG image data cannot be decoded: failed to fill whole buffer.${LEFT}`,
    });
  });

  it("returns Lightroom's JPEG byte for byte with the canonical photo id and what the render left, and removes the folder", async () => {
    const file = await jpegOf(48, 32);
    const path = renderedFile(file);
    const { handler } = handlerFor(async () => source(path));

    const response = await handler('render_photo', { photo_ids: ['/p/a.arw'], size: 'review' });

    const envelope = envelopeOf(response);
    expect(envelope).toEqual({
      outcome: 'done',
      warnings: [DEFAULT_FILL],
      data: {
        photo_id: '914',
        width: 48,
        height: 32,
        bytes: file.length,
        jpeg_quality: 80,
        route: 'export',
        left_on_photo: LEFT_ON_PHOTO,
      },
    });
    const image = response.content[1];
    expect(image?.type === 'image' && Buffer.from(image.data, 'base64').equals(file)).toBe(true);
    expect(existsSync(dirname(path))).toBe(false);
  });

  it.each<[string, PluginResponse, string, Record<string, unknown>]>([
    [
      'an error with a possible effect',
      { id: 'r', error: 'socket closed mid-render', effect: 'unknown' },
      'unknown',
      { error: 'socket closed mid-render' },
    ],
    [
      'an error with no effect',
      { id: 'r', error: 'Unknown action: render_source', effect: 'none' },
      'failed',
      { error: 'Unknown action: render_source' },
    ],
    [
      'the photo unknown after its export started',
      {
        id: 'r',
        result: {
          unknown: [
            {
              photo_id: '914',
              reason: 'AI Updates Recommended: Cancel; written before this stopped: Export photo 914',
            },
          ],
        },
      },
      'unknown',
      {
        unknown: [
          { photo_id: '914', reason: 'AI Updates Recommended: Cancel; written before this stopped: Export photo 914' },
        ],
      },
    ],
    [
      'the refusal while another export runs',
      { id: 'r', error: 'export_photos is already running; wait for it to finish, then call again', effect: 'none' },
      'failed',
      { error: 'export_photos is already running; wait for it to finish, then call again' },
    ],
    [
      'the photo failed when its render left nothing',
      { id: 'r', result: { failed: [{ photo_id: '914', reason: 'Lightroom rendered no file' }] } },
      'failed',
      { failed: [{ photo_id: '914', reason: 'Lightroom rendered no file' }] },
    ],
  ])('answers %s as the plug-in classed it', async (_what, reply, outcome, expected) => {
    const { handler } = handlerFor(async () => reply);
    const envelope = envelopeOf(await handler('render_photo', { photo_ids: [914] }));
    expect(envelope.outcome).toBe(outcome);
    expect(envelope).toMatchObject(expected);
  });

  it('answers a rendition over the 3.5 MiB image limit as unknown, naming what the render left, without re-encoding it', async () => {
    const file = paddedJpeg(await jpegOf(16, 16), 3.5 * 1024 * 1024 + 1);
    expect(file.length).toBeGreaterThan(3.5 * 1024 * 1024);
    const path = renderedFile(file);
    const { handler } = handlerFor(async () => source(path));
    const response = await handler('render_photo', { photo_ids: [914], size: 2048 });
    const envelope = envelopeOf(response);
    expect(envelope.outcome).toBe('unknown');
    expect(envelope.error).toBe(
      `Lightroom's rendition is ${file.length} bytes, over the 3.5 MiB image limit; ask for a smaller size${LEFT}`,
    );
    expect(response.content).toHaveLength(1);
  });

  it('uses a reply that arrives after the call was cancelled', async () => {
    const path = renderedFile(await jpegOf(48, 32));
    const controller = new AbortController();
    const { handler } = handlerFor(async () => {
      controller.abort();
      return source(path);
    });
    const response = await handler('render_photo', { photo_ids: [914] }, { signal: controller.signal });
    expect(envelopeOf(response).outcome).toBe('done');
    expect(response.content[1]?.type).toBe('image');
  });

  it.each<[string, string, () => never, string]>([
    [
      'cancelled before it was sent',
      'failed',
      () => {
        throw new PluginNotSentError('Request cancelled');
      },
      'Request cancelled',
    ],
    [
      'timed out after it was sent',
      'unknown',
      () => {
        throw new PluginTimeoutError(30_000, Promise.resolve());
      },
      'Lightroom did not answer within 30s, so the result of render_photo is unknown: it may have been applied or may still be running. Read the current state before retrying.',
    ],
  ])('answers a call %s as %s', async (_what, outcome, raise, error) => {
    const { handler } = handlerFor(async () => raise());
    expect(envelopeOf(await handler('render_photo', { photo_ids: [914] }))).toEqual({ outcome, error });
  });
});
