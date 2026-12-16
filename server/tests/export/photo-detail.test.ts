import { afterAll, describe, expect, it, vi } from 'vitest';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { envelopeOf } from '../helpers/envelope.js';
import { validateToolArgs } from '../helpers/validate.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { DETAIL_RENDER_FOLDER } from '../../src/tools/tool-result.js';
import { TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';
import { pixelBox } from '../../src/export/rendered-image.js';
import { jpegEncodingOf, jpegOfPixels, pixelsOf } from '../helpers/jpeg.js';
import { MAX_IMAGE_BYTES } from '../../src/export/preview-sizes.js';
import { PluginTimeoutError, type PluginResponse } from '../../src/bridge/dispatcher.js';

function quadrants(width: number, height: number) {
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      data[i] = x < width / 2 ? 255 : 0;
      data[i + 1] = y < height / 2 ? 255 : 0;
      data[i + 3] = 255;
    }
  }
  return { width, height, data };
}

const RENDERS = new Map(
  await Promise.all(
    [
      [64, 48],
      [256, 256],
      [300, 200],
    ].map(async ([width, height]) => [`${width}x${height}`, await jpegOfPixels(quadrants(width, height))] as const),
  ),
);

function render(width: number, height: number): Buffer {
  const jpeg = RENDERS.get(`${width}x${height}`);
  if (!jpeg) throw new Error(`No ${width}x${height} render`);
  return jpeg;
}

const tempRoots: string[] = [];
afterAll(() => tempRoots.splice(0).forEach((root) => rmSync(root, { recursive: true, force: true })));
function tempRoot(): string {
  const root = mkdtempSync(join(tmpdir(), 'lragent-detail-test-'));
  tempRoots.push(root);
  return root;
}

function renderedFile(contents: Buffer): string {
  const folder = join(tempRoot(), DETAIL_RENDER_FOLDER, 'call-1');
  mkdirSync(folder, { recursive: true });
  const file = join(folder, 'a.jpg');
  writeFileSync(file, contents);
  return file;
}

const exportReply = (
  path: string,
  created_folders: string[] | null = [dirname(path)],
  warnings?: string[],
): PluginResponse => ({
  id: 'r',
  ...(created_folders && { created_folders }),
  result: {
    data: {
      photo_id: '7',
      path,
      route: 'export',
      left_on_photo: ['one Export history step', 'the exported mark'],
    },
    warnings,
  },
});
function cropOf(width: number, height: number): PluginResponse {
  return {
    id: 'c',
    result: {
      data: {
        photo_id: '7',
        rectangle: { left: 0, top: 0, right: 1, bottom: 1 },
        angle: 0,
        size: { width, height },
      },
    },
  };
}

const LEFT = '; the render left one Export history step and the exported mark on the photo';
const posixOnly = process.platform === 'win32' ? it.skip : it;

function handlerFor(reply: PluginResponse, frame: PluginResponse = cropOf(64, 48)) {
  const calls: { action: string; params: unknown }[] = [];
  const call = async (action: string, params: unknown) => {
    calls.push({ action, params });
    return action === 'get_crop' ? frame : reply;
  };
  return {
    handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }),
    calls,
  };
}

describe('pixelBox', () => {
  it('places a box on whole pixels', () => {
    expect(pixelBox({ x: 2 / 7, y: 1 / 5, width: 3 / 7, height: 2 / 5 }, 7, 5)).toEqual({
      x: 2,
      y: 1,
      width: 3,
      height: 2,
    });
  });

  it('rounds a fractional box outward', () => {
    expect(pixelBox({ x: 0.15, y: 0.15, width: 0.2, height: 0.2 }, 10, 10)).toEqual({
      x: 1,
      y: 1,
      width: 3,
      height: 3,
    });
  });
});

const COULD_NOT_CHECK = 'Could not check whether the AI settings of photo 7 are out of date: the query failed';

const DETAIL_ARGS = {
  photo_ids: [7],
  regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
};

