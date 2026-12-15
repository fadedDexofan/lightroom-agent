import { describe, it, expect } from 'vitest';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { dataOf, envelopeOf } from '../helpers/envelope.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { photoStats } from '../../src/catalog/photo-stats.js';
import { measureImage } from '../../src/catalog/measure-image.js';
import { measures } from '../../src/catalog/image-measures.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';
import { midGreyJpeg } from '../helpers/jpeg.js';
import { png } from '../helpers/reference-files.js';

type Rgb = readonly [number, number, number];

function rgbImage(width: number, height: number, colour: (x: number, y: number) => Rgb) {
  return png(width, height, colour).toString('base64');
}

function image(width: number, height: number, value: (x: number, y: number) => number) {
  return rgbImage(width, height, (x, y) => {
    const level = Math.round(value(x, y));
    return [level, level, level];
  });
}

const CLIPPED_ORANGE: Rgb = [255, 72, 28];
const BLUISH_GREY: Rgb = [100, 121, 130];
const BLUISH_GREY_LAB = { a: -5.513, b: -7.458 };
const WHITE: Rgb = [255, 255, 255];

const SUBJECT = { x: 0.375, y: 0.25, width: 0.25, height: 0.5 };
const BACKGROUND = { x: 0, y: 0, width: 0.25, height: 1 };
const inSubject = (x: number, y: number) => x >= 192 && x < 320 && y >= 64 && y < 192;

interface ChannelMeasures {
  histogram: number[];
  fraction_at_0: number;
  fraction_at_255: number;
}

interface Measures {
  histogram: number[];
  mean_luminance: number;
  shadow_fraction: number;
  highlight_fraction: number;
  channels: { red: ChannelMeasures; green: ChannelMeasures; blue: ChannelMeasures };
  cast: { a: number | null; b: number | null; pixels: number };
}

interface StatsResult extends Measures {
  photo_id: string;
  width: number;
  height: number;
  sharpness: number;
  regions?: ({ name: string } & Measures)[];
}

function handler(call: (action: string, params: unknown, timeoutMs?: number) => Promise<PluginResponse>) {
  return createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
}

function preview(data: string, photoId = '1'): PluginResponse {
  return { id: 'preview', result: { data: { photo_id: photoId, image: { data, mime_type: 'image/jpeg' } } } };
}

