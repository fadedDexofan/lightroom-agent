import { describe, expect, it, vi } from 'vitest';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { dataOf, envelopeOf } from '../helpers/envelope.js';
import { validateToolArgs } from '../helpers/validate.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';
import { pluginCaller, type PluginResponse } from '../../src/bridge/dispatcher.js';
import type { PixelBox, RgbaImage } from '../../src/export/rendered-image.js';
import { decodedGrid, encodedCrops } from '../../src/catalog/image-codec.js';
import type * as Codec from '../../src/catalog/image-codec.js';
import { runWasiCommand } from '../../src/catalog/wasi-command.js';
import type * as WasiCommand from '../../src/catalog/wasi-command.js';
import { measures } from '../../src/catalog/image-measures.js';
import { photoStats } from '../../src/catalog/photo-stats.js';
import { decodeFixture, expectFixtureWithinDecoderTolerance, LIBJPEG_TURBO } from '../helpers/decoder-tolerance.js';
import { jpegEncodingOf, jpegOfPixels, midGreyJpeg, paddedJpeg, pixelsOf } from '../helpers/jpeg.js';
import { png } from '../helpers/reference-files.js';
import { MAX_IMAGE_BYTES } from '../../src/export/preview-sizes.js';
import { getPhotoDetail, MAX_DETAIL_EDGE } from '../../src/export/photo-detail.js';

vi.mock('../../src/catalog/image-codec.js', async (importOriginal) => {
  const codec = await importOriginal<typeof Codec>();
  return { ...codec, encodedCrops: vi.fn(codec.encodedCrops) };
});
vi.mock('../../src/catalog/wasi-command.js', async (importOriginal) => {
  const real = await importOriginal<typeof WasiCommand>();
  return { ...real, runWasiCommand: vi.fn(real.runWasiCommand) };
});

const codecCalls = () => vi.mocked(runWasiCommand).mock.calls.length;

function halvesPixels(width: number, height: number) {
  const data = Buffer.alloc(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const i = (y * width + x) * 4;
      data[i + (x < width / 2 ? 0 : 1)] = 255;
      data[i + 3] = 255;
    }
  }
  return { width, height, data };
}

function noisePixels(width: number, height: number) {
  const data = Buffer.alloc(width * height * 4);
  let seed = 7;
  for (let i = 0; i < data.length; i++) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    data[i] = seed >> 23;
  }
  return { width, height, data };
}

const FIXTURES = new Map(
  await Promise.all(
    [
      ...[
        [32, 16],
        [128, 64],
        [512, 256],
        [2400, 160],
      ].map(([width, height]) => ['halves', width, height, halvesPixels(width, height)] as const),
      ...[[256, 256]].map(([width, height]) => ['noise', width, height, noisePixels(width, height)] as const),
    ].map(
      async ([kind, width, height, pixels]) =>
        [`${kind} ${width}x${height}`, (await jpegOfPixels(pixels)).toString('base64')] as const,
    ),
  ),
);

function fixtureJpeg(kind: 'halves' | 'noise', width: number, height: number): string {
  const jpeg = FIXTURES.get(`${kind} ${width}x${height}`);
  if (!jpeg) throw new Error(`No ${kind} fixture of ${width}x${height}`);
  return jpeg;
}

const halves = (width: number, height: number) => fixtureJpeg('halves', width, height);
const noise = (width: number, height: number) => fixtureJpeg('noise', width, height);

const THREE_MIB_PREVIEW = paddedJpeg(Buffer.from(halves(32, 16), 'base64'), 3 * 1024 * 1024).toString('base64');

function rendered(image: string, photoId: number | string = 914): PluginResponse {
  return { id: 'preview', result: { data: { photo_id: photoId, image: { mime_type: 'image/jpeg', data: image } } } };
}

const OPEN_IN_DEVELOP_REASON = (id: number | string) =>
  `This tool takes no thumbnail of photo ${id} while it is the photo open in Develop: Lightroom's thumbnail there can be stale or an enlarged low-resolution copy`;
const WAY_OUT =
  ' To see the photo now, call render_photo, which tries a private render first. Its export fallback leaves one Export history step and the exported mark on the photo (not available in read-only mode). For the photo open in Develop, take one look before editing and one after, not one per step.';
function blockedInDevelop(id: number | string): PluginResponse {
  return {
    id: 'preview',
    result: {
      failed: [{ photo_id: String(id), reason: OPEN_IN_DEVELOP_REASON(id), cause: 'active_in_develop' } as never],
    },
  };
}

function makeHandler(response: PluginResponse = rendered(halves(32, 16))) {
  const call = vi.fn(async (_action: string, _args: unknown, _timeout?: number, _options?: unknown) => response);
  return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), call };
}

async function returnedImage(result: Awaited<ReturnType<ReturnType<typeof makeHandler>['handler']>>) {
  const image = result.content[1];
  if (image?.type !== 'image') throw new Error('Expected a JPEG');
  const encoded = Buffer.from(image.data, 'base64');
  return { encoded, decoded: await pixelsOf(encoded) };
}

it.each(['get_photo_preview', 'get_photo_previews', 'get_photo_preview_files'])(
  '%s accepts a preview up to 2000 px',
  (tool) => {
    expect(validateToolArgs(tool, { photo_ids: [914], size: 2000 })).toBeNull();
    expect(validateToolArgs(tool, { photo_ids: [914], size: 2001 })).toEqual(expect.stringMatching(/size.*2000/));
  },
);