describe('get_photo_detail with and without plug-in warnings', () => {
  const tool = 'get_photo_detail';
  const args = DETAIL_ARGS;
  async function answer(contents: Buffer | null, warnings: string[] | undefined, folderStays: boolean) {
    const path = renderedFile(contents ?? Buffer.alloc(0));
    if (contents === null) rmSync(path);
    const base = dirname(dirname(path));
    if (folderStays) chmodSync(base, 0o555);
    try {
      const { handler } = handlerFor(exportReply(path, [dirname(path)], warnings));
      return {
        envelope: envelopeOf(await handler(tool, args)),
        folder: dirname(path),
      };
    } finally {
      if (folderStays) chmodSync(base, 0o755);
    }
  }

  const folderWarning = (folder: string) => `Could not remove the render folder ${folder}`;

  for (const folderStays of [false, true]) {
    const test = folderStays ? posixOnly : it;
    const beside = folderStays ? ' beside the folder that stays' : '';

    test(`render_keeps_plugin_warnings: answers the same data and class with the warning${beside}`, async () => {
      const plain = await answer(render(64, 48), undefined, folderStays);
      const { envelope, folder } = await answer(render(64, 48), [COULD_NOT_CHECK], folderStays);

      expect(plain.envelope.outcome).toBe('done');
      expect(envelope.outcome).toBe('done');
      expect(envelope.data).toEqual(plain.envelope.data);
      expect(plain.envelope.warnings).toEqual(
        folderStays ? [expect.stringContaining(folderWarning(plain.folder))] : undefined,
      );
      expect(envelope.warnings).toEqual(
        folderStays ? [COULD_NOT_CHECK, expect.stringContaining(folderWarning(folder))] : [COULD_NOT_CHECK],
      );
    });

    test.each<[string, Buffer | null, RegExp]>([
      ['cannot be read', null, /^ENOENT/],
      ['has no frame header', Buffer.from('broken'), /^The JPEG has no frame header/],
    ])(
      `render_error_names_plugin_warnings: reports the cause and any warnings${beside} when the file %s`,
      async (_what, contents, cause) => {
        for (const warnings of [undefined, [COULD_NOT_CHECK]]) {
          const { envelope, folder } = await answer(contents, warnings, folderStays);
          const left = warnings ? `${LEFT}; ${COULD_NOT_CHECK}` : LEFT;
          expect(envelope.outcome).toBe('unknown');
          expect(envelope.error).toMatch(cause);
          expect(envelope.warnings).toBeUndefined();
          if (folderStays) {
            expect(envelope.error).toContain(`${left}; ${folderWarning(folder)}`);
          } else {
            expect(String(envelope.error).endsWith(left)).toBe(true);
            expect(existsSync(folder)).toBe(false);
          }
        }
      },
    );
  }
});

describe.each<[string, Record<string, unknown>]>([
  ['get_photo_detail', DETAIL_ARGS],
  ['render_photo', { photo_ids: [7] }],
])('%s with a plug-in reply without data', (tool, args) => {
  it('reply_without_data_is_unchanged: passes a refused photo and its warning through', async () => {
    const failed = [{ photo_id: '7', reason: 'AI settings are out of date' }];
    const { handler } = handlerFor({
      id: 'r',
      result: { failed, warnings: [COULD_NOT_CHECK] },
    });

    expect(envelopeOf(await handler(tool, args))).toMatchObject({
      outcome: 'failed',
      failed,
      warnings: [COULD_NOT_CHECK],
    });
  });
});

