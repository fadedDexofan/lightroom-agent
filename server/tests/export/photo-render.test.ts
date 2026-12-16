import { afterAll, describe, expect, it, vi } from 'vitest';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { envelopeOf } from '../helpers/envelope.js';
import { png } from '../helpers/reference-files.js';
import { jpegOfPixels, paddedJpeg, pixelsOf } from '../helpers/jpeg.js';
import { runWasiCommand } from '../../src/catalog/wasi-command.js';
import type * as WasiCommand from '../../src/catalog/wasi-command.js';

vi.mock('../../src/catalog/wasi-command.js', async (importOriginal) => {
  const real = await importOriginal<typeof WasiCommand>();
  return { ...real, runWasiCommand: vi.fn(real.runWasiCommand) };
});
import { validateToolArgs } from '../helpers/validate.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { withinReplyLimit } from '../../src/tools/reply-limit.js';
import { DETAIL_RENDER_FOLDER } from '../../src/tools/tool-result.js';
import { TOOL_CONTRACTS, isReadOnlyTool } from '../../src/tools/tool-contracts.js';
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

function renderFolder(): string {
  const root = mkdtempSync(join(tmpdir(), 'lragent-render-test-'));
  tempRoots.push(root);
  const folder = join(root, DETAIL_RENDER_FOLDER, 'call-1');
  mkdirSync(folder, { recursive: true });
  return folder;
}

function renderedFile(contents: Buffer): string {
  const file = join(renderFolder(), 'a.jpg');
  writeFileSync(file, contents);
  return file;
}

const DEFAULT_FILL = 'Lightroom may fill in default settings on this photo shortly after the call.';
const source = (path: string, parts: PluginResponse['result'] = {}): PluginResponse => ({
  id: 'r',
  created_folders: [dirname(path)],
  result: {
    data: {
      photo_id: '914',
      file_name: 'a.arw',
      path,
      route: 'temporary_copy',
      left_on_photo: [],
    },
    ...parts,
  },
});
const NEEDS_COPY: PluginResponse = {
  id: 'r',
  result: {
    data: { photo_id: '914', needs_copy: true },
    warnings: [DEFAULT_FILL],
  },
};
const copied =
  (path: string, parts: PluginResponse['result'] = {}) =>
  async (action: string): Promise<PluginResponse> =>
    action === 'render_saved' ? NEEDS_COPY : source(path, parts);

type Call = (action: string, params: unknown, timeoutMs?: number, options?: CallOptions) => Promise<PluginResponse>;

function handlerFor(answer: Call) {
  const calls: [string, unknown][] = [];
  const call: Call = async (action, params, timeoutMs, options) => {
    calls.push([action, params]);
    return answer(action, params, timeoutMs, options);
  };
  return {
    handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }),
    calls,
  };
}