describe('get_photo_preview', () => {
  it('passes through fitting JPEGs byte for byte and reads their size without decoding', async () => {
    const source = halves(32, 16);
    const { handler, call } = makeHandler(rendered(source));
    const before = codecCalls();
    const single = await handler('get_photo_preview', { photo_ids: [914], size: 1024 });
    expect(call).toHaveBeenCalledWith('render_preview', { photo_ids: [914], size: 1024 }, 30_000, undefined);
    const batch = await makeHandler(rendered(source)).handler('get_photo_previews', { photo_ids: [914], size: 1024 });
    expect(codecCalls()).toBe(before);
    const described = {
      photo_id: '914',
      requested_size: 1024,
      width: 32,
      height: 16,
      bytes: Buffer.from(source, 'base64').length,
      scaled_by_server: false,
    };
    expect(dataOf(single)).toEqual(described);
    expect(dataOf(batch)).toEqual({ previews: [{ ...described, image_index: 1 }] });
    expect([single.content[1], batch.content[1]]).toMatchObject([
      { type: 'image', data: source },
      { type: 'image', data: source },
    ]);
  });

  it('scales a preview larger than the requested edge down to that edge', async () => {
    const { handler } = makeHandler(rendered(halves(128, 64)));
    const result = await handler('get_photo_preview', { photo_ids: [914], size: 64 });
    const { encoded, decoded } = await returnedImage(result);
    expect([decoded.width, decoded.height]).toEqual([64, 32]);
    expect(dataOf(result)).toEqual({
      photo_id: '914',
      requested_size: 64,
      width: 64,
      height: 32,
      bytes: encoded.length,
      scaled_by_server: true,
    });
    const at = (x: number) => Array.from(decoded.data.subarray((16 * 64 + x) * 4, (16 * 64 + x) * 4 + 3));
    expect(at(8)[0]).toBeGreaterThan(250);
    expect(at(56)[1]).toBeGreaterThan(250);
  });

  it('brings a full-size JPEG over the byte limit within the edge and byte limits', async () => {
    const source = paddedJpeg(Buffer.from(halves(2400, 160), 'base64'), MAX_IMAGE_BYTES + 1).toString('base64');
    expect(Buffer.from(source, 'base64').length).toBeGreaterThan(MAX_IMAGE_BYTES);
    const { handler } = makeHandler(rendered(source));
    const result = await handler('get_photo_preview', { photo_ids: [914], size: 2000 });
    const { encoded, decoded } = await returnedImage(result);
    expect([decoded.width, decoded.height]).toEqual([2000, 133]);
    expect(encoded.length).toBeLessThanOrEqual(MAX_IMAGE_BYTES);
    expect(dataOf(result)).toMatchObject({ requested_size: 2000, width: 2000, height: 133, scaled_by_server: true });
  });

  it.each([
    [undefined, 864],
    ['cull', 864],
    ['review', 1728],
    [64, 64],
    [512.5, 512],
    [1024, 1024],
    [2000, 2000],
  ] as const)('asks Lightroom for size %s as edge %s and leaves the arguments as given', async (size, edge) => {
    const { handler, call } = makeHandler();
    const args = size === undefined ? { photo_ids: [914] } : { photo_ids: [914], size };
    await handler('get_photo_preview', args);
    expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual([
      ['render_preview', { photo_ids: [914], size: edge }],
    ]);
    expect(args).toEqual(size === undefined ? { photo_ids: [914] } : { photo_ids: [914], size });
  });

  it('answers a thumbnail Lightroom kept from Develop as failed, pointing to render_photo', async () => {
    const reason =
      "Lightroom's thumbnail of photo 914 was the copy it kept from Develop, which can predate the photo's latest edits, and the call's time ran out before a fresh one arrived";
    const { handler, call } = makeHandler({
      id: 'preview',
      result: { failed: [{ photo_id: '914', reason, cause: 'live_thumbnail' } as never] },
    });
    const envelope = envelopeOf(await handler('get_photo_preview', { photo_ids: [914] }));
    expect(envelope.outcome).toBe('failed');
    expect(envelope.failed).toEqual([
      {
        photo_id: '914',
        reason: `${reason}. To see the photo now, call render_photo, which tries a private render first. Its export fallback leaves one Export history step and the exported mark on the photo (not available in read-only mode).`,
      },
    ]);
    expect(call).toHaveBeenCalledTimes(1);
  });

  it('answers the photo open in Develop as failed with the way out, sending nothing more', async () => {
    const { handler, call } = makeHandler(blockedInDevelop(914));
    const envelope = envelopeOf(await handler('get_photo_preview', { photo_ids: [914] }));
    expect(envelope.outcome).toBe('failed');
    expect(envelope.failed).toEqual([{ photo_id: '914', reason: `${OPEN_IN_DEVELOP_REASON(914)}.${WAY_OUT}` }]);
    expect(call).toHaveBeenCalledTimes(1);
  });

  it('answers an image Lightroom could not render as failed for that photo', async () => {
    const { handler } = makeHandler({
      id: 'preview',
      result: { failed: [{ photo_id: '914', reason: 'Preview failed: file is offline' }] },
    });
    const result = await handler('get_photo_preview', { photo_ids: [914] });
    expect(envelopeOf(result)).toMatchObject({
      outcome: 'failed',
      failed: [{ photo_id: '914', reason: 'Preview failed: file is offline' }],
    });
  });
});

describe('a damaged preview', () => {
  it.each([
    [
      'cut inside its image data',
      (whole: Buffer) => whole.subarray(0, whole.length - 30),
      'The JPEG image data cannot be decoded: failed to fill whole buffer.',
    ],
    [
      'missing its end marker',
      (whole: Buffer) => whole.subarray(0, whole.length - 1),
      'The JPEG image data cannot be decoded: failed to fill whole buffer.',
    ],
  ])('answers a preview %s failed for that photo, as its decoder does', async (_case, damage, reason) => {
    const damaged = damage(Buffer.from(halves(32, 16), 'base64')).toString('base64');
    const result = await makeHandler(rendered(damaged)).handler('get_photo_preview', { photo_ids: [914], size: 1024 });
    expect(envelopeOf(result)).toMatchObject({ outcome: 'failed', failed: [{ photo_id: '914', reason }] });
  });

  it('takes the size of a whole preview followed by zero padding from its header', async () => {
    const padded = Buffer.concat([Buffer.from(halves(32, 16), 'base64'), Buffer.alloc(5)]);
    const before = codecCalls();
    const result = await makeHandler(rendered(padded.toString('base64'))).handler('get_photo_preview', {
      photo_ids: [914],
      size: 1024,
    });
    expect(codecCalls()).toBe(before);
    expect(dataOf(result)).toMatchObject({ width: 32, height: 16, bytes: padded.length });
  });
});