describe('temporary render folders', () => {
  const guide = { start: { x: 0.26, y: 0.12 }, end: { x: 0.22, y: 0.88 } };
  const guided = { photo_ids: [7], guides: [guide, guide] };

  it('cleans a plug-in reply by its ownership record regardless of the action', async () => {
    const base = join(tempRoot(), DETAIL_RENDER_FOLDER);
    const child = join(base, '3-4');
    mkdirSync(child, { recursive: true });
    const data = { catalog_name: 'example' };
    const { handler } = handlerFor({
      id: 'r',
      created_folders: [child],
      result: { data },
    });
    expect(envelopeOf(await handler('get_catalog_info', {}))).toEqual({
      outcome: 'done',
      data,
    });
    expect(existsSync(child)).toBe(false);
    expect(existsSync(base)).toBe(true);
  });

  it('settles an intermediate plug-in reply before the next request starts', async () => {
    const folder = join(tempRoot(), DETAIL_RENDER_FOLDER, '5-6');
    mkdirSync(folder, { recursive: true });
    const path = renderedFile(render(64, 48));
    let atNextRequest: boolean | undefined;
    const handler = createCallToolHandler({
      admitted: () => 0,
      dispatcher: {
        call: async (action) => {
          if (action === 'get_crop') return { ...cropOf(64, 48), created_folders: [folder] };
          atNextRequest = existsSync(folder);
          return exportReply(path);
        },
      },
    });
    const result = await handler('get_photo_detail', {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
    });
    expect(envelopeOf(result).outcome).toBe('done');
    expect(atNextRequest).toBe(false);
    expect(existsSync(dirname(path))).toBe(false);
  });

  it('removes both Guided Upright children and keeps the shared base and public data intact', async () => {
    const base = join(tempRoot(), DETAIL_RENDER_FOLDER);
    const first = join(base, '1-1');
    const second = join(base, '2-2');
    mkdirSync(first, { recursive: true });
    mkdirSync(second);
    const data = { photo_id: '7', exports: 2 };
    const { handler } = handlerFor({
      id: 'r',
      created_folders: [first, second],
      result: { data },
    });
    const response = await handler('apply_guided_upright', guided);
    expect(envelopeOf(response)).toEqual({ outcome: 'done', data });
    expect(existsSync(first)).toBe(false);
    expect(existsSync(second)).toBe(false);
    expect(existsSync(base)).toBe(true);
  });

  it.each(['hidden file', 'subdirectory'])('preserves a %s in a subject box folder', async (entry) => {
    const folder = join(tempRoot(), DETAIL_RENDER_FOLDER, '1-1');
    mkdirSync(folder, { recursive: true });
    const foreign = join(folder, entry === 'hidden file' ? '.DS_Store' : 'other');
    if (entry === 'hidden file') writeFileSync(foreign, 'keep');
    else mkdirSync(foreign);
    const data = { photo_id: '7', absent: 'no_sidecar' };
    const { handler } = handlerFor({
      id: 'r',
      created_folders: [folder],
      result: { data, warnings: ['first'] },
    });
    const reply = envelopeOf(await handler('get_subject_box', { photo_ids: [7] }));
    expect(existsSync(foreign)).toBe(true);
    expect(reply).toEqual({
      outcome: 'done',
      data,
      warnings: ['first', expect.stringContaining(folder)],
    });
  });

  it('reports only the retained child when Guided Upright fails after rendering', async () => {
    const base = join(tempRoot(), DETAIL_RENDER_FOLDER);
    const child = join(base, '1-1');
    mkdirSync(child, { recursive: true });
    const retained = join(base, '2-2');
    mkdirSync(retained);
    const foreign = join(retained, '.keep');
    writeFileSync(foreign, 'keep');
    const { handler } = handlerFor({
      id: 'r',
      created_folders: [child, retained],
      error: 'render failed',
      effect: 'unknown',
    });
    const reply = envelopeOf(await handler('apply_guided_upright', guided));
    expect(existsSync(child)).toBe(false);
    expect(existsSync(foreign)).toBe(true);
    expect(reply).toEqual({
      outcome: 'unknown',
      error: 'render failed; written before this stopped: ' + retained,
    });
  });

  it.each([false, true])(
    'keeps a refused detail photo failed and accounts for a retained directory (%s)',
    async (blocked) => {
      const base = join(tempRoot(), DETAIL_RENDER_FOLDER);
      const child = join(base, '1-1');
      mkdirSync(child, { recursive: true });
      if (blocked) writeFileSync(join(child, '.keep'), 'keep');
      const failed = [{ photo_id: '7', reason: 'session refused' }];
      const { handler } = handlerFor({
        id: 'r',
        created_folders: [child],
        result: { failed },
      });
      const response = await handler('get_photo_detail', {
        photo_ids: [7],
        regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
      });
      expect(existsSync(child)).toBe(blocked);
      expect(existsSync(base)).toBe(true);
      expect(envelopeOf(response)).toEqual({
        outcome: blocked ? 'unknown' : 'failed',
        failed,
        error: blocked ? '1 failed; written before this stopped: ' + child : '1 failed',
      });
    },
  );

  it('retains the directory in a batch when the first render leaves an unconfirmed file', async () => {
    const path = renderedFile(Buffer.from('unconfirmed'));
    const folder = dirname(path);
    const unknown = [{ photo_id: '7', reason: 'render lost' }];
    const { handler } = handlerFor({
      id: 'r',
      created_folders: [folder],
      result: { unknown },
    });
    const reply = envelopeOf(await handler('render_photo', { photo_ids: [7, 8] }));
    expect(existsSync(path)).toBe(true);
    expect(reply).toMatchObject({
      outcome: 'unknown',
      unknown,
      remaining: [8],
    });
    expect(reply.error).toContain(folder);
  });
});