describe('render_photo', () => {
  it('accepts a rendition up to 2048 px', () => {
    expect(validateToolArgs('render_photo', { photo_ids: [914], size: 2048 })).toBeNull();
    expect(validateToolArgs('render_photo', { photo_ids: [914], size: 2049 })).toMatch(/size.*2048/);
  });

  it('is a write of the core toolset that never destroys anything', () => {
    const contract = TOOL_CONTRACTS.find((tool) => tool.name === 'render_photo');
    expect(contract?.toolset).toBe('core');
    expect(contract?.annotations).toEqual({
      readOnlyHint: false,
      destructiveHint: false,
      openWorldHint: false,
    });
  });

  it.each<[unknown, number]>([
    [undefined, 1728],
    ['review', 1728],
    ['cull', 864],
    [640.5, 640],
  ])(
    'asks the plug-in for one saved rendition of size %o at a long edge of %o, naming itself for the lock',
    async (size, edge) => {
      const file = await jpegOf(48, 32);
      const { handler, calls } = handlerFor(async () => privateReply(file));
      await handler('render_photo', {
        photo_ids: ['/p/a.arw'],
        ...(size === undefined ? {} : { size }),
      });
      expect(calls).toEqual([['render_saved', { photo_id: '/p/a.arw', long_edge: edge, tool: 'render_photo' }]]);
    },
  );

  function privateReply(file: Buffer, width = 48, height = 32): PluginResponse {
    return {
      id: 'r',
      result: {
        data: {
          photo_id: '914',
          file_name: 'a.arw',
          route: 'private',
          width,
          height,
          left_on_photo: [],
          image: { mime_type: 'image/jpeg', data: file.toString('base64') },
        },
      },
    };
  }

  const twenty = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20];

  function digitMask({ data, width }: Awaited<ReturnType<typeof pixelsOf>>, x: number, y: number, scale: number) {
    return Array.from({ length: 15 }, (_, i) => {
      const at = (y + scale * Math.floor(i / 3)) * width + x + scale * (i % 3);
      return data[at * 4] > 127 ? '1' : '0';
    }).join('');
  }

  it('returns one numbered sheet of seven mixed frames in input order', async () => {
    const frames = [
      [9, 160, 80, 50, 0, 0, '010110010010111'],
      [4, 80, 160, 75, 128, 0, '111001111100111'],
      [8, 120, 120, 100, 256, 0, '111001111001111'],
      [1, 160, 80, 125, 0, 128, '101101111001001'],
      [7, 80, 160, 150, 128, 128, '111100111001111'],
      [5, 120, 120, 175, 256, 128, '111100111101111'],
      [2, 160, 80, 200, 0, 256, '111001010010010'],
    ] as const;
    const { handler } = handlerFor(async (_action, params) => {
      const { photo_id, sheet } = params as {
        photo_id: number;
        sheet?: boolean;
      };
      const frame = frames.find(([id]) => id === photo_id);
      if (!frame) throw new Error(`Unexpected photo ${photo_id}`);
      const [id, width, height, level] = frame;
      const jpeg = await jpegOfPixels({
        width,
        height,
        data: Buffer.alloc(width * height * 4, level),
      });
      const reply = privateReply(jpeg, width, height);
      return {
        id: 'r',
        result: {
          data: {
            ...(reply.result?.data as object),
            photo_id: String(id),
            file_name: sheet ? id + '.arw' : undefined,
          },
        },
      };
    });
    const response = await handler('render_photo', {
      photo_ids: [9, 4, 8, 1, 7, 5, 2],
      size: 383,
      sheet: true,
    });
    expect(response.content).toHaveLength(2);
    const image = response.content[1];
    if (image.type !== 'image') throw new Error('No sheet JPEG');
    const jpeg = Buffer.from(image.data, 'base64');
    expect(jpeg.length).toBeLessThanOrEqual(3670016);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'done',
      data: {
        width: 383,
        height: 383,
        bytes: jpeg.length,
        jpeg_quality: 95,
        cells: frames.map(([id], i) => ({
          index: i + 1,
          photo_id: String(id),
          file_name: id + '.arw',
          route: 'private',
          left_on_photo: [],
        })),
      },
    });
    const pixels = await pixelsOf(jpeg);
    const { data, width, height } = pixels;
    expect([width, height]).toEqual([383, 383]);
    const pixel = (x: number, y: number) => data[(width * y + x) * 4];
    for (const [id, , , level, x, y, mask] of frames) {
      expect(Math.abs(pixel(x + 63, y + 63) - level), String(id)).toBeLessThan(6);
      expect(digitMask(pixels, x + 3, y + 3, 2), String(id)).toBe(mask);
    }
    expect(pixel(4, 63)).toBeGreaterThan(40);
    expect(pixel(63, 20)).toBeLessThan(10);
    expect(pixel(191, 4)).toBeGreaterThan(65);
    expect(pixel(150, 63)).toBeLessThan(10);
    expect(pixel(191, 319)).toBeLessThan(10);
    expect(pixel(319, 319)).toBeLessThan(10);
  });

  function framesOf(frames: Record<number, { width: number; height: number; rgb: readonly number[] }>) {
    return handlerFor(async (_action, params) => {
      const { photo_id } = params as { photo_id: number };
      const { width, height, rgb } = frames[photo_id];
      const data = Buffer.alloc(width * height * 4, 255);
      for (let at = 0; at < data.length; at += 4) data.set(rgb, at);
      const reply = privateReply(await jpegOfPixels({ width, height, data }), width, height);
      return {
        id: 'r',
        result: {
          data: {
            ...(reply.result?.data as object),
            photo_id: String(photo_id),
          },
        },
      };
    });
  }

  async function sheetPixels(response: Awaited<ReturnType<ReturnType<typeof handlerFor>['handler']>>) {
    const image = response.content[1];
    if (image.type !== 'image') throw new Error('No sheet JPEG');
    const { data, width } = await pixelsOf(Buffer.from(image.data, 'base64'));
    return (x: number, y: number) => Array.from(data.subarray((width * y + x) * 4, (width * y + x) * 4 + 3));
  }

  it('centres a render smaller than its cell at its own size instead of enlarging it', async () => {
    const { handler } = framesOf({
      7: { width: 40, height: 20, rgb: [200, 200, 200] },
    });
    const pixel = await sheetPixels(await handler('render_photo', { photo_ids: [7], size: 127, sheet: true }));
    for (const [x, y] of [
      [45, 63],
      [80, 63],
      [63, 55],
      [63, 70],
    ]) {
      expect(pixel(x, y)[0], `inside at ${x},${y}`).toBeGreaterThan(190);
    }
    for (const [x, y] of [
      [40, 63],
      [85, 63],
      [63, 50],
      [63, 75],
    ]) {
      expect(pixel(x, y)[0], `outside at ${x},${y}`).toBeLessThan(10);
    }
  });

  it('keeps all three channels of a red and a blue frame at their cell centres', async () => {
    const { handler } = framesOf({
      1: { width: 128, height: 128, rgb: [255, 0, 0] },
      2: { width: 128, height: 128, rgb: [0, 0, 255] },
    });
    const pixel = await sheetPixels(
      await handler('render_photo', {
        photo_ids: [1, 2],
        size: 255,
        sheet: true,
      }),
    );
    for (const [x, expected] of [
      [63, [255, 0, 0]],
      [191, [0, 0, 255]],
    ] as const) {
      pixel(x, 63).forEach((level, channel) =>
        expect(Math.abs(level - expected[channel]), `cell at ${x}, channel ${channel}: ${level}`).toBeLessThan(6),
      );
    }
  });

  it('keeps a numbered blank on a sheet between two variants and names the temporary copy route', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () => {
      if (calls.length === 1) return NEEDS_COPY;
      if (calls.length === 2) return source(renderedFile(file));
      if (calls.length === 3)
        return {
          id: 'r',
          result: { failed: [{ photo_id: '914', reason: 'unavailable' }] },
        };
      return privateReply(file);
    });
    const response = await handler('render_photo', {
      photo_ids: ['/p/a.arw'],
      size: 255,
      sheet: true,
      variants: [{ label: 'saved' }, { label: 'b' }, { label: 'c' }],
    });
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'partial',
      failed: [{ photo_id: '914', label: 'b', reason: 'unavailable' }],
      warnings: ['saved: ' + DEFAULT_FILL],
      data: {
        cells: [
          {
            index: 1,
            label: 'saved',
            photo_id: '914',
            file_name: 'a.arw',
            route: 'temporary_copy',
            left_on_photo: [],
          },
          { index: 2, label: 'b', photo_id: '914' },
          {
            index: 3,
            label: 'c',
            photo_id: '914',
            file_name: 'a.arw',
            route: 'private',
          },
        ],
      },
    });
    const image = response.content[1];
    if (image.type !== 'image') throw new Error('No sheet JPEG');
    const { data, width } = await pixelsOf(Buffer.from(image.data, 'base64'));
    expect(data[(width * 3 + 131) * 4]).toBeGreaterThan(220);
    expect(data[(width * 63 + 191) * 4]).toBeLessThan(10);
    expect(data[(width * 191 + 63) * 4]).toBeGreaterThan(10);
  });

  it.each([
    ['failed', 'partial'],
    ['unknown', 'unknown'],
  ] as const)('fills a sheet cell from a temporary copy when cleanup is %s', async (key, outcome) => {
    const jpeg = await jpegOfPixels({
      width: 128,
      height: 128,
      data: Buffer.alloc(128 * 128 * 4, 185),
    });
    const path = renderedFile(jpeg);
    const issue = {
      photo_id: '914',
      copy_photo_id: '915',
      reason: 'Check copy 915',
    };
    const { handler, calls } = handlerFor(async (action) => {
      if (action === 'render_saved')
        return {
          id: 'p',
          result: {
            data: { photo_id: '914', needs_copy: true },
            warnings: [DEFAULT_FILL],
          },
        };
      return source(path, {
        [key]: [issue],
        warnings: ['Check the catalog'],
      });
    });
    const response = await handler('render_photo', {
      photo_ids: ['/p/a.arw'],
      size: 127,
      sheet: true,
      develop: { settings: { Exposure2012: 1 } },
    });
    expect(calls.map(([action]) => action)).toEqual(['render_saved', 'render_copy']);
    expect(calls[1][1]).toMatchObject({
      sheet: true,
      photo_id: '914',
      develop: { settings: { Exposure2012: 1 } },
    });
    expect(envelopeOf(response)).toMatchObject({
      outcome,
      [key]: [issue],
      warnings: [DEFAULT_FILL, 'Check the catalog'],
      data: {
        width: 127,
        height: 127,
        cells: [
          {
            index: 1,
            photo_id: '914',
            file_name: 'a.arw',
            route: 'temporary_copy',
            left_on_photo: [],
          },
        ],
      },
    });
    expect(response.content).toHaveLength(2);
    const image = response.content[1];
    if (image.type !== 'image') throw new Error('No sheet JPEG');
    const pixels = await pixelsOf(Buffer.from(image.data, 'base64'));
    expect(Math.abs(pixels.data[(63 * pixels.width + 63) * 4] - 185)).toBeLessThan(6);
    expect(existsSync(dirname(path))).toBe(false);
  });

  it.each([true, false])(
    'keeps a failed copy without inventing pixels on a sheet with a saved frame: %s',
    async (withSaved) => {
      const file = await jpegOf(48, 32);
      const issue = {
        photo_id: '914',
        copy_photo_id: '915',
        reason: 'Copy 915 left in the catalog',
      };
      const { handler } = handlerFor(async (action) =>
        action === 'render_saved'
          ? privateReply(file)
          : {
              id: 'c',
              result: {
                data: {
                  photo_id: '914',
                  copy_photo_id: '915',
                  route: 'temporary_copy',
                  left_on_photo: [],
                },
                failed: [issue],
              },
            },
      );
      const response = await handler('render_photo', {
        photo_ids: [914],
        size: 255,
        sheet: true,
        ...(withSaved
          ? {
              variants: [{ label: 'saved' }, { label: 'trial', auto_tone: true }],
            }
          : { develop: { auto_tone: true } }),
      });
      if (!withSaved) {
        expect(response.content).toHaveLength(1);
        expect(envelopeOf(response)).toMatchObject({
          outcome: 'partial',
          failed: [issue],
          data: { cells: [{ index: 1, photo_id: '914' }] },
        });
        return;
      }
      expect(envelopeOf(response)).toMatchObject({
        outcome: 'partial',
        failed: [{ ...issue, label: 'trial' }],
        data: {
          cells: [
            { index: 1, label: 'saved', route: 'private' },
            { index: 2, label: 'trial', photo_id: '914' },
          ],
        },
      });
      const image = response.content[1];
      if (image.type !== 'image') throw new Error('No sheet JPEG');
      const { data, width } = await pixelsOf(Buffer.from(image.data, 'base64'));
      expect(data[(width * 63 + 191) * 4]).toBeLessThan(10);
      expect(data[(width * 3 + 131) * 4]).toBeGreaterThan(220);
    },
  );

  it('keeps the original identity and route if composing a single sheet from a temporary copy fails', async () => {
    const path = renderedFile(await jpegOf(48, 32));
    const { handler } = handlerFor(copied(path));
    const real = await vi.importActual<typeof WasiCommand>('../../src/catalog/wasi-command.js');
    vi.mocked(runWasiCommand)
      .mockImplementationOnce(real.runWasiCommand)
      .mockImplementationOnce(() => {
        throw new Error('codec interrupted');
      });
    const response = await handler('render_photo', {
      photo_ids: ['/p/a.arw'],
      sheet: true,
    });
    expect(response.content).toHaveLength(1);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'partial',
      error: 'Could not compose the sheet: codec interrupted',
      data: {
        cells: [
          {
            index: 1,
            photo_id: '914',
            file_name: 'a.arw',
            route: 'temporary_copy',
            left_on_photo: [],
          },
        ],
      },
    });
    expect(existsSync(path)).toBe(false);
  });

  it('reserves only one image for a sheet of twenty maximum-size renders', async () => {
    const file = paddedJpeg(await jpegOf(48, 32), 3670016);
    const { handler, calls } = handlerFor(async () => privateReply(file));
    const response = await withinReplyLimit(handler, isReadOnlyTool)('render_photo', {
      photo_ids: twenty,
      sheet: true,
      size: 64,
    });
    expect(calls).toHaveLength(20);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'done',
      data: { width: 64, height: 51 },
    });
    expect(response.content).toHaveLength(2);
    const image = response.content[1];
    if (image.type !== 'image') throw new Error('No sheet JPEG');
    const pixels = await pixelsOf(Buffer.from(image.data, 'base64'));
    for (const [x, y, mask] of [
      [27, 14, '111101111101111'],
      [40, 14, '111101111001111'],
      [53, 14, '010110010010111'],
      [57, 14, '111101101101111'],
      [53, 40, '111001111100111'],
      [57, 40, '111101101101111'],
    ] as const) {
      expect(digitMask(pixels, x, y, 1), `digit at ${x},${y}`).toBe(mask);
    }
  });

  it.each([
    [3670016, 7, [8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]],
    [300000, 20, undefined],
  ] as const)('reserves a full JPEG before each photo with %i byte renders', async (bytes, count, remaining) => {
    const file = paddedJpeg(await jpegOf(48, 32), bytes);
    expect(file.length).toBe(bytes);
    const { handler, calls } = handlerFor(async (_action, params) => {
      const reply = privateReply(file);
      return {
        id: 'r',
        result: {
          data: {
            ...(reply.result?.data as object),
            photo_id: String((params as { photo_id: number }).photo_id),
          },
        },
      };
    });
    const response = await withinReplyLimit(handler, isReadOnlyTool)('render_photo', { photo_ids: twenty });
    expect(calls.map(([, params]) => (params as { photo_id: number }).photo_id)).toEqual(twenty.slice(0, count));
    const envelope = envelopeOf(response);
    expect(envelope.outcome).toBe(remaining ? 'partial' : 'done');
    expect(envelope.remaining).toEqual(remaining);
    expect(response.content).toHaveLength(count + 1);
    expect(Buffer.byteLength(JSON.stringify(response))).toBeLessThan(36350636);
    expect(envelope.data).toMatchObject({
      results: expect.arrayContaining([expect.objectContaining({ photo_id: '1', image_index: 1 })]) as unknown,
    });
  });

  it('reserves by variant and leaves the eighth label untouched', async () => {
    const file = paddedJpeg(await jpegOf(48, 32), 3670016);
    const { handler, calls } = handlerFor(async () => privateReply(file));
    const variants = ['base', 'b', 'c', 'd', 'e', 'f', 'g', 'last'].map((label) => ({ label }));
    const response = await withinReplyLimit(handler, isReadOnlyTool)('render_photo', { photo_ids: [914], variants });
    expect(calls).toHaveLength(7);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'partial',
      remaining: ['last'],
    });
    expect(response.content).toHaveLength(8);
  });

  it.each(['As Shot', 'Auto'])('renders %s on a copy with and without Auto Tone', async (mode) => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async (action) =>
      action === 'render_saved'
        ? { id: 'p', result: { data: { photo_id: '914', needs_copy: true } } }
        : source(renderedFile(file)),
    );
    const settings = { WhiteBalance: mode };
    const result = envelopeOf(
      await handler('render_photo', {
        photo_ids: [914],
        variants: [
          { label: 'balance', settings },
          { label: 'both', settings, auto_tone: true },
        ],
      }),
    );
    expect(calls).toMatchObject([
      ['render_saved', { label: 'balance', develop: { settings } }],
      ['render_copy', { label: 'balance', photo_id: '914', develop: { settings } }],
      ['render_copy', { label: 'both', develop: { settings, auto_tone: true } }],
    ]);
    expect(result).toMatchObject({
      outcome: 'done',
      data: {
        results: [
          { label: 'balance', route: 'temporary_copy', image_index: 1 },
          { label: 'both', route: 'temporary_copy', image_index: 2 },
        ],
      },
    });
    expect(result.warnings).toBeUndefined();
  });

  it('sends one development per variant and uses a copy on a bad developed JPEG', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async (action, params) =>
      action === 'render_copy'
        ? source(renderedFile(file))
        : privateReply(file, (params as { label: string }).label === 'cool' ? 47 : 48),
    );
    const reply = await handler('render_photo', {
      photo_ids: [914],
      variants: [{ label: 'base' }, { label: 'cool', settings: { Temperature: 4800 } }],
    });
    expect(calls).toEqual([
      ['render_saved', { photo_id: 914, long_edge: 1728, tool: 'render_photo', label: 'base' }],
      [
        'render_saved',
        {
          photo_id: 914,
          long_edge: 1728,
          tool: 'render_photo',
          label: 'cool',
          develop: { settings: { Temperature: 4800 } },
        },
      ],
      [
        'render_copy',
        expect.objectContaining({
          photo_id: '914',
          label: 'cool',
          develop: { settings: { Temperature: 4800 } },
        }),
      ],
    ]);
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'done',
      warnings: ['cool: ' + DEFAULT_FILL],
      data: {
        results: [
          { label: 'base', route: 'private', image_index: 1 },
          { label: 'cool', route: 'temporary_copy', image_index: 2 },
        ],
      },
    });
  });

  it.each([
    ['failed', 'partial', 'left in the catalog'],
    ['unknown', 'unknown', 'removal unconfirmed'],
  ] as const)('keeps the image and copy id when cleanup is %s', async (key, outcome, detail) => {
    const path = renderedFile(await jpegOf(48, 32));
    const problem = {
      photo_id: '914',
      copy_photo_id: '915',
      reason: 'Copy 915 ' + detail,
    };
    const { handler, calls } = handlerFor(async () => source(path, { [key]: [problem] }));
    const response = await handler('render_photo', {
      photo_ids: [914],
      develop: { auto_tone: true },
    });
    expect(envelopeOf(response)).toMatchObject({
      outcome,
      [key]: [problem],
      data: { route: 'temporary_copy', photo_id: '914', left_on_photo: [] },
    });
    expect(response.content).toHaveLength(2);
    expect(calls.map(([action]) => action)).toEqual(['render_copy']);
    expect(existsSync(dirname(path))).toBe(false);
  });

  it.each([
    ['failed', false, 'partial', 'left in catalog'],
    ['unknown', false, 'unknown', 'removal unconfirmed'],
    ['removed', false, 'failed', ''],
    ['removed', true, 'unknown', ''],
  ] as const)('counts a broken file once (copy %s, sibling %s)', async (cleanup, retained, outcome, detail) => {
    const issue = {
      photo_id: '914',
      copy_photo_id: '915',
      reason: 'Copy 915 ' + detail,
    };
    const path = renderedFile(Buffer.from('broken'));
    const sibling = join(dirname(path), '.DS_Store');
    if (retained) writeFileSync(sibling, 'keep');
    const { handler } = handlerFor(async () => source(path, cleanup === 'removed' ? {} : { [cleanup]: [issue] }));
    const result = envelopeOf(
      await handler('render_photo', {
        photo_ids: [914],
        develop: { auto_tone: true },
      }),
    );
    expect(result.outcome).toBe(outcome);
    expect(existsSync(path)).toBe(false);
    expect(existsSync(dirname(path))).toBe(retained);
    if (retained) {
      expect(existsSync(sibling)).toBe(true);
      expect(result.error).toBe('1 failed; written before this stopped: ' + dirname(path));
      expect(result.warnings).toBeUndefined();
    }
    const key = cleanup === 'unknown' ? 'unknown' : 'failed';
    expect(result[key === 'unknown' ? 'failed' : 'unknown']).toBeUndefined();
    expect(result[key]).toEqual([
      {
        ...(cleanup === 'removed' ? { photo_id: '914' } : issue),
        reason:
          (cleanup === 'removed' ? '' : issue.reason + '; render failed: ') +
          'The decoder was given neither a JPEG nor a PNG.',
      },
    ]);
  });

  it('renders the next photo after the plug-in removed a failed copy rendition', async () => {
    const folder = renderFolder();
    const path = renderedFile(await jpegOf(48, 32));
    const error = 'Temporary copy 99 was removed. Render failed: render failed';
    const { handler, calls } = handlerFor(async (_action, params) =>
      (params as { photo_id: number }).photo_id === 913
        ? { id: 'c', error, effect: 'none', created_folders: [folder] }
        : source(path),
    );
    const reply = await handler('render_photo', {
      photo_ids: [913, 914],
      develop: { auto_tone: true },
    });
    expect(calls).toEqual([913, 914].map((photo_id) => ['render_copy', expect.objectContaining({ photo_id })]));
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'partial',
      failed: [{ photo_id: '913', reason: error }],
      data: {
        results: [{ photo_id: '914', route: 'temporary_copy', image_index: 1 }],
      },
    });
    expect(reply.content).toHaveLength(2);
    expect(existsSync(folder)).toBe(false);
    expect(existsSync(dirname(path))).toBe(false);
  });

  it('uses the resolved preset on a copy without trying a private render and stops before an unreserved unit', async () => {
    const { handler, calls } = handlerFor(async (action) =>
      action === 'prepare_renders'
        ? {
            id: 'p',
            result: {
              data: {
                rows: [
                  { photo_id: '914', copy: true },
                  { photo_id: '915', copy: true },
                ],
              },
            },
          }
        : { id: 'c', result: { remaining: ['914'] } },
    );
    const result = envelopeOf(
      await handler('render_photo', {
        photo_ids: [914, 915],
        develop: { preset: { preset_name: 'Masks' } },
      }),
    );
    expect(calls[1]).toMatchObject(['render_copy', { photo_id: '914', develop: { preset: { preset_name: 'Masks' } } }]);
    expect(result.remaining).toEqual([914, 915]);
    expect(calls).toHaveLength(2);
  });

  it.each([
    ['crop preflight', 'failed', 'crop tool'],
    ['not sent', 'failed', 'not sent'],
    ['lost', 'unknown', 'lost'],
    ['error only', 'unknown', 'after write'],
    ['rejected', 'failed', 'rejected'],
  ] as const)('keeps all first-action warnings on a %s copy fallback', async (failure, outcome, message) => {
    const { handler } = handlerFor(async (action) => {
      if (action === 'render_saved')
        return {
          id: 'p',
          result: {
            data: { photo_id: '914', needs_copy: true },
            warnings: ['AI check failed', DEFAULT_FILL],
          },
        };
      if (failure === 'not sent') throw new PluginNotSentError(message);
      if (failure === 'lost') throw new Error(message);
      if (failure === 'rejected')
        return {
          id: 'c',
          result: { failed: [{ photo_id: '914', reason: message }] },
        };
      return {
        id: 'c',
        error: message,
        effect: failure === 'crop preflight' ? 'none' : 'unknown',
      };
    });
    const result = envelopeOf(
      await handler('render_photo', {
        photo_ids: [914],
        develop: { settings: { Exposure2012: 1 } },
      }),
    );
    expect(result).toMatchObject({
      outcome,
      warnings: ['AI check failed', DEFAULT_FILL],
    });
    expect(JSON.stringify(result)).toContain(message);
  });

  it('warns once when the server rejects a developed JPEG and the copy cannot start', async () => {
    const file = await jpegOf(48, 32);
    const { handler } = handlerFor(async (action) => {
      if (action === 'render_saved') return privateReply(file, 47);
      throw new PluginNotSentError('not sent');
    });
    expect(
      envelopeOf(
        await handler('render_photo', {
          photo_ids: [914],
          develop: { settings: { Exposure2012: 1 } },
        }),
      ),
    ).toMatchObject({ outcome: 'failed', warnings: [DEFAULT_FILL] });
  });

  it('keeps the cold miss warning when there is no time for a copy', async () => {
    const { handler } = handlerFor(async (action) =>
      action === 'render_saved'
        ? {
            id: 'p',
            result: {
              data: { photo_id: '914', needs_copy: true },
              warnings: [DEFAULT_FILL],
            },
          }
        : { id: 'c', result: { remaining: ['914'] } },
    );
    const result = envelopeOf(
      await handler('render_photo', {
        photo_ids: [914],
        develop: { settings: { Exposure2012: 1 } },
      }),
    );
    expect(result).toMatchObject({
      remaining: [914],
      warnings: [DEFAULT_FILL],
    });
  });

  it('leaves the current variant and the suffix remaining when a dispatch is not sent', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () => {
      if (calls.length === 2) throw new PluginNotSentError('connection changed');
      return privateReply(file);
    });
    const reply = await handler('render_photo', {
      photo_ids: [914],
      variants: [{ label: 'base' }, { label: 'cool' }, { label: 'warm' }],
    });
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'partial',
      data: { results: [{ label: 'base' }] },
      remaining: ['cool', 'warm'],
    });
    expect(calls).toHaveLength(2);
  });

  it('does not retry a failed dispatch or skip over a plug-in time stop', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () => {
      if (calls.length === 1)
        return {
          id: 'r',
          result: { failed: [{ photo_id: '1', reason: 'missing preset' }] },
        };
      if (calls.length === 3) return { id: 'r', result: { remaining: [3] } };
      return privateReply(file);
    });
    const reply = await handler('render_photo', { photo_ids: [1, 914, 3, 4] });
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'partial',
      data: { results: [{ photo_id: '914', image_index: 1 }] },
      failed: [{ photo_id: '1', reason: 'missing preset' }],
      remaining: [3, 4],
    });
    expect(calls).toHaveLength(3);
  });

  it.each([
    [
      {
        variants: [
          { label: 'base' },
          {
            label: 'bad',
            settings: { WhiteBalance: 'Auto', IncrementalTint: 0 },
          },
        ],
      },
      'Custom',
    ],
    [{ develop: { settings: { CropLeft: 0.8, CropRight: 0.2 } } }, 'CropLeft'],
    [
      {
        variants: [{ label: 'base' }, { label: 'broken', settings: { CropTop: 0.8, CropBottom: 0.2 } }],
      },
      'CropTop',
    ],
    [{ develop: { settings: { Glow: 0.1, GlowStyle: 2 } } }, 'GlowStyle'],
    [
      {
        develop: {
          settings: {
            DefringePurpleHueLo: 50,
            DefringePurpleHueHi: 52,
            GrayMixerRed: 20,
          },
        },
      },
      'DefringePurpleHueHi',
    ],
  ] as const)('refuses self-contained contradictions before dispatch: %o', async (args, why) => {
    const { handler, calls } = handlerFor(async () => ({
      id: 'r',
      error: 'too late',
    }));
    const reply = await handler('render_photo', {
      photo_ids: [914],
      ...args,
    });
    expect(calls).toHaveLength(0);
    expect(envelopeOf(reply).error).toContain(why);
  });

  it('checks the last preset before acquiring the saved first variant', async () => {
    const { handler, calls } = handlerFor(async (action) =>
      action === 'prepare_renders'
        ? { id: 'p', error: 'Missing: Preset not found', effect: 'none' }
        : { id: 'r', error: 'already exported' },
    );
    const result = await handler('render_photo', {
      photo_ids: [914],
      variants: [{ label: 'base' }, { label: 'trial', preset: { preset_name: 'Missing' } }],
    });
    expect(calls.map(([action]) => action)).toEqual(['prepare_renders']);
    expect(calls[0][1]).toMatchObject({
      photo_ids: [914],
      developments: [{}, { preset: { preset_name: 'Missing' } }],
    });
    expect(envelopeOf(result).error).toContain('Missing');
  });

  it.each([
    [
      { GrayMixerRed: -40 },
      [{ key: 'ConvertToGrayscale', value: false }],
      'GrayMixer keys need ConvertToGrayscale true (Lightroom keeps them only on a black and white photo): set_treatment black_and_white first',
    ],
    [
      { GlowStyle: 2 },
      [{ key: 'Glow', value: 0 }],
      'GlowStyle needs Glow above 0 (Lightroom resets the style otherwise)',
    ],
    [{ CropLeft: 0.7 }, [{ key: 'CropRight', value: 0.5 }], 'CropLeft must be less than CropRight'],
  ] as const)(
    'fails the variant whose prepared companion breaks a rule and renders the other: %o',
    async (settings, companions, reason) => {
      const file = await jpegOf(48, 32);
      const { handler, calls } = handlerFor(async (action) =>
        action === 'prepare_renders'
          ? {
              id: 'p',
              result: {
                data: {
                  rows: [{ photo_id: '914' }, { photo_id: '914', companions }],
                },
              },
            }
          : privateReply(file),
      );
      const reply = envelopeOf(
        await handler('render_photo', {
          photo_ids: [914],
          variants: [{ label: 'base' }, { label: 'trial', settings }],
        }),
      );
      expect(calls.map(([action, params]) => [action, (params as { label?: string }).label])).toEqual([
        ['prepare_renders', undefined],
        ['render_saved', 'base'],
      ]);
      expect(reply).toMatchObject({
        outcome: 'partial',
        failed: [{ photo_id: '914', label: 'trial', reason }],
        data: { results: [{ label: 'base', route: 'private' }] },
      });
    },
  );

  it('preserves a single prepared path when the plug-in runs out of reserve', async () => {
    const { handler, calls } = handlerFor(async (action) =>
      action === 'prepare_renders'
        ? {
            id: 'p',
            result: { data: { rows: [{ photo_id: '7', base: { Glow: 32 } }] } },
          }
        : { id: 'r', result: { remaining: ['7'] } },
    );
    const reply = await handler('render_photo', {
      photo_ids: ['/a.cr3'],
      develop: { preset: { preset_name: 'Film' } },
    });
    expect(calls[1][1]).toMatchObject({ photo_id: '7' });
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'failed',
      remaining: ['/a.cr3'],
    });
  });

  it('keeps the checked Glow separate from edits when a queued write runs before rendering', async () => {
    let release!: () => void;
    const prepared = new Promise<void>((resolve) => {
      release = resolve;
    });
    const { handler, calls } = handlerFor(async (action) => {
      if (action === 'prepare_renders') {
        await prepared;
        return {
          id: 'p',
          result: {
            data: {
              rows: [{ photo_id: '7', companions: [{ key: 'Glow', value: 32 }] }],
            },
          },
        };
      }
      if (action === 'write_develop_settings') return { id: 'w', result: { data: { photo_id: '7' } } };
      return { id: 'r', error: 'Glow changed', effect: 'none' };
    });
    const render = handler('render_photo', {
      photo_ids: [7],
      develop: { settings: { GlowStyle: 2 } },
    });
    await vi.waitFor(() => expect(calls).toHaveLength(1));
    const write = handler('set_develop_settings', {
      photo_ids: [7],
      settings: { Glow: 0, Exposure2012: 1 },
    });
    release();
    const [reply] = await Promise.all([render, write]);
    expect(calls.map(([action]) => action)).toEqual(['prepare_renders', 'write_develop_settings', 'render_saved']);
    expect(calls[1][1]).toMatchObject({
      settings: { Glow: 0, Exposure2012: 1 },
    });
    expect((calls[2][1] as { develop: unknown }).develop).toEqual({
      settings: { GlowStyle: 2 },
      companions: [{ key: 'Glow', value: 32 }],
    });
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'failed',
      error: 'Glow changed',
    });
  });

  it('uses the resolved preset and canonical identity when the preset supplies a valid companion', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async (action) =>
      action === 'prepare_renders'
        ? {
            id: 'p',
            result: {
              data: {
                rows: [
                  {
                    photo_id: '914',
                    base: { Glow: 32, Exposure2012: 1 },
                    companions: [{ key: 'Glow', value: 32 }],
                  },
                ],
              },
            },
          }
        : privateReply(file),
    );
    const reply = await handler('render_photo', {
      photo_ids: ['/a.cr3'],
      develop: { preset: { preset_name: 'Film' }, settings: { GlowStyle: 2 } },
    });
    expect(calls).toEqual([
      [
        'prepare_renders',
        {
          photo_ids: ['/a.cr3'],
          developments: [{ preset: { preset_name: 'Film' }, keys: ['Glow'] }],
        },
      ],
      [
        'render_saved',
        {
          photo_id: '914',
          long_edge: 1728,
          tool: 'render_photo',
          develop: {
            base: { Glow: 32, Exposure2012: 1 },
            settings: { GlowStyle: 2 },
            companions: [{ key: 'Glow', value: 32 }],
          },
        },
      ],
    ]);
    expect(envelopeOf(reply).outcome).toBe('done');
  });

  it('attributes the cold warning and reports rounded values by label', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () =>
      calls.length === 1 ? NEEDS_COPY : calls.length === 2 ? source(renderedFile(file)) : privateReply(file),
    );
    const reply = await handler('render_photo', {
      photo_ids: [914],
      variants: [{ label: 'base' }, { label: 'lift', settings: { Exposure2012: 0.126 } }],
    });
    expect(envelopeOf(reply).warnings).toEqual([
      'base: ' + DEFAULT_FILL,
      'lift: Rounded to the precision Lightroom keeps: Exposure2012 0.126 -> 0.13',
    ]);
    expect(calls[2][1]).toMatchObject({
      develop: { settings: { Exposure2012: 0.13 } },
    });
  });

  it('attributes warnings to the input when the render failed', async () => {
    const { handler } = handlerFor(async () => ({
      id: '1',
      result: {
        failed: [{ photo_id: '7', reason: 'locked' }],
        warnings: [DEFAULT_FILL],
      },
    }));
    expect(envelopeOf(await handler('render_photo', { photo_ids: [7, 8] })).warnings).toEqual([
      '7: ' + DEFAULT_FILL,
      '8: ' + DEFAULT_FILL,
    ]);
  });

  it('fails the photo whose preparation failed and renders the others on their usual route', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async (action) =>
      action === 'prepare_renders'
        ? {
            id: 'p',
            result: {
              data: {
                rows: [
                  { photo_id: '7', base: { Exposure2012: 1 } },
                  { photo_id: '8', failed: 'Glow is unavailable for photo 8' },
                  { photo_id: '9', base: { Exposure2012: 1 } },
                ],
              },
            },
          }
        : privateReply(file),
    );
    const reply = envelopeOf(
      await handler('render_photo', {
        photo_ids: [7, 8, 9],
        develop: { preset: { preset_name: 'Film' } },
      }),
    );
    expect(calls.map(([action, params]) => [action, (params as { photo_id?: string }).photo_id])).toEqual([
      ['prepare_renders', undefined],
      ['render_saved', '7'],
      ['render_saved', '9'],
    ]);
    expect(reply).toMatchObject({
      outcome: 'partial',
      failed: [{ photo_id: '8', reason: 'Glow is unavailable for photo 8' }],
      data: { results: [{ route: 'private' }, { route: 'private' }] },
    });
  });

  it.each([
    [{ GlowStyle: 2 }, 'Glow', [30, 0, 40], 'GlowStyle needs Glow above 0 (Lightroom resets the style otherwise)'],
    [
      { GrayMixerRed: -40 },
      'ConvertToGrayscale',
      [true, false, true],
      'GrayMixer keys need ConvertToGrayscale true (Lightroom keeps them only on a black and white photo): set_treatment black_and_white first',
    ],
  ] as const)(
    'fails the photo whose stored companion breaks a rule and renders the others: %o',
    async (settings, key, values, reason) => {
      const file = await jpegOf(48, 32);
      const rows = ['7', '8', '9'].map((photo_id, index) => ({
        photo_id,
        companions: [{ key, value: values[index] }],
      }));
      const { handler, calls } = handlerFor(async (action) =>
        action === 'prepare_renders' ? { id: 'p', result: { data: { rows } } } : privateReply(file),
      );
      const reply = envelopeOf(
        await handler('render_photo', {
          photo_ids: [7, 8, 9],
          develop: { settings },
        }),
      );
      expect(calls.map(([action, params]) => [action, (params as { photo_id?: string }).photo_id])).toEqual([
        ['prepare_renders', undefined],
        ['render_saved', '7'],
        ['render_saved', '9'],
      ]);
      expect(reply).toMatchObject({
        outcome: 'partial',
        failed: [{ photo_id: '8', reason }],
        data: { results: [{ route: 'private' }, { route: 'private' }] },
      });
    },
  );

  it('lists a missing photo once for every variant combined', async () => {
    const { handler, calls } = handlerFor(async () => ({
      id: 'r',
      result: { not_found: [7] },
    }));
    const response = await handler('render_photo', {
      photo_ids: [7],
      variants: [{ label: 'a' }, { label: 'b' }],
    });
    expect(calls).toHaveLength(1);
    expect(envelopeOf(response)).toEqual({
      outcome: 'failed',
      not_found: [7],
      error: '1 not found',
    });
  });

  it('distinguishes a refused path and a sent path with a lost reply from catalog ids', async () => {
    const { handler, calls } = handlerFor(async () => {
      if (calls.length === 1) return { id: 'r', error: 'refused', effect: 'none' };
      throw new Error('lost');
    });
    const reply = await handler('render_photo', {
      photo_ids: ['/a.cr3', '/b.cr3'],
    });
    expect(envelopeOf(reply)).toMatchObject({
      failed: [{ path: '/a.cr3', reason: 'refused' }],
      unknown: [{ path: '/b.cr3', reason: 'lost' }],
    });
  });

  it("keeps the resolved photo id when the temporary copy's JPEG cannot be read", async () => {
    const path = renderedFile(Buffer.alloc(0));
    rmSync(path);
    const { handler } = handlerFor(copied(path));
    const result = envelopeOf(await handler('render_photo', { photo_ids: ['/a.cr3', '/b.cr3'] }));
    expect(result).toMatchObject({
      outcome: 'failed',
      failed: [
        {
          photo_id: '914',
          reason: expect.stringContaining('ENOENT') as unknown,
        },
        {
          photo_id: '914',
          reason: expect.stringContaining('ENOENT') as unknown,
        },
      ],
    });
    expect(existsSync(dirname(path))).toBe(false);
  });

  it('keeps the resolved id for an unsent copy fallback after a started private render', async () => {
    const file = await jpegOf(48, 32);
    const { handler } = handlerFor(async (action) => {
      if (action === 'render_saved') return privateReply(file, 47);
      throw new PluginNotSentError('copy not sent');
    });
    const result = envelopeOf(await handler('render_photo', { photo_ids: ['/a.cr3', '/b.cr3'] }));
    expect(result.failed).toEqual([
      { photo_id: '914', reason: 'copy not sent' },
      { photo_id: '914', reason: 'copy not sent' },
    ]);
    expect(result.remaining).toBeUndefined();
  });

  it('uses the catalog id when a fallback reply is lost after resolving a path', async () => {
    const file = await jpegOf(48, 32);
    const { handler } = handlerFor(async (action) => {
      if (action === 'render_saved') return privateReply(file, 47);
      throw new Error('lost after sending');
    });
    const reply = await handler('render_photo', {
      photo_ids: ['/a.cr3', '/b.cr3'],
    });
    expect(envelopeOf(reply)).toMatchObject({
      unknown: [{ photo_id: '914', reason: 'lost after sending' }],
      remaining: ['/b.cr3'],
    });
  });

  it('keeps an empty resolved preset on the temporary route even when the private JPEG fails', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async (action) =>
      action === 'prepare_renders'
        ? { id: 'p', result: { data: { rows: [{ photo_id: '914' }] } } }
        : action === 'render_saved'
          ? {
              id: 'r',
              result: {
                data: { photo_id: '914', needs_copy: true },
                warnings: [DEFAULT_FILL],
              },
            }
          : source(renderedFile(file)),
    );
    const result = envelopeOf(
      await handler('render_photo', {
        photo_ids: [914],
        develop: { preset: { preset_name: 'Empty' } },
      }),
    );
    expect(calls.map(([action]) => action)).toEqual(['prepare_renders', 'render_saved', 'render_copy']);
    expect(calls[2][1]).toMatchObject({
      develop: { preset: { preset_name: 'Empty' } },
    });
    expect(result).toMatchObject({ outcome: 'done', warnings: [DEFAULT_FILL] });
  });

  it('keeps completed work when a later sent render loses its reply', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () => {
      if (calls.length === 2) throw new PluginTimeoutError(61000, Promise.resolve());
      return privateReply(file);
    });
    const reply = await handler('render_photo', { photo_ids: [914, 2, 3] });
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'unknown',
      data: { results: [{ photo_id: '914' }] },
      unknown: [{ photo_id: '2' }],
      remaining: [3],
    });
    expect(calls).toHaveLength(2);
  });

  it('holds the export reserve before dispatch and reports the untouched suffix', async () => {
    const file = await jpegOf(48, 32);
    vi.useFakeTimers({ toFake: ['performance'] });
    try {
      const { handler, calls } = handlerFor(async (action) => {
        if (action === 'prepare_renders')
          return {
            id: 'p',
            result: {
              data: {
                rows: [
                  { photo_id: '914', base: { Exposure2012: 1 } },
                  { photo_id: '2', base: { Exposure2012: 1 } },
                  { photo_id: '3', base: { Exposure2012: 1 } },
                ],
              },
            },
          };
        vi.advanceTimersByTime(241000);
        return privateReply(file);
      });
      const reply = await handler('render_photo', {
        photo_ids: [914, 2, 3],
        develop: { preset: { preset_name: 'Film' } },
      });
      expect(calls.map(([action]) => action)).toEqual(['prepare_renders', 'render_saved']);
      expect(calls[0][1]).toMatchObject({
        developments: [{ preset: { preset_name: 'Film' } }],
      });
      expect(calls[1][1]).toMatchObject({
        develop: { base: { Exposure2012: 1 } },
      });
      expect(envelopeOf(reply)).toMatchObject({
        outcome: 'partial',
        remaining: [2, 3],
      });
    } finally {
      vi.useRealTimers();
    }
  });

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
    expect(response.content[1]).toEqual({
      type: 'image',
      mimeType: 'image/jpeg',
      data: file.toString('base64'),
    });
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
  ] as const)(
    'renders a temporary copy of the resolved photo once the private renderer returns %s',
    async (_what, invalid) => {
      const file = await jpegOf(48, 32);
      const path = renderedFile(file);
      const { handler, calls } = handlerFor(async (action) =>
        action === 'render_saved' ? invalid(file) : source(path),
      );
      const response = await handler('render_photo', {
        photo_ids: ['/p/a.arw'],
        size: 64,
      });
      expect(calls).toEqual([
        ['render_saved', { photo_id: '/p/a.arw', long_edge: 64, tool: 'render_photo' }],
        ['render_copy', { photo_id: '914', long_edge: 64, tool: 'render_photo', develop: {} }],
      ]);
      expect(envelopeOf(response)).toMatchObject({
        outcome: 'done',
        warnings: [DEFAULT_FILL],
        data: {
          route: 'temporary_copy',
          left_on_photo: [],
          width: 48,
          height: 32,
        },
      });
      expect(existsSync(dirname(path))).toBe(false);
    },
  );

  it('renders a saved-settings photo the private route still misses through a temporary copy, never exporting the original', async () => {
    const file = await jpegOf(48, 32);
    const path = renderedFile(file);
    const { handler, calls } = handlerFor(async (action) =>
      action === 'render_saved'
        ? {
            id: 'r',
            result: {
              data: { photo_id: '914', needs_copy: true },
              warnings: [DEFAULT_FILL],
            },
          }
        : source(path),
    );
    const response = await handler('render_photo', {
      photo_ids: ['/p/a.arw'],
      size: 64,
    });
    expect(calls).toEqual([
      ['render_saved', { photo_id: '/p/a.arw', long_edge: 64, tool: 'render_photo' }],
      ['render_copy', { photo_id: '914', long_edge: 64, tool: 'render_photo', develop: {} }],
    ]);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'done',
      warnings: [DEFAULT_FILL],
      data: { photo_id: '914', route: 'temporary_copy', left_on_photo: [] },
    });
  });

  it("takes the rendition's size from its JPEG header without decoding it", async () => {
    const file = await jpegOf(48, 32);
    const { handler } = handlerFor(copied(renderedFile(file)));
    vi.mocked(runWasiCommand).mockClear();

    const response = await handler('render_photo', {
      photo_ids: [914],
      size: 'review',
    });

    expect(runWasiCommand).not.toHaveBeenCalled();
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'done',
      data: { width: 48, height: 32 },
    });
  });

  it("keeps the plug-in's warnings beside the temporary copy's render", async () => {
    const checked = 'Could not check whether the AI settings of photo 7 are out of date: the query failed';
    const { handler } = handlerFor(copied(renderedFile(await jpegOf(48, 32)), { warnings: [checked] }));

    const envelope = envelopeOf(await handler('render_photo', { photo_ids: [914] }));

    expect(envelope).toMatchObject({
      outcome: 'done',
      data: { route: 'temporary_copy' },
    });
    expect(envelope.warnings).toEqual([DEFAULT_FILL, checked]);
  });

  it('fails a rendition cut inside its image data as its decoder does, with nothing left on the photo', async () => {
    const whole = await jpegOf(48, 32);
    const { handler } = handlerFor(copied(renderedFile(whole.subarray(0, whole.length - 30))));

    const response = await handler('render_photo', {
      photo_ids: [914],
      size: 'review',
    });

    expect(envelopeOf(response)).toMatchObject({
      outcome: 'failed',
      failed: [
        {
          photo_id: '914',
          reason: 'The JPEG image data cannot be decoded: failed to fill whole buffer.',
        },
      ],
    });
  });

  it("returns Lightroom's JPEG byte for byte with the canonical photo id and what the render left, and removes the folder", async () => {
    const file = await jpegOf(48, 32);
    const path = renderedFile(file);
    const { handler } = handlerFor(copied(path));

    const response = await handler('render_photo', {
      photo_ids: ['/p/a.arw'],
      size: 'review',
    });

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
        route: 'temporary_copy',
        left_on_photo: [],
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
      { id: 'r', error: 'Unknown action: render_copy', effect: 'none' },
      'failed',
      { error: 'Unknown action: render_copy' },
    ],
    [
      'the photo unknown after the export of its temporary copy started',
      {
        id: 'r',
        result: {
          unknown: [
            {
              photo_id: '914',
              reason: 'AI Updates Recommended: Cancel; written before this stopped: Export photo 9',
            },
          ],
        },
      },
      'unknown',
      {
        unknown: [
          {
            photo_id: '914',
            reason: 'AI Updates Recommended: Cancel; written before this stopped: Export photo 9',
          },
        ],
      },
    ],
    [
      'the refusal while another export runs',
      {
        id: 'r',
        error: 'export_photos is already running; wait for it to finish, then call again',
        effect: 'none',
      },
      'failed',
      {
        error: 'export_photos is already running; wait for it to finish, then call again',
      },
    ],
    [
      'the photo failed when its render left nothing',
      {
        id: 'r',
        result: {
          failed: [{ photo_id: '914', reason: 'Lightroom rendered no file' }],
        },
      },
      'failed',
      { failed: [{ photo_id: '914', reason: 'Lightroom rendered no file' }] },
    ],
  ])('answers %s as the plug-in classed it', async (_what, reply, outcome, expected) => {
    const { handler } = handlerFor(async (action) => (action === 'render_saved' ? NEEDS_COPY : reply));
    const envelope = envelopeOf(await handler('render_photo', { photo_ids: [914] }));
    expect(envelope.outcome).toBe(outcome);
    expect(envelope).toMatchObject(expected);
  });

  it('fails a rendition over the 3.5 MiB image limit, with nothing left on the photo, without re-encoding it', async () => {
    const file = paddedJpeg(await jpegOf(16, 16), 3.5 * 1024 * 1024 + 1);
    expect(file.length).toBeGreaterThan(3.5 * 1024 * 1024);
    const path = renderedFile(file);
    const { handler } = handlerFor(copied(path));
    const response = await handler('render_photo', {
      photo_ids: [914],
      size: 2048,
    });
    const envelope = envelopeOf(response);
    expect(envelope).toMatchObject({
      outcome: 'failed',
      failed: [
        {
          photo_id: '914',
          reason: `Lightroom's rendition is ${file.length} bytes, over the 3.5 MiB image limit; ask for a smaller size`,
        },
      ],
    });
    expect(response.content).toHaveLength(1);
  });

  it('declines a private JPEG over the cap before accepting its pixels', async () => {
    const file = await jpegOf(48, 32);
    const oversized = paddedJpeg(file, 3670017);
    const { handler, calls } = handlerFor(async (action) =>
      action === 'render_saved' ? privateReply(oversized) : source(renderedFile(file)),
    );
    const response = await handler('render_photo', { photo_ids: [914] });
    expect(calls.map(([action]) => action)).toEqual(['render_saved', 'render_copy']);
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'done',
      data: { route: 'temporary_copy' },
    });
  });

  it('keeps rendered images when a later failure has an oversized diagnostic', async () => {
    const file = await jpegOf(48, 32);
    const { handler, calls } = handlerFor(async () =>
      calls.length === 1 ? privateReply(file) : { id: 'r', error: 'failed ' + 'x'.repeat(36500000), effect: 'none' },
    );
    const response = await withinReplyLimit(handler, isReadOnlyTool)('render_photo', { photo_ids: [914, 2] });
    expect(envelopeOf(response)).toMatchObject({
      outcome: 'partial',
      failed: [
        {
          photo_id: '2',
          reason: expect.stringContaining('truncated') as unknown,
        },
      ],
    });
    expect(response.content).toHaveLength(2);
  });

  it('uses a reply that arrives after the call was cancelled', async () => {
    const file = await jpegOf(48, 32);
    const controller = new AbortController();
    const { handler } = handlerFor(async () => {
      controller.abort();
      return privateReply(file);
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
    const expected =
      outcome === 'failed'
        ? {
            outcome,
            error: '1 still to process (resend remaining); ' + error,
            remaining: [914],
          }
        : { outcome, error };
    expect(envelopeOf(await handler('render_photo', { photo_ids: [914] }))).toEqual(expected);
  });
});