describe('get_photo_preview region', () => {
  it('requests a 2000 px cull source and returns its 800 px crop without resampling', async () => {
    const { handler, call } = makeHandler();
    call.mockImplementationOnce(async (_, args) => {
      const { size } = args as { size: number };
      return rendered(midGreyJpeg(size, size).toString('base64'));
    });
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      size: 'cull',
      region: { x: 0.3, y: 0.3, width: 0.4, height: 0.4 },
    });
    const { decoded } = await returnedImage(result);
    expect([decoded.width, decoded.height]).toEqual([800, 800]);
    expect(call).toHaveBeenCalledWith('render_preview', { photo_ids: [914], size: 2000 }, 30_000, undefined);
    expect(dataOf(result)).toMatchObject({ requested_size: 2000, width: 800, height: 800, scaled_by_server: false });
  });

  it('refuses a JPEG without a frame header before decoding it', async () => {
    const { handler } = makeHandler(rendered(Buffer.from([0xff, 0xd8, 0xff, 0xda, 0, 2]).toString('base64')));
    const before = codecCalls();
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0, y: 0, width: 0.5, height: 0.5 },
    });
    expect(envelopeOf(result)).toMatchObject({
      outcome: 'failed',
      failed: [{ photo_id: '914', reason: 'The JPEG has no frame header before its image data.' }],
    });
    expect(codecCalls()).toBe(before);
  });

  it('returns only the requested pixels and reports encoded dimensions and bytes', async () => {
    const { handler, call } = makeHandler();
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0.5, y: 0, width: 0.5, height: 0.5 },
    });

    expect(result.isError).toBeUndefined();
    expect(call).toHaveBeenCalledWith('render_preview', { photo_ids: [914], size: 1728 }, 30_000, undefined);
    const { encoded, decoded: cropped } = await returnedImage(result);
    expect([cropped.width, cropped.height]).toEqual([16, 8]);
    expect(dataOf(result)).toEqual({
      photo_id: '914',
      requested_size: 1728,
      width: 16,
      height: 8,
      bytes: encoded.length,
      scaled_by_server: false,
    });
    for (let i = 0; i < cropped.data.length; i += 4) {
      expect(cropped.data[i]).toBeLessThan(5);
      expect(cropped.data[i + 1]).toBeGreaterThan(250);
      expect(cropped.data[i + 2]).toBeLessThan(5);
    }
  });

  it('cuts the region from the larger source Lightroom supplies without resampling it', async () => {
    const { handler } = makeHandler(rendered(midGreyJpeg(2048, 1365).toString('base64')));
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      size: 'cull',
      region: { x: 0.3, y: 0.3, width: 0.4, height: 0.4 },
    });
    const { decoded } = await returnedImage(result);
    expect([decoded.width, decoded.height]).toEqual([820, 547]);
    expect(dataOf(result)).toMatchObject({ requested_size: 2000, width: 820, height: 547, scaled_by_server: false });
  });

  it('resamples a cut longer than the requested edge once, to that edge', async () => {
    const { handler } = makeHandler(rendered(halves(2400, 160)));
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      size: 'cull',
      region: { x: 0.5, y: 0, width: 0.5, height: 0.5 },
    });
    const { decoded } = await returnedImage(result);
    expect([decoded.width, decoded.height]).toEqual([864, 58]);
    expect(dataOf(result)).toMatchObject({ requested_size: 1728, width: 864, height: 58, scaled_by_server: true });
  });

  it.each([
    { size: undefined, expected: 2000 },
    { size: 64, expected: 640 },
    { size: 2000, expected: 2000 },
  ])('requests a larger source for a small region (size=$size)', async ({ size, expected }) => {
    const { handler, call } = makeHandler();
    await handler('get_photo_preview', {
      photo_ids: ['/photo.raw'],
      ...(size === undefined ? {} : { size }),
      region: { x: 0, y: 0, width: 0.1, height: 0.1 },
    });
    expect(call).toHaveBeenCalledWith(
      'render_preview',
      { photo_ids: ['/photo.raw'], size: expected },
      30_000,
      undefined,
    );
  });

  it.each([
    { size: 'cull', expected: 1728 },
    { size: 'review', expected: 2000 },
  ])('normalizes named size $size before applying region source scaling', async ({ size, expected }) => {
    const { handler, call } = makeHandler();
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      size,
      region: { x: 0, y: 0, width: 0.5, height: 0.5 },
    });
    expect(result.isError).toBeUndefined();
    expect(call).toHaveBeenCalledWith('render_preview', { photo_ids: [914], size: expected }, 30_000, undefined);
  });

  it('rounds a subpixel region outward to at least one pixel', async () => {
    const { handler } = makeHandler();
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0.999, y: 0.999, width: 0.001, height: 0.001 },
    });
    expect(result.isError).toBeUndefined();
    expect(dataOf(result)).toMatchObject({ width: 1, height: 1 });
  });

  it('returns a valid pixel when a positive region is smaller than floating-point spacing', async () => {
    const { handler } = makeHandler();
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0.5, y: 0.5, width: 1e-20, height: 1e-20 },
    });
    expect(result.isError).toBeUndefined();
    expect(dataOf(result)).toMatchObject({ width: 1, height: 1 });
    const { decoded } = await returnedImage(result);
    expect([decoded.width, decoded.height, decoded.data.length]).toEqual([1, 1, 4]);
  });

  it.each([
    {},
    { x: 0, y: 0, width: 0.2 },
    null,
    [],
    { x: 0, y: 0, width: 0, height: 1 },
    { x: 0, y: 0, width: 1, height: -0.1 },
    { x: -0.1, y: 0, width: 0.1, height: 1 },
    { x: 1, y: 0, width: 0.1, height: 1 },
    { x: 0.9, y: 0, width: 0.5, height: 1 },
    { x: 0, y: 0.9, width: 1, height: 0.5 },
    { x: 0, y: 0, width: 0.1, height: 1, extra: true },
  ])('rejects malformed or out-of-frame region %j before rendering', async (region) => {
    const { handler, call } = makeHandler();
    const result = await handler('get_photo_preview', { photo_ids: [914], region });
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toMatch(/region|extra/);
    expect(call).not.toHaveBeenCalled();
  });

  it('passes an unknown photo through as not_found instead of cropping nothing', async () => {
    const { handler } = makeHandler({ id: 'preview', result: { not_found: [914] } });
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0, y: 0, width: 0.1, height: 0.1 },
    });
    expect(envelopeOf(result)).toEqual({ outcome: 'failed', error: '1 not found', not_found: [914] });
  });

  it.each([
    { id: 'preview', result: { data: { photo_id: 914, image: { mime_type: 'image/png', data: 'broken' } } } },
    { id: 'preview', result: { data: { photo_id: 914, image: { mime_type: 'image/jpeg', data: 'broken' } } } },
    { id: 'preview', error: 'Photo not found: 914' },
  ])('returns an error without an image for unusable plugin response %j', async (response) => {
    for (const region of [undefined, { x: 0, y: 0, width: 0.1, height: 0.1 }]) {
      const { handler } = makeHandler(response);
      const result = await handler('get_photo_preview', { photo_ids: [914], ...(region ? { region } : {}) });
      expect(result.isError).toBe(true);
      expect(result.content).toHaveLength(1);
    }
  });
});