describe('get_photo_detail', () => {
  it('accepts max_edge up to 2048 px', () => {
    const args = {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
    };
    expect(validateToolArgs('get_photo_detail', { ...args, max_edge: 2048 })).toBeNull();
    expect(validateToolArgs('get_photo_detail', { ...args, max_edge: 2049 })).toMatch(/max_edge.*2048/);
  });

  it('cuts each region at one rendered pixel per returned pixel, states the render, and removes the file', async () => {
    const path = renderedFile(render(64, 48));
    const { handler, calls } = handlerFor(exportReply(path));

    const response = await handler('get_photo_detail', {
      photo_ids: [7],
      regions: [
        { x: 0, y: 0, width: 0.5, height: 0.5 },
        { x: 0.5, y: 0.5, width: 0.5, height: 0.5 },
      ],
    });

    const envelope = envelopeOf(response);
    expect(envelope.outcome).toBe('done');
    expect(calls.map(({ action, params }) => [action, params])).toEqual([
      ['get_crop', { photo_ids: [7] }],
      ['render_source', { photo_id: 7, tool: 'get_photo_detail' }],
    ]);
    const data = envelope.data as {
      photo_id: string;
      render: unknown;
      regions: { box: unknown; image_index: number; jpeg_quality: number }[];
    };
    expect(data.photo_id).toBe('7');
    expect(data.render).toEqual({
      width: 64,
      height: 48,
      jpeg_quality: 100,
      color_space: 'sRGB',
      output_sharpening: 'off',
      source: 'export',
      left_on_photo: ['one Export history step', 'the exported mark'],
    });
    expect(data).not.toHaveProperty('crop_jpeg_quality');
    expect(data.regions.map((region) => region.jpeg_quality)).toEqual([95, 95]);
    expect(data.regions.map((region) => region.box)).toEqual([
      { x: 0, y: 0, width: 32, height: 24 },
      { x: 32, y: 24, width: 32, height: 24 },
    ]);
    expect(data.regions.map((region) => region.image_index)).toEqual([1, 2]);
    const images = response.content.slice(1) as { data: string }[];
    expect(images).toHaveLength(2);
    const first = await pixelsOf(Buffer.from(images[0].data, 'base64'));
    expect([first.width, first.height]).toEqual([32, 24]);
    expect(existsSync(path)).toBe(false);
  });

  it('removes the folder the plug-in rendered into for this call and nothing beside it', async () => {
    const base = join(tempRoot(), 'lightroom-agent-detail');
    const own = join(base, 'call-1');
    const other = join(base, 'call-2');
    mkdirSync(own, { recursive: true });
    mkdirSync(other, { recursive: true });
    const path = join(own, 'a.jpg');
    writeFileSync(path, render(64, 48));
    writeFileSync(join(other, 'b.jpg'), 'x');
    const { handler } = handlerFor(exportReply(path));
    await handler('get_photo_detail', {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
    });
    expect(existsSync(own)).toBe(false);
    expect(existsSync(join(other, 'b.jpg'))).toBe(true);
  });

  async function cleanupReply(path: string, created: string[] | null) {
    const { handler } = handlerFor(exportReply(path, created));
    const response = await handler('get_photo_detail', {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
    });
    const envelope = envelopeOf(response);
    expect(envelope.outcome).toBe('done');
    return envelope.warnings;
  }

  it.each(['no ownership', 'another folder'])('preserves a render directory with %s reported', async (scenario) => {
    const path = renderedFile(render(64, 48));
    const user = join(dirname(path), 'user.jpg');
    writeFileSync(user, 'keep');
    const warnings = await cleanupReply(
      path,
      scenario === 'no ownership' ? null : [join(dirname(dirname(path)), 'other')],
    );
    expect(warnings).toEqual([expect.stringContaining(path)]);
    expect(existsSync(user)).toBe(true);
    expect(existsSync(path)).toBe(true);
  });

  it('keeps a foreign file and warns only for the retained child', async () => {
    const path = renderedFile(render(64, 48));
    const folder = dirname(path);
    const user = join(folder, 'user.jpg');
    writeFileSync(user, 'keep');
    const warnings = await cleanupReply(path, [folder]);
    expect(existsSync(user)).toBe(true);
    expect(existsSync(path)).toBe(false);
    expect(warnings).toEqual([expect.stringContaining(folder)]);
  });

  it('never removes the shared base even if it appears in the ownership list', async () => {
    const path = renderedFile(render(64, 48));
    const folder = dirname(path);
    const base = dirname(folder);
    await cleanupReply(path, [base, folder]);
    expect(existsSync(folder)).toBe(false);
    expect(existsSync(base)).toBe(true);
  });

  it('removes nothing when the plug-in names a path outside a render folder', async () => {
    const path = join(tempRoot(), 'a.jpg');
    writeFileSync(path, render(64, 48));
    const { handler } = handlerFor(exportReply(path));
    await handler('get_photo_detail', {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
    });
    expect(existsSync(path)).toBe(true);
  });

  it('refuses a region over max_edge before rendering, against the cropped frame, with nothing left on the photo', async () => {
    const { handler, calls } = handlerFor({ id: 'r', result: {} }, cropOf(300, 200));

    const response = await handler('get_photo_detail', {
      photo_ids: [7],
      max_edge: 128,
      regions: [
        { x: 0, y: 0, width: 0.2, height: 0.2 },
        { x: 0, y: 0, width: 1, height: 0.5 },
      ],
    });

    expect(envelopeOf(response)).toEqual({
      outcome: 'failed',
      error:
        'region 2 is 300x100 px, over max_edge 128; this photo allows regions up to width 0.4233 and height 0.635 (cropped frame 300x200); nothing was rendered',
    });
    expect(calls.map(({ action }) => action)).toEqual(['get_crop']);
  });

  it('fit clamp leaves a region whose box is exactly max_edge as it is and shrinks only the axis over it', async () => {
    const path = renderedFile(render(256, 256));
    const { handler } = handlerFor(exportReply(path), cropOf(256, 256));

    const envelope = envelopeOf(
      await handler('get_photo_detail', {
        photo_ids: [7],
        max_edge: 128,
        fit: 'clamp',
        regions: [
          { x: 0.25, y: 0.25, width: 0.5, height: 0.25 },
          { x: 0, y: 0.25, width: 1, height: 0.5 },
        ],
      }),
    );

    expect(envelope.outcome).toBe('done');
    const regions = (
      envelope.data as {
        regions: { box: unknown; clamped_region?: Record<string, number> }[];
      }
    ).regions;
    expect(regions[0]).not.toHaveProperty('clamped_region');
    expect(regions[0].box).toEqual({ x: 64, y: 64, width: 128, height: 64 });
    expect(regions[1].clamped_region).toEqual({
      x: (1 - 127 / 256) / 2,
      y: 0.25,
      width: 127 / 256,
      height: 0.5,
    });
  });

  it('fit clamp shrinks a region over max_edge to the largest allowed size around its centre', async () => {
    const path = renderedFile(render(300, 200));
    const { handler, calls } = handlerFor(exportReply(path), cropOf(300, 200));

    const envelope = envelopeOf(
      await handler('get_photo_detail', {
        photo_ids: [7],
        max_edge: 128,
        fit: 'clamp',
        regions: [
          { x: 0, y: 0, width: 0.2, height: 0.2 },
          { x: 0, y: 0, width: 1, height: 0.5 },
        ],
      }),
    );

    expect(envelope.outcome).toBe('done');
    expect(calls.map(({ action }) => action)).toEqual(['get_crop', 'render_source']);
    const regions = (
      envelope.data as {
        regions: { box: unknown; clamped_region?: Record<string, number> }[];
      }
    ).regions;
    expect(regions.map((region) => region.box)).toEqual([
      { x: 0, y: 0, width: 60, height: 40 },
      { x: 86, y: 0, width: 128, height: 100 },
    ]);
    expect(regions[0].clamped_region).toBeUndefined();
    const clamped = regions[1].clamped_region ?? {};
    expect(clamped.width).toBeCloseTo(127 / 300, 10);
    expect(clamped.height).toBe(0.5);
    expect(clamped.x + clamped.width / 2).toBeCloseTo(0.5, 10);
    expect(clamped.y).toBe(0);
  });

  it.each<[string, () => Promise<PluginResponse>, string]>([
    [
      'an error answer',
      async () => ({
        id: 'c',
        error: 'attempt to index a nil value',
        effect: 'unknown',
      }),
      'attempt to index a nil value; nothing was written',
    ],
    [
      'a timeout',
      async () => {
        throw new PluginTimeoutError(30_000, Promise.resolve());
      },
      'Plugin response timeout (30s); nothing was written',
    ],
  ])(
    'answers get_crop failing with %s as failed with nothing written, and does not render',
    async (_name, crop, error) => {
      const calls: string[] = [];
      const call = async (action: string): Promise<PluginResponse> => {
        calls.push(action);
        return action === 'get_crop' ? crop() : { id: 'r', result: {} };
      };
      const handler = createCallToolHandler({
        admitted: () => 0,
        dispatcher: { call },
      });

      const response = await handler('get_photo_detail', {
        photo_ids: [7],
        regions: [{ x: 0, y: 0, width: 1, height: 1 }],
      });

      expect(envelopeOf(response)).toEqual({ outcome: 'failed', error });
      expect(calls).toEqual(['get_crop']);
    },
  );

  it('suggests a region size that fits max_edge wherever the region starts', async () => {
    const { handler, calls } = handlerFor({ id: 'r', result: {} }, cropOf(6000, 4000));
    const refused = envelopeOf(
      await handler('get_photo_detail', {
        photo_ids: [7],
        regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
      }),
    );
    const suggested = /up to width ([\d.]+) and height ([\d.]+)/.exec(String(refused.error));
    expect(suggested).not.toBeNull();
    calls.length = 0;

    await handler('get_photo_detail', {
      photo_ids: [7],
      regions: [
        {
          x: 0.0168,
          y: 0.0251,
          width: Number(suggested?.[1]),
          height: Number(suggested?.[2]),
        },
      ],
    });

    expect(calls.map(({ action }) => action)).toEqual(['get_crop', 'render_source']);
  });

  it("hands the render only the time get_crop left of the tool's budget", async () => {
    vi.useFakeTimers();
    try {
      const path = renderedFile(render(64, 48));
      const timeouts: [string, number | undefined][] = [];
      const call = async (action: string, _params: unknown, timeoutMs?: number): Promise<PluginResponse> => {
        timeouts.push([action, timeoutMs]);
        if (action !== 'get_crop') return exportReply(path);
        vi.advanceTimersByTime(5_000);
        return cropOf(64, 48);
      };
      await createCallToolHandler({ admitted: () => 0, dispatcher: { call } })('get_photo_detail', {
        photo_ids: [7],
        regions: [{ x: 0, y: 0, width: 0.5, height: 0.5 }],
      });
      expect(timeouts).toEqual([
        ['get_crop', 300_000],
        ['render_source', 295_000],
      ]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('answers a render larger than the cropped frame predicted with the region over max_edge as unknown and removes the file', async () => {
    const path = renderedFile(render(300, 200));
    const { handler } = handlerFor(exportReply(path), cropOf(120, 80));

    const response = await handler('get_photo_detail', {
      photo_ids: [7],
      max_edge: 128,
      regions: [
        { x: 0, y: 0, width: 0.2, height: 0.2 },
        { x: 0, y: 0, width: 1, height: 0.5 },
      ],
    });

    const envelope = envelopeOf(response);
    expect(envelope.outcome).toBe('unknown');
    expect(envelope.error).toBe(
      `region 2 is 300x100 px, over max_edge 128; this photo allows regions up to width 0.4233 and height 0.635 (render 300x200)${LEFT}`,
    );
    expect(response.content).toHaveLength(1);
    expect(existsSync(path)).toBe(false);
  });

  it('answers a render that went wrong as unknown and an unknown photo as failed', async () => {
    const unknown = [
      {
        photo_id: '7',
        reason: 'AI Updates Recommended: Cancel; the photo may have gained one Export history step',
      },
    ];
    const rendered = handlerFor({ id: 'r', result: { unknown } });
    const renderEnvelope = envelopeOf(
      await rendered.handler('get_photo_detail', {
        photo_ids: [7],
        regions: [{ x: 0, y: 0, width: 1, height: 1 }],
      }),
    );
    expect(renderEnvelope.outcome).toBe('unknown');
    expect(renderEnvelope.unknown).toEqual(unknown);

    const missing = handlerFor({ id: 'r', result: {} }, { id: 'c', result: { not_found: [404] } });
    const missingEnvelope = envelopeOf(
      await missing.handler('get_photo_detail', {
        photo_ids: [7],
        regions: [{ x: 0, y: 0, width: 1, height: 1 }],
      }),
    );
    expect(missingEnvelope.outcome).toBe('failed');
    expect(missingEnvelope.not_found).toEqual([404]);
  });

  it('is not a read: hidden in read-only mode and published with what each call leaves on the photo', () => {
    const contract = TOOL_CONTRACTS.find((tool) => tool.name === 'get_photo_detail');
    expect(contract?.annotations.readOnlyHint).toBe(false);
    expect(contract?.description).toContain(
      'Each export adds one Export history step to the photo and marks it exported (a refused call adds neither)',
    );
  });

  it('rejects more than four regions and a region outside the frame before rendering', async () => {
    const { handler, calls } = handlerFor({ id: 'r', result: {} });
    const region = { x: 0, y: 0, width: 0.1, height: 0.1 };
    for (const regions of [[region, region, region, region, region], [{ x: 0.5, y: 0, width: 0.6, height: 0.1 }]]) {
      expect(envelopeOf(await handler('get_photo_detail', { photo_ids: [7], regions })).outcome).toBe('failed');
    }
    expect(calls).toHaveLength(0);
  });
});

describe('get_photo_detail byte limit', () => {
  function noise(width: number, height: number) {
    const data = new Uint8Array(width * height * 4);
    let seed = 7;
    for (let i = 0; i < data.length; i++) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      data[i] = seed >> 23;
    }
    return { width, height, data };
  }

  async function detail(file: Buffer, frame: number, regions: Record<string, number>[]) {
    const path = renderedFile(file);
    const { handler } = handlerFor(exportReply(path), cropOf(frame, frame));
    const response = await handler('get_photo_detail', {
      photo_ids: [7],
      max_edge: frame,
      regions,
    });
    const images = response.content.slice(1).map((block) => Buffer.from((block as { data: string }).data, 'base64'));
    return { envelope: envelopeOf(response), images };
  }

  it('returns a fitting region as a 4:4:4 JPEG at quality 95', async () => {
    const { envelope, images } = await detail(render(64, 48), 64, [{ x: 0, y: 0, width: 1, height: 1 }]);

    expect(envelope.outcome).toBe('done');
    expect((envelope.data as { regions: { jpeg_quality: number }[] }).regions[0].jpeg_quality).toBe(95);
    expect(images.map(jpegEncodingOf)).toEqual([
      {
        sampling: [
          { h: 1, v: 1 },
          { h: 1, v: 1 },
          { h: 1, v: 1 },
        ],
        quality: 95,
      },
    ]);
  });

  it('keeps a small region at quality 95 beside a large one stepped down to fit the byte limit, reporting each', async () => {
    const file = await jpegOfPixels(noise(1600, 1600));
    const { envelope, images } = await detail(file, 1600, [
      { x: 0, y: 0, width: 1, height: 1 },
      { x: 0, y: 0, width: 0.05, height: 0.05 },
    ]);

    expect(envelope.outcome).toBe('done');
    expect(envelope.data).not.toHaveProperty('crop_jpeg_quality');
    const [large, small] = (envelope.data as { regions: { jpeg_quality: number }[] }).regions.map(
      (region) => region.jpeg_quality,
    );
    expect(large).toBeLessThan(95);
    expect(small).toBe(95);
    expect(images.map((image) => jpegEncodingOf(image).quality)).toEqual([large, small]);
    for (const image of images) expect(image.length).toBeLessThanOrEqual(MAX_IMAGE_BYTES);
  }, 30_000);
});