describe('photo stats', () => {
  const flat = image(16, 16, () => 128);
  const idOf = (params: unknown) => (params as { photo_ids: number[] }).photo_ids[0];

  it('keeps the results measured when the plug-in call itself fails', async () => {
    const response = await handler(async (_action, params) => {
      if (idOf(params) === 2) throw new Error('Plugin request timed out');
      return preview(flat, String(idOf(params)));
    })('get_photo_stats', { photo_ids: [1, 2, 3] });
    const envelope = envelopeOf(response);
    expect((envelope.data as { results: { photo_id: string }[] }).results.map((result) => result.photo_id)).toEqual([
      '1',
    ]);
    expect(envelope.remaining).toEqual([2, 3]);
    expect(envelope.error).toContain('Plugin request timed out');
    expect(envelope.warnings).toBeUndefined();
  });

  it('reports the size of a preview larger than the 512 pixels it asks for and measures it resampled', async () => {
    const full = midGreyJpeg(2400, 1600).toString('base64');
    const response = await handler(async () => preview(full))('get_photo_stats', { photo_ids: [1] });
    const [result] = (dataOf(response) as { results: Awaited<ReturnType<typeof photoStats>>[] }).results;
    expect([result.width, result.height]).toEqual([2400, 1600]);
    expect(result.mean_luminance).toBeCloseTo(128, 0);
  });

  it.each([
    { name: 'white', value: 255, shadow: 0, highlight: 1, bin: 63 },
    { name: 'black', value: 0, shadow: 1, highlight: 0, bin: 0 },
    { name: 'mid-gray', value: 128, shadow: 0, highlight: 0, bin: 32 },
  ])('clipping for $name JPEG', async ({ value, shadow, highlight, bin }) => {
    const call = handler(async (action, params) => {
      expect(action).toBe('render_preview');
      expect(params).toEqual({ photo_ids: [1], size: 512 });
      return preview(image(32, 32, () => value));
    });

    const response = await call('get_photo_stats', { photo_ids: [1] });
    const data = dataOf(response) as { results: Awaited<ReturnType<typeof photoStats>>[] };

    expect(response.content).toHaveLength(1);
    expect(data.results[0].shadow_fraction).toBe(shadow);
    expect(data.results[0].highlight_fraction).toBe(highlight);
    expect(data.results[0].histogram[bin]).toBe(1);
    expect(data.results[0].mean_luminance).toBeCloseTo(value, 0);
    expect(data.results[0].sharpness).toBe(0);
  });

  it('sharpness ranks a checkerboard at least twice its box blur', async () => {
    const checker = (x: number, y: number) => ((Math.floor(x / 16) + Math.floor(y / 16)) % 2) * 255;
    const rowSums = Array.from({ length: 516 }, (_, y) =>
      Array.from({ length: 512 }, (_, x) => {
        let total = 0;
        for (let dx = -4; dx <= 4; dx++) total += checker(Math.max(0, x + dx), y);
        return total;
      }),
    );
    const blurred = (x: number, y: number) => {
      let total = 0;
      for (let dy = -4; dy <= 4; dy++) total += rowSums[Math.max(0, y + dy)][x];
      return total / 81;
    };

    const sharp = await photoStats(Buffer.from(image(512, 512, checker), 'base64'));
    const soft = await photoStats(Buffer.from(image(512, 512, blurred), 'base64'));

    expect(sharp.sharpness).toBeGreaterThanOrEqual(soft.sharpness * 2);
  });

  it('measures a 400x300 fine checker as a preview and as a file at its own size, never enlarged', async () => {
    const checker = png(400, 300, (x, y) => ((x + y) % 2 ? WHITE : [0, 0, 0]));
    const halves = { histogram: expect.arrayContaining([0.5]) as unknown, fraction_at_0: 0.5, fraction_at_255: 0.5 };
    const clipping = {
      width: 400,
      height: 300,
      shadow_fraction: 0.5,
      highlight_fraction: 0.5,
      channels: { red: halves, green: halves, blue: halves },
    };
    const stats = await handler(async () => preview(checker.toString('base64')))('get_photo_stats', {
      photo_ids: [1],
    });
    const [result] = (dataOf(stats) as { results: StatsResult[] }).results;
    const folder = await mkdtemp(path.join(tmpdir(), 'photo-stats-'));
    try {
      const file = path.join(folder, 'checker.png');
      await writeFile(file, checker);
      const measured = (await measureImage({ path: file })).result?.data;

      expect(result).toMatchObject({ ...clipping, sharpness: 1040400 });
      expect([result.histogram[0], result.histogram[63]]).toEqual([0.5, 0.5]);
      expect(measured).toMatchObject({
        ...clipping,
        sharpness: 1040400,
        full_resolution: {
          near_clip_any_channel: 0.5,
          full_clip_all_channels: 0.5,
          crushed: 0.5,
          gamut_clip: 0,
          lightness_percentiles: { p1: 0, p50: 0, p99: 100 },
        },
      });
    } finally {
      await rm(folder, { recursive: true, force: true });
    }
  });

  it('scale keeps scores within 25 percent at 512 and 1024 pixels', async () => {
    const smaller = image(512, 256, (x, y) => ((Math.floor(x / 16) + Math.floor(y / 16)) % 2) * 255);
    const larger = image(1024, 512, (x, y) => ((Math.floor(x / 32) + Math.floor(y / 32)) % 2) * 255);

    const ratio =
      (await photoStats(Buffer.from(larger, 'base64'))).sharpness /
      (await photoStats(Buffer.from(smaller, 'base64'))).sharpness;

    expect(ratio).toBeGreaterThanOrEqual(0.75);
    expect(ratio).toBeLessThanOrEqual(1.25);
  });

  it('batch preserves input order, names photos by string id and lists an unknown photo as not_found', async () => {
    const encoded = image(8, 8, () => 128);
    const call = handler(async (_action, params) => {
      const { photo_ids } = params as { photo_ids: number[] };
      return photo_ids[0] === 2
        ? { id: 'missing', result: { not_found: [2] } }
        : preview(encoded, String(photo_ids[0]));
    });

    const response = await call('get_photo_stats', { photo_ids: [1, 2, 3] });
    const envelope = envelopeOf(response);

    expect(envelope.outcome).toBe('partial');
    expect(envelope.data).toEqual({
      results: [
        expect.objectContaining({ photo_id: '1', mean_luminance: 128 }),
        expect.objectContaining({ photo_id: '3', mean_luminance: 128 }),
      ],
    });
    expect(envelope.not_found).toEqual([2]);
  });

  it.each([
    { name: 'too many ids', photo_ids: Array<number>(21).fill(1), message: /20/ },
    { name: 'no ids', photo_ids: [], message: /1/ },
  ])('batch rejects $name', async ({ photo_ids, message }) => {
    const call = handler(async () => {
      throw new Error('unexpected dispatch');
    });

    const response = await call('get_photo_stats', { photo_ids });

    expect(response.isError).toBe(true);
    expect(response.content[0].text).toMatch(message);
  });

  it('batch lists invalid JPEG data and a failed preview as failed items', async () => {
    let count = 0;
    const encoded = image(8, 8, () => 110);
    const call = handler(async () => {
      count++;
      if (count === 3) return { id: 'preview', result: { failed: [{ photo_id: '3', reason: 'Preview failed' }] } };
      return preview(count === 2 ? 'broken' : encoded, String(count));
    });

    const response = await call('get_photo_stats', { photo_ids: [1, 2, 3] });
    const envelope = envelopeOf(response);

    expect(envelope.data).toEqual({ results: [expect.objectContaining({ photo_id: '1', mean_luminance: 110 })] });
    expect(envelope.failed).toEqual([
      { photo_id: '2', reason: expect.any(String) as unknown },
      { photo_id: '3', reason: 'Preview failed' },
    ]);
  });

  it('reports a clipped channel and the cast of the whole frame and of named regions over the subject and the background', async () => {
    const scene = rgbImage(512, 256, (x, y) => (inSubject(x, y) ? CLIPPED_ORANGE : BLUISH_GREY));
    const response = await handler(async () => preview(scene))('get_photo_stats', {
      photo_ids: [1],
      regions: [
        { name: 'bird', ...SUBJECT },
        { name: 'sky', ...BACKGROUND },
      ],
    });
    const [result] = (dataOf(response) as { results: StatsResult[] }).results;

    expect(result.channels.red.fraction_at_255).toBe(0.125);
    expect(result.channels.green.fraction_at_255).toBe(0);
    expect(result.channels.blue.fraction_at_0).toBe(0);
    expect(result.channels.red.histogram[63]).toBe(0.125);
    expect(result.channels.red.histogram[25]).toBe(0.875);
    expect(result.channels.blue.histogram[7]).toBe(0.125);
    expect(result.cast.pixels).toBe(0.875);
    expect(result.cast.a).toBeCloseTo(BLUISH_GREY_LAB.a, 2);
    expect(result.cast.b).toBeCloseTo(BLUISH_GREY_LAB.b, 2);

    const [bird, sky] = result.regions!;
    expect(result).toMatchObject({
      colourfulness: 86.082359,
      log_average_lightness: 50.500698,
      regions: [
        { name: 'bird', colourfulness: 68.311291, log_average_lightness: 58.020206 },
        { name: 'sky', colourfulness: 8.597238, log_average_lightness: 49.490652 },
      ],
    });
    expect(bird.name).toBe('bird');
    expect(bird.channels.red.fraction_at_255).toBe(1);
    expect(bird.cast).toEqual({ a: null, b: null, pixels: 0 });
    expect(sky.name).toBe('sky');
    expect(sky.channels.red.fraction_at_255).toBe(0);
    expect(sky.cast.pixels).toBe(1);
    expect(sky.cast.a).toBeCloseTo(BLUISH_GREY_LAB.a, 2);
    expect(sky.cast.b).toBeCloseTo(BLUISH_GREY_LAB.b, 2);
    expect(bird.mean_luminance).toBeCloseTo(107.73, 1);
    expect(sky.mean_luminance).toBeCloseTo(117.19, 1);
    expect(sky.highlight_fraction).toBe(0);
  });

  it.each([
    { name: 'an all-black frame', scene: rgbImage(64, 64, () => [0, 0, 0]), regions: undefined },
    { name: 'an all-white frame', scene: rgbImage(64, 64, () => WHITE), regions: undefined },
    {
      name: 'a rectangle over clipped highlights',
      scene: rgbImage(512, 256, (x, y) => (inSubject(x, y) ? WHITE : BLUISH_GREY)),
      regions: [{ name: 'highlights', ...SUBJECT }],
    },
  ])('reports no cast, not a neutral one, for $name', async ({ scene, regions }) => {
    const response = await handler(async () => preview(scene))('get_photo_stats', {
      photo_ids: [1],
      ...(regions ? { regions } : {}),
    });
    const [result] = (dataOf(response) as { results: StatsResult[] }).results;
    const measured = regions ? result.regions![0] : result;

    expect(measured.cast).toEqual({ a: null, b: null, pixels: 0 });
  });

  it.each([
    { name: 'below the floor', side: 32, cast: { a: null, b: null, pixels: 0.007813 } },
    {
      name: 'above the floor',
      side: 64,
      cast: {
        a: expect.closeTo(BLUISH_GREY_LAB.a, 2) as unknown,
        b: expect.closeTo(BLUISH_GREY_LAB.b, 2) as unknown,
        pixels: 0.015625,
      },
    },
  ])('judges the cast only from a share of near-neutral pixels $name', async ({ side, cast }) => {
    const scene = rgbImage(512, 256, (x, y) => (x < side && y < 32 ? BLUISH_GREY : CLIPPED_ORANGE));
    const response = await handler(async () => preview(scene))('get_photo_stats', { photo_ids: [1] });
    const [result] = (dataOf(response) as { results: StatsResult[] }).results;

    expect(result.cast).toEqual(cast);
  });

  it('keeps the cast of a share that reads as the floor once rounded', async () => {
    const width = 512,
      height = 384,
      neutral = 1966;
    const data = new Uint8Array(width * height * 4);
    for (let pixel = 0; pixel < width * height; pixel++) {
      data.set([...(pixel < neutral ? BLUISH_GREY : CLIPPED_ORANGE), 255], pixel * 4);
    }

    const [{ cast }] = await measures({ width, height, data });

    expect(cast.pixels).toBe(0.01);
    expect(cast.a).toBeCloseTo(BLUISH_GREY_LAB.a, 2);
    expect(cast.b).toBeCloseTo(BLUISH_GREY_LAB.b, 2);
  });

  it('measures the last pixel for a rectangle ending at the bottom-right corner', async () => {
    const scene = rgbImage(512, 256, (x, y) => (x >= 504 && y >= 248 ? WHITE : BLUISH_GREY));
    const corner = 1 - 1e-12;
    const response = await handler(async () => preview(scene))('get_photo_stats', {
      photo_ids: [1],
      regions: [{ name: 'corner', x: corner, y: corner, width: 1e-12, height: 1e-12 }],
    });
    const [result] = (dataOf(response) as { results: StatsResult[] }).results;

    expect(result.regions![0].highlight_fraction).toBe(1);
    expect(result.regions![0].mean_luminance).toBe(255);
  });

  it.each([
    {
      name: 'regions with two photo ids',
      args: { photo_ids: [1, 2], regions: [{ name: 'bird', ...SUBJECT }] },
      message: /single photo/,
    },
    {
      name: 'a region past the frame',
      args: { photo_ids: [1], regions: [{ name: 'edge', x: 0.8, y: 0, width: 0.3, height: 1 }] },
      message: /fit within/,
    },
    {
      name: 'two regions with one name',
      args: {
        photo_ids: [1],
        regions: [
          { name: 'bird', ...SUBJECT },
          { name: 'bird', ...BACKGROUND },
        ],
      },
      message: /unique/,
    },
    {
      name: 'nine regions',
      args: { photo_ids: [1], regions: Array.from({ length: 9 }, (_, i) => ({ name: `r${i}`, ...SUBJECT })) },
      message: /8/,
    },
  ])('refuses $name at the boundary', async ({ args, message }) => {
    const call = handler(async () => {
      throw new Error('unexpected dispatch');
    });

    const response = await call('get_photo_stats', args);

    expect(response.isError).toBe(true);
    expect(response.content[0].text).toMatch(message);
  });

  it('keeps the 0.5.0 fields beside the new ones and adds no regions without them', async () => {
    const response = await handler(async () => preview(image(64, 32, (x) => x * 4)))('get_photo_stats', {
      photo_ids: [1],
    });
    const [result] = (dataOf(response) as { results: StatsResult[] }).results;

    expect(Object.keys(result).sort()).toEqual(
      [
        'photo_id',
        'width',
        'height',
        'histogram',
        'mean_luminance',
        'shadow_fraction',
        'highlight_fraction',
        'sharpness',
        'channels',
        'cast',
        'colourfulness',
        'log_average_lightness',
      ].sort(),
    );
    expect([result.width, result.height]).toEqual([64, 32]);
    expect(result.histogram).toHaveLength(64);
    expect(result.histogram.reduce((total, value) => total + value, 0)).toBeCloseTo(1, 5);
  });

  it('size serializes one photo without regions below 3000 characters', async () => {
    const encoded = image(256, 256, (x, y) => (x * 19 + y * 7) % 256);
    const call = handler(async () => preview(encoded));

    const response = await call('get_photo_stats', { photo_ids: [1] });

    expect(response.content[0].text.length).toBeLessThanOrEqual(3000);
  });
});