describe('get_photo_previews', () => {
  type Answer = (id: unknown) => PluginResponse;
  function batch(answer: Answer) {
    const call = vi.fn(async (_action: string, params: unknown, _timeout?: number, _options?: unknown) =>
      answer((params as { photo_ids: unknown[] }).photo_ids[0]),
    );
    return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), call };
  }
  const images = (result: Awaited<ReturnType<ReturnType<typeof batch>['handler']>>) =>
    Promise.all(
      result.content.slice(1).map((block) => {
        if (block.type !== 'image') throw new Error('Expected a JPEG');
        return pixelsOf(Buffer.from(block.data, 'base64'));
      }),
    );

  it('renders each photo in input order at the requested edge and maps it to its image', async () => {
    const source = halves(512, 256);
    const { handler, call } = batch((id) => rendered(source, id as number));
    const result = await handler('get_photo_previews', { photo_ids: [3, 1, 2] });
    expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual(
      [3, 1, 2].map((id) => ['render_preview', { photo_ids: [id], size: 256 }]),
    );
    const data = dataOf(result) as { previews: Record<string, unknown>[] };
    expect(
      data.previews.map(({ photo_id, image_index, width, height, scaled_by_server }) => [
        photo_id,
        image_index,
        width,
        height,
        scaled_by_server,
      ]),
    ).toEqual([
      ['3', 1, 256, 128, true],
      ['1', 2, 256, 128, true],
      ['2', 3, 256, 128, true],
    ]);
    expect((await images(result)).map(({ width, height }) => [width, height])).toEqual([
      [256, 128],
      [256, 128],
      [256, 128],
    ]);
  });

  it('takes the same named sizes as get_photo_preview', async () => {
    const source = halves(512, 256);
    const { handler, call } = batch((id) => rendered(source, id as number));
    await handler('get_photo_previews', { photo_ids: [1], size: 'cull' });
    await handler('get_photo_previews', { photo_ids: [1], size: 'review' });
    expect(call.mock.calls.map(([, params]) => (params as { size: number }).size)).toEqual([864, 1728]);
  });

  it('keeps the good images and lists unknown photos as not_found and unrenderable ones as failed', async () => {
    const { handler } = batch((id) => {
      if (id === 2) return { id: 'preview', result: { not_found: [2] } };
      if (id === 3)
        return { id: 'preview', result: { failed: [{ photo_id: '3', reason: 'Preview failed: file is offline' }] } };
      if (id === 4) return rendered(Buffer.from('broken').toString('base64'), 4);
      return rendered(halves(32, 16), id as number);
    });
    const result = await handler('get_photo_previews', { photo_ids: [1, 2, 3, 4, 5] });
    const envelope = envelopeOf(result);
    expect(envelope.outcome).toBe('partial');
    expect((envelope.data as { previews: { photo_id: string }[] }).previews.map((preview) => preview.photo_id)).toEqual(
      ['1', '5'],
    );
    expect(envelope.not_found).toEqual([2]);
    expect(envelope.failed).toEqual([
      { photo_id: '3', reason: 'Preview failed: file is offline' },
      { photo_id: '4', reason: expect.any(String) as unknown },
    ]);
    expect(await images(result)).toHaveLength(2);
  });

  it('leaves the photo that no longer fits the 8 MiB budget, and those after it, remaining', async () => {
    const source = THREE_MIB_PREVIEW;
    const bytes = Buffer.from(source, 'base64').length;
    expect(bytes).toBeLessThanOrEqual(MAX_IMAGE_BYTES);
    expect(3 * bytes).toBeGreaterThan(8 * 1024 * 1024);
    const { handler, call } = batch((id) => rendered(source, id as number));
    const result = await handler('get_photo_previews', { photo_ids: [1, 2, 3, 4], size: 2000 });
    const envelope = envelopeOf(result);
    expect((envelope.data as { previews: { bytes: number }[] }).previews.map((preview) => preview.bytes)).toEqual([
      bytes,
      bytes,
    ]);
    expect(envelope.remaining).toEqual([3, 4]);
    expect(envelope.failed).toBeUndefined();
    expect(call).toHaveBeenCalledTimes(3);
  });

  it('keeps a photo rendered across the 20 s deadline and leaves the unreached ones remaining', async () => {
    vi.useFakeTimers();
    try {
      const { handler, call } = batch((id) => {
        if (id === 2) vi.advanceTimersByTime(20_001);
        return rendered(halves(32, 16), id as number);
      });
      const envelope = envelopeOf(await handler('get_photo_previews', { photo_ids: [1, 2, 3, 4] }));
      expect(
        (envelope.data as { previews: { photo_id: string }[] }).previews.map((preview) => preview.photo_id),
      ).toEqual(['1', '2']);
      expect(envelope.remaining).toEqual([3, 4]);
      expect(call).toHaveBeenCalledTimes(2);
    } finally {
      vi.useRealTimers();
    }
  });

  it('lists a photo whose failure arrives at the deadline as remaining rather than failed', async () => {
    vi.useFakeTimers();
    try {
      const { handler, call } = batch((id) => {
        if (id !== 2) return rendered(halves(32, 16), id as number);
        vi.advanceTimersByTime(20_000);
        return {
          id: 'preview',
          result: { failed: [{ photo_id: '2', reason: "Preview not ready before the request's time ran out" }] },
        };
      });
      const envelope = envelopeOf(await handler('get_photo_previews', { photo_ids: [1, 2, 3] }));
      expect(envelope.remaining).toEqual([2, 3]);
      expect(envelope.failed).toBeUndefined();
      expect(call).toHaveBeenCalledTimes(2);
    } finally {
      vi.useRealTimers();
    }
  });

  it('hands each plug-in call only the time the batch has left', async () => {
    vi.useFakeTimers();
    try {
      const { handler, call } = batch((id) => {
        if (id === 1) vi.advanceTimersByTime(5_000);
        return rendered(halves(32, 16), id as number);
      });
      await handler('get_photo_previews', { photo_ids: [1, 2] });
      expect(call.mock.calls.map(([, , timeout]) => timeout)).toEqual([30_000, 25_000]);
    } finally {
      vi.useRealTimers();
    }
  });

  it.each<[string, PluginResponse, string]>([
    [
      'an error',
      { id: 'preview', error: 'attempt to call a nil value', effect: 'unknown' },
      'attempt to call a nil value',
    ],
    ['no preview', { id: 'preview', result: {} }, 'Plugin returned no preview'],
  ])('lists a photo the plug-in answered with %s as failed and goes on to the next', async (_name, answer, reason) => {
    const { handler, call } = batch((id) => (id === 2 ? answer : rendered(halves(32, 16), id as number)));
    const envelope = envelopeOf(await handler('get_photo_previews', { photo_ids: [1, 2, 3] }));
    expect((envelope.data as { previews: { photo_id: string }[] }).previews.map((preview) => preview.photo_id)).toEqual(
      ['1', '3'],
    );
    expect(envelope.failed).toEqual([{ photo_id: '2', reason }]);
    expect(envelope.remaining).toBeUndefined();
    expect(envelope.warnings).toBeUndefined();
    expect(call).toHaveBeenCalledTimes(3);
  });

  it('answers the photo open in Develop failed in input order and leaves remaining only what the byte budget stopped', async () => {
    const source = THREE_MIB_PREVIEW;
    const { handler } = batch((id) => (id === 7 ? blockedInDevelop(7) : rendered(source, id as number)));
    const envelope = envelopeOf(await handler('get_photo_previews', { photo_ids: [1, 7, 2, 3, 4], size: 2000 }));
    expect((envelope.data as { previews: { photo_id: string }[] }).previews.map((preview) => preview.photo_id)).toEqual(
      ['1', '2'],
    );
    expect(envelope.failed).toEqual([{ photo_id: '7', reason: `${OPEN_IN_DEVELOP_REASON(7)}.${WAY_OUT}` }]);
    expect(envelope.remaining).toEqual([3, 4]);
  });

  it('keeps the previews made when the plug-in call itself fails, leaving that photo and the rest remaining', async () => {
    const { handler } = batch((id) => {
      if (id === 2) throw new Error('Plugin request timed out');
      return rendered(halves(32, 16), id as number);
    });
    const envelope = envelopeOf(await handler('get_photo_previews', { photo_ids: [1, 2, 3] }));
    expect((envelope.data as { previews: { photo_id: string }[] }).previews.map((preview) => preview.photo_id)).toEqual(
      ['1'],
    );
    expect(envelope.remaining).toEqual([2, 3]);
    expect(envelope.error).toContain('Plugin request timed out');
    expect(envelope.warnings).toBeUndefined();
  });
});

describe('get_photo_preview_files', () => {
  function batch(answer: (id: unknown) => PluginResponse) {
    const call = vi.fn(async (_action: string, params: unknown, _timeout?: number, _options?: unknown) =>
      answer((params as { photo_ids: unknown[] }).photo_ids[0]),
    );
    return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), call };
  }
  type Written = { photo_id: string; path: string; bytes: number; width: number; height: number };
  const filesOf = (data: unknown) => (data as { folder: string; files: Written[] }).files;
  function withFolder(run: (folder: string) => Promise<void>) {
    return async () => {
      const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'preview-files-test-'));
      try {
        await run(folder);
      } finally {
        fs.rmSync(folder, { recursive: true, force: true });
      }
    };
  }

  it(
    'previews_written_to_files_answer_paths_and_sizes: each photo is one JPEG in the named folder, and the reply holds no image',
    withFolder(async (folder) => {
      const target = path.join(folder, 'cull');
      const { handler, call } = batch((id) => rendered(halves(512, 256), id as number));
      const result = await handler('get_photo_preview_files', { photo_ids: [3, 1], folder: target });
      expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual(
        [3, 1].map((id) => ['render_preview', { photo_ids: [id], size: 256 }]),
      );
      expect(result.content).toHaveLength(1);
      const envelope = envelopeOf(result);
      expect(envelope.outcome).toBe('done');
      expect((envelope.data as { folder: string }).folder).toBe(target);
      const files = filesOf(envelope.data);
      expect(files.map(({ photo_id, width, height }) => [photo_id, width, height])).toEqual([
        ['3', 256, 128],
        ['1', 256, 128],
      ]);
      for (const file of files) {
        expect(path.dirname(file.path)).toBe(target);
        const written = fs.readFileSync(file.path);
        expect(written.length).toBe(file.bytes);
        const decoded = await pixelsOf(written);
        expect([decoded.width, decoded.height]).toEqual([file.width, file.height]);
      }
      expect(fs.readdirSync(target).sort()).toEqual(files.map((file) => path.basename(file.path)).sort());
    }),
  );

  it(
    'previews_to_files_stop_at_the_budget_and_list_remaining: only the photos started in time get a file',
    withFolder(async (folder) => {
      vi.useFakeTimers();
      try {
        const { handler, call } = batch((id) => {
          if (id === 2) vi.advanceTimersByTime(20_001);
          return rendered(halves(32, 16), id as number);
        });
        const envelope = envelopeOf(await handler('get_photo_preview_files', { photo_ids: [1, 2, 3, 4], folder }));
        expect(envelope.outcome).toBe('partial');
        const files = filesOf(envelope.data);
        expect(files.map((file) => file.photo_id)).toEqual(['1', '2']);
        expect(fs.readdirSync(folder).sort()).toEqual(files.map((file) => path.basename(file.path)).sort());
        expect(envelope.remaining).toEqual([3, 4]);
        expect(call).toHaveBeenCalledTimes(2);
      } finally {
        vi.useRealTimers();
      }
    }),
  );

  it(
    'files_go_to_a_new_temporary_folder_per_call: without a folder each call gets its own, and a named folder keeps its files',
    withFolder(async (folder) => {
      const { handler } = batch((id) => rendered(halves(32, 16), id as number));
      const folders: string[] = [];
      try {
        for (let i = 0; i < 2; i++) {
          const before = new Set(fs.readdirSync(os.tmpdir()));
          const data = dataOf(await handler('get_photo_preview_files', { photo_ids: [5] })) as { folder: string };
          expect(path.dirname(data.folder)).toBe(os.tmpdir());
          expect(path.basename(data.folder)).toMatch(/^lightroom-agent-/);
          expect(before.has(path.basename(data.folder))).toBe(false);
          folders.push(data.folder);
          expect(filesOf(data).map((file) => path.dirname(file.path))).toEqual([data.folder]);
        }
        expect(folders[0]).not.toBe(folders[1]);

        const kept = path.join(folder, '5.jpg');
        fs.writeFileSync(kept, 'not ours');
        const files = filesOf(dataOf(await handler('get_photo_preview_files', { photo_ids: [5], folder })));
        expect(fs.readFileSync(kept, 'utf8')).toBe('not ours');
        expect(files.map((file) => file.path)).toEqual([path.join(folder, '5-2.jpg')]);
        expect(fs.statSync(files[0].path).size).toBe(files[0].bytes);
      } finally {
        for (const created of folders) fs.rmSync(created, { recursive: true, force: true });
      }
    }),
  );

  it(
    'refuses a folder it cannot make before reading anything',
    withFolder(async (folder) => {
      const notAFolder = path.join(folder, 'taken');
      fs.writeFileSync(notAFolder, 'not ours');
      const { handler, call } = batch((id) => rendered(halves(32, 16), id as number));
      const envelope = envelopeOf(await handler('get_photo_preview_files', { photo_ids: [1, 2], folder: notAFolder }));
      expect(envelope.outcome).toBe('failed');
      expect(envelope.error).toContain(notAFolder);
      expect(fs.readFileSync(notAFolder, 'utf8')).toBe('not ours');
      expect(call).not.toHaveBeenCalled();
    }),
  );

  it.each([
    ['removes the file a write error cut short', false],
    ['names the file a write error cut short when it cannot remove it', true],
  ])('%s, leaving that photo and the rest remaining', async (_name, unlinkFails) => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'preview-files-test-'));
    const open = fsp.open.bind(fsp);
    const opened = vi.spyOn(fsp, 'open').mockImplementation(async (...args: Parameters<typeof fsp.open>) => {
      const handle = await open(...args);
      if (path.basename(String(args[0])) === '2.jpg') {
        handle.writeFile = async (data) => {
          await handle.write(Buffer.from(data as Uint8Array).subarray(0, 10));
          throw Object.assign(new Error('ENOSPC: no space left on device, write'), { code: 'ENOSPC' });
        };
      }
      return handle;
    });
    const unlinked = unlinkFails
      ? vi.spyOn(fsp, 'unlink').mockRejectedValue(new Error('EACCES: permission denied, unlink'))
      : undefined;
    try {
      const { handler } = batch((id) => rendered(halves(32, 16), id as number));
      const envelope = envelopeOf(await handler('get_photo_preview_files', { photo_ids: [1, 2, 3], folder }));
      expect(filesOf(envelope.data).map((file) => file.photo_id)).toEqual(['1']);
      expect(envelope.remaining).toEqual([2, 3]);
      const partial = path.join(folder, '2.jpg');
      expect(fs.existsSync(partial)).toBe(unlinkFails);
      if (unlinkFails) {
        expect(envelope.outcome).toBe('unknown');
        expect(envelope.error).toContain(`written before this stopped: ${partial}`);
        expect(envelope.error).toContain(
          `Stopped at 2: ENOSPC: no space left on device, write; the incomplete file ${partial} may remain: EACCES: permission denied, unlink`,
        );
        expect(envelope.warnings).toBeUndefined();
      } else {
        expect(envelope.outcome).toBe('partial');
        expect(envelope.error).toContain('Stopped at 2: ENOSPC: no space left on device, write');
        expect(envelope.warnings).toBeUndefined();
      }
    } finally {
      opened.mockRestore();
      unlinked?.mockRestore();
      fs.rmSync(folder, { recursive: true, force: true });
    }
  });

  it(
    'acts on a photo named twice once: a repeated input is not rendered again, a path after its id is rendered once more',
    withFolder(async (folder) => {
      const { handler, call } = batch((id) => rendered(halves(32, 16), id === '/photos/5.jpg' ? 5 : (id as number)));
      const envelope = envelopeOf(
        await handler('get_photo_preview_files', { photo_ids: [5, '/photos/5.jpg', 5, 6], folder }),
      );
      expect(envelope.outcome).toBe('done');
      expect(filesOf(envelope.data).map((file) => path.basename(file.path))).toEqual(['5.jpg', '6.jpg']);
      expect(fs.readdirSync(folder).sort()).toEqual(['5.jpg', '6.jpg']);
      expect(call.mock.calls.map(([, params]) => (params as { photo_ids: unknown[] }).photo_ids[0])).toEqual([
        5,
        '/photos/5.jpg',
        6,
      ]);
    }),
  );

  const freshTemporaryFolders = () =>
    new Set(fs.readdirSync(os.tmpdir()).filter((name) => /^lightroom-agent-[A-Za-z0-9]{6}$/.test(name)));

  it(
    'makes no folder, temporary or named, when it writes no file',
    withFolder(async (folder) => {
      const before = freshTemporaryFolders();
      const missing = path.join(folder, 'missing');
      const { handler } = batch((id) => ({
        id: 'p',
        result: { failed: [{ photo_id: String(id), reason: 'offline' }] },
      }));
      expect(envelopeOf(await handler('get_photo_preview_files', { photo_ids: [1, 2] })).outcome).toBe('failed');
      expect(envelopeOf(await handler('get_photo_preview_files', { photo_ids: [1], folder: missing })).outcome).toBe(
        'failed',
      );
      expect(fs.existsSync(missing)).toBe(false);
      expect([...freshTemporaryFolders()].filter((name) => !before.has(name))).toEqual([]);
    }),
  );

  it('removes its empty temporary folder when the call is cancelled', async () => {
    const before = freshTemporaryFolders();
    const controller = new AbortController();
    const open = fsp.open.bind(fsp);
    const opened = vi.spyOn(fsp, 'open').mockImplementation(async (...args: Parameters<typeof fsp.open>) => {
      const handle = await open(...args);
      handle.writeFile = async () => {
        controller.abort();
        throw Object.assign(new Error('ENOSPC: no space left on device, write'), { code: 'ENOSPC' });
      };
      return handle;
    });
    try {
      const { handler } = batch((id) => rendered(halves(32, 16), id as number));
      await handler('get_photo_preview_files', { photo_ids: [1, 2] }, { signal: controller.signal });
    } finally {
      opened.mockRestore();
    }
    expect([...freshTemporaryFolders()].filter((name) => !before.has(name))).toEqual([]);
  });

  it(
    'counts the time spent on the folder against the budget',
    withFolder(async (folder) => {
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
        const { handler, call } = batch((id) => rendered(halves(32, 16), id as number));
        const envelope = envelopeOf(await handler('get_photo_preview_files', { photo_ids: [1, 2], folder }));
        expect(envelope.remaining).toEqual([1, 2]);
        expect(call).not.toHaveBeenCalled();
      } finally {
        stated.mockRestore();
        made.mockRestore();
        vi.useRealTimers();
      }
    }),
  );
});

describe('the batch preview tools', () => {
  it.each(['get_photo_previews', 'get_photo_preview_files', 'find_duplicate_groups', 'get_photo_stats'])(
    '%s stops starting renders at the time its description names',
    async (name) => {
      const description = TOOL_CONTRACTS.find((tool) => tool.name === name)?.description ?? '';
      const stated = [...description.matchAll(/(\d+) s\b/g)].map((match) => Number(match[1]));
      expect(stated).toHaveLength(1);
      vi.useFakeTimers();
      try {
        const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
          vi.advanceTimersByTime(2_000);
          const id = (params as { photo_ids: unknown[] }).photo_ids[0];
          return { id: 'p', result: { failed: [{ photo_id: String(id), reason: 'file is offline' }] } };
        });
        await createCallToolHandler({ admitted: () => 0, dispatcher: { call } })(name, {
          photo_ids: Array.from({ length: 20 }, (_, i) => i + 1),
        });
        expect(call).toHaveBeenCalledTimes(Math.ceil(stated[0] / 2));
      } finally {
        vi.useRealTimers();
      }
    },
  );

  it.each([
    ['get_photo_previews', 'render_preview'],
    ['get_photo_preview_files', 'render_preview'],
    ['get_photo_stats', 'render_preview'],
    ['find_duplicate_groups', 'render_duplicate_preview'],
  ])(
    '%s answers its first photo failed when that photo declines only at the start limit, so the resend reaches the next',
    async (name, action) => {
      const reason =
        "Lightroom's thumbnail of photo 914 was the copy it kept from Develop, which can predate the photo's latest edits, and the call's time ran out before a fresh one arrived";
      const call = vi.fn(async (_action: string, params: unknown, timeout?: number): Promise<PluginResponse> => {
        const id = (params as { photo_ids: number[] }).photo_ids[0];
        if (id !== 914) return rendered(halves(32, 16), id);
        vi.advanceTimersByTime((timeout ?? 0) - 10_000 + 5);
        return { id: 'preview', result: { failed: [{ photo_id: '914', reason, cause: 'live_thumbnail' } as never] } };
      });
      const handler = createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
      const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'late-decline-test-'));
      const args = (photo_ids: unknown[]) =>
        name === 'get_photo_preview_files' ? { photo_ids, folder } : { photo_ids };
      vi.useFakeTimers();
      try {
        const first = envelopeOf(await handler(name, args([914, 915])));
        expect(first.failed).toEqual([
          {
            photo_id: '914',
            reason: `${reason}. To see the photo now, call render_photo, which tries a private render first. Its export fallback leaves one Export history step and the exported mark on the photo (not available in read-only mode).`,
          },
        ]);
        expect(first.remaining).toEqual([915]);
        const second = envelopeOf(await handler(name, args(first.remaining as unknown[])));
        expect(second.outcome).toBe('done');
        expect(second.remaining).toBeUndefined();
        expect(
          call.mock.calls.map(([sent, params]) => [sent, (params as { photo_ids: number[] }).photo_ids[0]]),
        ).toEqual([
          [action, 914],
          [action, 915],
        ]);
      } finally {
        vi.useRealTimers();
        fs.rmSync(folder, { recursive: true, force: true });
      }
    },
  );

  it.each([
    ['get_photo_previews', 'render_preview'],
    ['get_photo_stats', 'render_preview'],
    ['find_duplicate_groups', 'render_duplicate_preview'],
  ])(
    '%s answers the photo open in Develop failed with the way out, in input order, and asks for nothing more',
    async (name, action) => {
      const call = vi.fn(async (_action: string, params: unknown): Promise<PluginResponse> => {
        const id = (params as { photo_ids: number[] }).photo_ids[0];
        return id === 7 ? blockedInDevelop(7) : rendered(halves(32, 16), id);
      });
      const envelope = envelopeOf(
        await createCallToolHandler({ admitted: () => 0, dispatcher: { call } })(name, { photo_ids: [1, 7, 2] }),
      );
      expect(envelope.failed).toEqual([{ photo_id: '7', reason: `${OPEN_IN_DEVELOP_REASON(7)}.${WAY_OUT}` }]);
      expect(envelope.unknown).toBeUndefined();
      expect(envelope.remaining).toBeUndefined();
      expect(call.mock.calls.map(([sent, params]) => [sent, (params as { photo_ids: number[] }).photo_ids[0]])).toEqual(
        [
          [action, 1],
          [action, 7],
          [action, 2],
        ],
      );
    },
  );
});

describe('scale to edge', () => {
  const greyPng = (width: number, height: number, level: (x: number, y: number) => number) =>
    png(width, height, (x, y) => [level(x, y), level(x, y), level(x, y)]);

  const reds = (image: { data: Uint8Array }) => image.data.filter((_, i) => i % 4 === 0);

  it.each([
    {
      name: 'a 5x3 ramp to 2x2, splitting source pixels at both cell edges',
      width: 5,
      height: 3,
      cells: { width: 2, height: 2 },
      level: (x: number, y: number) => 20 * x + 60 * y,
      expected: [36, 84, 116, 164],
    },
    {
      name: 'a 2x1 row up to 4x1',
      width: 2,
      height: 1,
      cells: { width: 4, height: 1 },
      level: (x: number) => [10, 30][x],
      expected: [10, 10, 30, 30],
    },
    {
      name: 'a 25x1 row down to 11x1, whose last cell ends past 25 in floating point',
      width: 25,
      height: 1,
      cells: { width: 11, height: 1 },
      level: () => 7,
      expected: Array<number>(11).fill(7),
    },
  ])('averages $name by covered area', async ({ width, height, cells, level, expected }) => {
    const { grid } = await decodedGrid(greyPng(width, height, level), { cells });

    expect(Array.from(reds(grid))).toEqual(expected);
  });

  it('rounds an exact half-level up: alternating 254 and 255 columns halved read 255 everywhere', async () => {
    const { grid } = await decodedGrid(
      greyPng(1024, 683, (x) => 254 + (x % 2)),
      { edge: 512 },
    );

    expect([grid.width, grid.height]).toEqual([512, 342]);
    expect(reds(grid).every((level) => level === 255)).toBe(true);
    expect((await measures(grid))[0].channels.red.fraction_at_255).toBe(1);
  });

  it('averages a halved gradient exactly, rounding each half-level up', async () => {
    const level = (x: number) => Math.round((255 * x) / 1023);
    const expected = Array.from({ length: 512 }, (_, x) => Math.floor((level(2 * x) + level(2 * x + 1) + 1) / 2));

    const { grid } = await decodedGrid(greyPng(1024, 683, level), { edge: 512 });

    const red = reds(grid);
    const differing = Array.from({ length: 342 }, (_, y) => y).filter((y) =>
      expected.some((value, x) => red[y * 512 + x] !== value),
    );
    expect(differing).toEqual([]);
    expect(Array.from(red.subarray(0, 512))).toEqual(expected);
    const clipped = expected.filter((value) => value === 255).length / 512;
    expect((await measures(grid))[0].channels.red.fraction_at_255).toBe(Math.round(clipped * 1e6) / 1e6);
  });

  it('weights a cell by the integer overlap of a 3-to-2 reduction', async () => {
    const level = (x: number) => [10, 200, 31][x % 3];
    const expected = [Math.floor((2 * (2 * 10 + 200) + 3) / 6), Math.floor((2 * (200 + 2 * 31) + 3) / 6)];

    const { grid } = await decodedGrid(greyPng(768, 3, level), { edge: 512 });

    expect([grid.width, grid.height]).toEqual([512, 2]);
    expect(Array.from(reds(grid).subarray(0, 4))).toEqual([...expected, ...expected]);
  });
});

describe('one JPEG codec', () => {
  it('encodes a region that fits the byte limit as a 4:4:4 JPEG at quality 95', async () => {
    const { handler } = makeHandler(rendered(noise(256, 256)));
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      size: 64,
      region: { x: 0.25, y: 0.25, width: 0.5, height: 0.5 },
    });
    expect(jpegEncodingOf((await returnedImage(result)).encoded)).toEqual({
      sampling: [
        { h: 1, v: 1 },
        { h: 1, v: 1 },
        { h: 1, v: 1 },
      ],
      quality: 95,
    });
  });

  const fixture = (name: string) => fs.readFileSync(decodeFixture(name));
  it.each(Object.keys(LIBJPEG_TURBO.fixtures))(
    "measures %s for get_photo_stats within F11's tolerances of libjpeg-turbo's full-scale decode",
    async (name) => {
      const stats = await photoStats(fixture(name));
      expectFixtureWithinDecoderTolerance(name, stats);
    },
  );

  const imageOf = (result: Awaited<ReturnType<ReturnType<typeof makeHandler>['handler']>>) => {
    const block = result.content[1];
    if (block?.type !== 'image') throw new Error(`Expected a JPEG: ${JSON.stringify(result.content[0])}`);
    return Buffer.from(block.data, 'base64');
  };

  const meanDifference = (a: { data: Uint8Array }, b: { data: Uint8Array }) => {
    let total = 0;
    for (let i = 0; i < a.data.length; i++) if (i % 4 !== 3) total += Math.abs(a.data[i] - b.data[i]);
    return total / ((a.data.length / 4) * 3);
  };

  const QUALITY_95_LEVELS = 1;
  const cut = (image: RgbaImage, box: PixelBox): RgbaImage => {
    const data = new Uint8Array(box.width * box.height * 4);
    for (let y = 0; y < box.height; y++) {
      const start = ((box.y + y) * image.width + box.x) * 4;
      data.set(image.data.subarray(start, start + box.width * 4), y * box.width * 4);
    }
    return { width: box.width, height: box.height, data };
  };
  function storedFrame(source: Buffer) {
    const exif = source.indexOf('Exif\0\0');
    if (exif < 0) return source;
    const untagged = Buffer.from(source);
    untagged[exif] = 0;
    return untagged;
  }

  it('cuts the red corner of rotated-6.jpg at the bottom left of its stored frame', async () => {
    const { handler } = makeHandler(rendered(fixture('rotated-6.jpg').toString('base64')));
    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0, y: 0.9, width: 0.1, height: 0.1 },
    });
    const { decoded } = await returnedImage(result);
    expect(dataOf(result)).toMatchObject({ width: 82, height: 109, scaled_by_server: false });
    expect([decoded.width, decoded.height]).toEqual([82, 109]);
    expect(decoded.data[0]).toBeGreaterThan(150);
    expect(decoded.data[1]).toBeLessThan(100);
    expect(decoded.data[2]).toBeLessThan(100);
  });

  it.each(Object.keys(LIBJPEG_TURBO.fixtures))(
    'crops %s in the stored frame for preview and detail within quality 95',
    async (name) => {
      const path = decodeFixture(name);
      const source = fs.readFileSync(path);
      const decoded = await pixelsOf(storedFrame(source));
      const whole = { x: 0, y: 0, width: 1, height: 1 };
      const crops: { expected: RgbaImage; cropped: RgbaImage }[] = [];
      if (Math.max(decoded.width, decoded.height) <= 2000) {
        const { handler } = makeHandler(rendered(source.toString('base64')));
        const region = await handler('get_photo_preview', { photo_ids: [914], size: 2000, region: whole });
        crops.push({ expected: decoded, cropped: await pixelsOf(imageOf(region)) });
      }
      const fitting = {
        x: 0,
        y: 0,
        width: Math.min(1, MAX_DETAIL_EDGE / decoded.width),
        height: Math.min(1, MAX_DETAIL_EDGE / decoded.height),
      };
      const detail = await getPhotoDetail(
        { photo_ids: [914], regions: [fitting], max_edge: MAX_DETAIL_EDGE },
        {
          call: pluginCaller({
            call: async (action: string): Promise<PluginResponse> =>
              action === 'get_crop'
                ? { id: 'crop', result: { data: { size: { width: decoded.width, height: decoded.height } } } }
                : { id: 'render', result: { data: { photo_id: 914, path, source: 'fixture', left_on_photo: [] } } },
          }),
        },
        30_000,
      );
      const { regions } = (detail.result?.data ?? {}) as {
        regions: { box: PixelBox; image: { data: string }; jpeg_quality: number }[];
      };
      expect(regions[0].jpeg_quality).toBe(95);
      crops.push({
        expected: cut(decoded, regions[0].box),
        cropped: await pixelsOf(Buffer.from(regions[0].image.data, 'base64')),
      });
      for (const { expected, cropped } of crops) {
        expect([cropped.width, cropped.height]).toEqual([expected.width, expected.height]);
        expect(meanDifference(cropped, expected)).toBeLessThanOrEqual(QUALITY_95_LEVELS);
      }
    },
  );

  const QUALITY_95_SCALED_LEVELS = 1.5;

  it.each(Object.keys(LIBJPEG_TURBO.fixtures))(
    'scales %s in the stored frame for get_photo_preview within quality 95',
    async (name) => {
      const source = fixture(name);
      const { handler } = makeHandler(rendered(source.toString('base64')));

      const result = await handler('get_photo_preview', { photo_ids: [914], size: 512 });

      const scaled = await pixelsOf(imageOf(result));
      const expected = (await decodedGrid(storedFrame(source), { edge: 512 })).grid;
      expect(dataOf(result)).toMatchObject({ width: expected.width, height: expected.height, scaled_by_server: true });
      if (name === 'rotated-6.jpg') expect([scaled.width, scaled.height]).toEqual([384, 512]);
      expect([scaled.width, scaled.height]).toEqual([expected.width, expected.height]);
      expect(meanDifference(scaled, expected)).toBeLessThanOrEqual(QUALITY_95_SCALED_LEVELS);
    },
  );

  it('steps the quality of a preview over the byte limit down from 95 only until it fits', async () => {
    const source = await jpegOfPixels(noisePixels(1600, 1600));
    expect(source.length).toBeGreaterThan(MAX_IMAGE_BYTES);
    const { handler } = makeHandler(rendered(source.toString('base64')));

    const result = await handler('get_photo_preview', { photo_ids: [914], size: 2000 });

    const encoded = imageOf(result);
    const { quality, sampling } = jpegEncodingOf(encoded);
    expect(encoded.length).toBeLessThanOrEqual(MAX_IMAGE_BYTES);
    expect(quality).toBeLessThan(95);
    expect(sampling).toEqual([
      { h: 1, v: 1 },
      { h: 1, v: 1 },
      { h: 1, v: 1 },
    ]);
    expect(dataOf(result)).toMatchObject({ width: 1600, height: 1600, bytes: encoded.length, scaled_by_server: false });
  });

  it('refuses a region that does not fit even at the lowest quality, naming the limit from MAX_IMAGE_BYTES', async () => {
    vi.mocked(encodedCrops).mockResolvedValueOnce({
      width: 32,
      height: 16,
      crops: [{ fitted: false, width: 32, height: 16, quality: 30, bytes: MAX_IMAGE_BYTES + 1 }],
    });
    const { handler } = makeHandler(rendered(halves(32, 16)));

    const result = await handler('get_photo_preview', {
      photo_ids: [914],
      region: { x: 0, y: 0, width: 1, height: 1 },
    });

    expect(envelopeOf(result)).toMatchObject({
      outcome: 'failed',
      failed: [
        {
          photo_id: '914',
          reason: `Region preview exceeds the ${MAX_IMAGE_BYTES / 1024 / 1024} MiB byte limit even at JPEG quality 30`,
        },
      ],
    });
  });
});
