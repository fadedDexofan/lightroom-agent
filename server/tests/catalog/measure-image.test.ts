import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { mkdir, mkdtemp, rm, symlink, truncate, writeFile } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:net';
import { constants as zlib, deflateSync } from 'node:zlib';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { withLocalTools } from '../../src/tools/local-tools.js';
import { decodedGrid, decodeReference } from '../../src/catalog/image-codec.js';
import { photoStats } from '../../src/catalog/photo-stats.js';
import { fullResolutionMeasures, MEASURE_EDGE, measures, sharpness } from '../../src/catalog/image-measures.js';
import transfer from '../fixtures/srgb-transfer.json' with { type: 'json' };
import { resampledToEdge } from '../helpers/area-resample.js';
import { jpegOfPixels } from '../helpers/jpeg.js';
import { dataOf, envelopeOf } from '../helpers/envelope.js';
import {
  blownSaturated420,
  decodeFixture,
  expectFixtureWithinDecoderTolerance,
  expectFullResolutionWithinDecoderTolerance,
  LIBJPEG_TURBO,
} from '../helpers/decoder-tolerance.js';
import {
  iccProfile,
  png,
  pngChunk,
  pngHeader,
  PNG_SIGNATURE,
  PROFILES,
  type Rgb,
  withJpegSegments,
} from '../helpers/reference-files.js';

type Measures = Omit<Awaited<ReturnType<typeof measures>>[number], 'colourfulness' | 'log_average_lightness'>;

interface FullResolution {
  colourfulness: number;
  log_average_lightness: number;
  near_clip_any_channel: number;
  full_clip_all_channels: number;
  crushed: number;
  gamut_clip: number;
  lightness_percentiles: { p1: number; p50: number; p99: number };
}

const gridOf = (image: { width: number; height: number; data: Uint8Array }) => resampledToEdge(image, MEASURE_EDGE);

interface MeasuredImage extends Measures {
  path: string;
  width: number;
  height: number;
  profile: { name: string | null; space: string; assumed: boolean; conversion: string | null };
  full_resolution: FullResolution;
  bands: { top_third: Measures; bottom_third: Measures };
  regions?: ({ name: string; full_resolution: FullResolution } & Measures)[];
}

const TOP_THIRD = { x: 0, y: 0, width: 1, height: 1 / 3 };
const BOTTOM_THIRD = { x: 0, y: 2 / 3, width: 1, height: 1 / 3 };
const SUBJECT = { x: 0.25, y: 0.375, width: 0.5, height: 0.25 };

const SKY: Rgb = [94, 150, 214];
const GROUND: Rgb = [70, 98, 42];
const CLIPPED_ORANGE: Rgb = [255, 118, 30];
const NEUTRAL: Rgb = [134, 130, 125];

function scene(width: number, height: number): (x: number, y: number) => Rgb {
  return (x, y) => {
    const u = (x + 0.5) / width,
      v = (y + 0.5) / height;
    if (u >= 0.25 && u < 0.75 && v >= 0.375 && v < 0.625) return CLIPPED_ORANGE;
    if (v < 1 / 3) return SKY;
    if (v >= 2 / 3) return GROUND;
    return NEUTRAL;
  };
}

function rgba(width: number, height: number, colour: (x: number, y: number) => Rgb) {
  const data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) data.set([...colour(x, y), 255], (y * width + x) * 4);
  }
  return { width, height, data };
}

const jpegOf = (width: number, height: number, colour: (x: number, y: number) => Rgb) =>
  jpegOfPixels(rgba(width, height, colour));

let folder: string;
beforeAll(async () => {
  folder = await mkdtemp(path.join(tmpdir(), 'measure-image-'));
});
afterAll(async () => {
  await rm(folder, { recursive: true, force: true });
});

async function file(name: string, bytes: Buffer): Promise<string> {
  const target = path.join(folder, name);
  await writeFile(target, bytes);
  return target;
}

const noLightroom = withLocalTools(async (name) => {
  throw new Error(`${name} reached the bridge`);
});

async function measured(args: Record<string, unknown>): Promise<MeasuredImage> {
  const response = await noLightroom('measure_image', args);
  expect(envelopeOf(response).outcome).toBe('done');
  return dataOf(response) as MeasuredImage;
}

async function refusal(args: Record<string, unknown>): Promise<string> {
  const response = await noLightroom('measure_image', args);
  const envelope = envelopeOf(response);
  expect(envelope.outcome).toBe('failed');
  return envelope.error as string;
}

const measuresOf = ({ histogram, mean_luminance, shadow_fraction, highlight_fraction, channels, cast }: Measures) => ({
  histogram,
  mean_luminance,
  shadow_fraction,
  highlight_fraction,
  channels,
  cast,
});

const channelMean = (histogram: number[]) =>
  histogram.reduce((total, share, bin) => total + share * (bin * 4 + 1.5), 0);

function expectClose(actual: Measures, expected: Measures, { level, fraction }: { level: number; fraction: number }) {
  expect(Math.abs(actual.mean_luminance - expected.mean_luminance)).toBeLessThanOrEqual(level);
  expect(Math.abs(actual.highlight_fraction - expected.highlight_fraction)).toBeLessThanOrEqual(fraction);
  expect(Math.abs(actual.shadow_fraction - expected.shadow_fraction)).toBeLessThanOrEqual(fraction);
  for (const name of ['red', 'green', 'blue'] as const) {
    const [got, want] = [actual.channels[name], expected.channels[name]];
    expect(Math.abs(channelMean(got.histogram) - channelMean(want.histogram))).toBeLessThanOrEqual(level);
    expect(Math.abs(got.fraction_at_255 - want.fraction_at_255)).toBeLessThanOrEqual(fraction);
    expect(Math.abs(got.fraction_at_0 - want.fraction_at_0)).toBeLessThanOrEqual(fraction);
  }
  expect(Math.abs(actual.cast.pixels - expected.cast.pixels)).toBeLessThanOrEqual(fraction);
  expect(actual.cast.a === null).toBe(expected.cast.a === null);
  if (actual.cast.a !== null && expected.cast.a !== null && actual.cast.b !== null && expected.cast.b !== null) {
    expect(Math.abs(actual.cast.a - expected.cast.a)).toBeLessThanOrEqual(level / 2);
    expect(Math.abs(actual.cast.b - expected.cast.b)).toBeLessThanOrEqual(level / 2);
  }
}

describe('measure_image', () => {
  it('measures colourfulness and log-average lightness on the grid and native pixels of each named region', async () => {
    const bytes = png(1024, 4, (x) => (x < 512 ? (x % 2 ? [255, 0, 0] : [0, 0, 255]) : [255, 255, 255]));
    const result = await measured({
      path: await file('stripes.png', bytes),
      regions: [
        { name: 'white', x: 0.5, y: 0, width: 0.5, height: 1 },
        { name: 'stripes', x: 0, y: 0, width: 0.5, height: 1 },
      ],
    });

    expect(result).toMatchObject({
      colourfulness: 93.020428,
      log_average_lightness: 56.887211,
      full_resolution: { colourfulness: 198.854889, log_average_lightness: 65.909773 },
      regions: [
        {
          name: 'white',
          colourfulness: 0,
          log_average_lightness: 100,
          full_resolution: { colourfulness: 0, log_average_lightness: 100 },
        },
        {
          name: 'stripes',
          colourfulness: 42.932505,
          log_average_lightness: 29.783778,
          full_resolution: { colourfulness: 272.618694, log_average_lightness: 41.831495 },
        },
      ],
    });
  });

  it.each([
    [
      'a 16-bit PNG turned upright, larger than 512 px',
      png(700, 500, scene(700, 500), { kind: 'rgb16', exif: { orientation: 6 } }),
    ],
    ['a PNG smaller than 512 px', png(400, 300, scene(400, 300))],
  ])('measures from one decode what two decodes measure: %s', async (name, bytes) => {
    const subject = { name: 'subject', x: 0.25, y: 0.375, width: 0.5, height: 0.25 };
    const result = await measured({ path: await file(`${name}.png`, bytes), regions: [subject] });
    const { width, height, grid } = await decodedGrid(bytes, { edge: MEASURE_EDGE });
    const { grid: native } = await decodedGrid(bytes, { cells: { width, height } });
    const [frame, top, bottom, region] = await measures(grid, [TOP_THIRD, BOTTOM_THIRD, subject]);
    const [fullFrame, fullRegion] = await fullResolutionMeasures(native, [subject]);
    const band = ({ colourfulness: _colour, log_average_lightness: _lightness, ...rest }: typeof frame) => rest;

    expect(result).toEqual({
      path: expect.any(String) as unknown,
      width,
      height,
      profile: expect.any(Object) as unknown,
      ...frame,
      sharpness: sharpness(grid),
      full_resolution: fullFrame,
      bands: { top_third: band(top), bottom_third: band(bottom) },
      regions: [{ name: 'subject', ...region, full_resolution: fullRegion }],
    });
  });

  it.each([
    { level: 0, lightness: 42.250338 },
    { level: 1, lightness: 43.621655 },
  ])(
    'averages linear luminance before converting to L* with 5% of pixels at level $level',
    async ({ level, lightness }) => {
      const bytes = png(20, 1, (x) => (x === 0 ? [level, level, level] : [119, 119, 119]));
      const result = await measured({ path: await file(`shadow-${level}.png`, bytes) });

      expect(result.full_resolution.log_average_lightness).toBe(lightness);
    },
  );

  it.each(transfer)(
    'decodes green level $green across the sRGB breakpoint before rounding L*',
    async ({ red, green, blue, lightness }) => {
      const data = Uint8Array.of(red, green, blue, 255);
      const [frame] = await fullResolutionMeasures({ width: 1, height: 1, data });
      expect(frame.lightness_percentiles.p50).toBe(lightness);
    },
  );

  it('measures an sRGB JPEG and an RGB PNG of one picture as get_photo_stats measures the target, without Lightroom', async () => {
    const colour = scene(768, 512);
    const encoded = withJpegSegments(Buffer.from(await jpegOf(768, 512, colour)), { icc: iccProfile(PROFILES.srgb) });
    const target = await photoStats(encoded, [
      { name: 'top', ...TOP_THIRD },
      { name: 'bottom', ...BOTTOM_THIRD },
      { name: 'bird', ...SUBJECT },
    ]);
    const regions = [{ name: 'bird', ...SUBJECT }];

    const fromJpeg = await measured({ path: await file('scene.jpg', encoded), regions });
    const fromPng = await measured({ path: await file('scene.png', png(768, 512, colour)), regions });

    const [top, bottom, bird] = target.regions!;
    const withinALevel = { level: 1, fraction: 0.01 };
    expectClose(fromJpeg, target as Measures, withinALevel);
    expectClose(fromJpeg.bands.top_third, top, withinALevel);
    expectClose(fromJpeg.bands.bottom_third, bottom, withinALevel);
    expect(fromJpeg.regions!.map(({ name }) => name)).toEqual(['bird']);
    expectClose(fromJpeg.regions![0], bird, withinALevel);
    expect([fromJpeg.width, fromJpeg.height]).toEqual([768, 512]);
    expect(fromJpeg.profile).toEqual({ name: 'sRGB IEC61966-2.1', space: 'sRGB', assumed: false, conversion: null });

    const exact = gridOf(rgba(768, 512, colour));
    const [whole, topBand] = await measures(exact, [TOP_THIRD]);
    expect(measuresOf(fromPng)).toEqual(measuresOf(whole));
    expect(fromPng.regions![0].channels.red.fraction_at_255).toBeGreaterThan(0.95);
    expect(fromPng.bands.top_third.cast).toEqual(topBand.cast);
    expectClose(fromJpeg, fromPng, { level: 1, fraction: 0.01 });
  });

  it.each(['grey', 'grey16', 'grey-alpha', 'rgb16', 'rgba', 'palette'] as const)(
    'decodes a %s PNG to the pixels it holds',
    async (kind) => {
      const grey = kind.startsWith('grey');
      const colour = (x: number, y: number): Rgb => {
        const [r, g, b] = scene(200, 120)(x, y);
        const level = (x * 3 + y * 5) % 256;
        return grey ? [level, level, level] : kind === 'palette' ? [r, g, b] : [r, (g + x) % 256, (b + y) % 256];
      };

      const result = await measured({ path: await file(`${kind}.png`, png(200, 120, colour, { kind })) });

      expect(measuresOf(result)).toEqual(measuresOf((await measures(gridOf(rgba(200, 120, colour))))[0]));
      expect(result.profile).toEqual({ name: null, space: 'sRGB', assumed: true, conversion: null });
    },
  );

  it('keeps clipping fractions of a full-size reference within one 512 px row of the same picture at 512 px', async () => {
    const full = await measured({ path: await file('full.png', png(2400, 1600, scene(2400, 1600))) });
    const small = await measured({ path: await file('small.png', png(512, 341, scene(512, 341))) });

    for (const [got, want] of [
      [full, small],
      [full.bands.top_third, small.bands.top_third],
    ] as const) {
      expect(Math.abs(got.channels.red.fraction_at_255 - want.channels.red.fraction_at_255)).toBeLessThanOrEqual(0.005);
      expect(Math.abs(got.highlight_fraction - want.highlight_fraction)).toBeLessThanOrEqual(0.005);
    }
    expect(full.channels.red.fraction_at_255).toBeGreaterThan(0.1);
    expect([full.width, full.height]).toEqual([2400, 1600]);
  }, 30_000);

  const STORED_FROM_UPRIGHT: Record<number, (w: number, h: number) => (x: number, y: number) => [number, number]> = {
    2: (w) => (x, y) => [w - 1 - x, y],
    3: (w, h) => (x, y) => [w - 1 - x, h - 1 - y],
    4: (_, h) => (x, y) => [x, h - 1 - y],
    5: () => (x, y) => [y, x],
    6: (w) => (x, y) => [w - 1 - y, x],
    7: (w, h) => (x, y) => [w - 1 - y, h - 1 - x],
    8: (_, h) => (x, y) => [y, h - 1 - x],
  };

  it.each([
    { encode: 'jpeg' as const, orientation: 6 },
    ...[2, 3, 4, 5, 6, 7, 8].map((orientation) => ({ encode: 'png' as const, orientation })),
  ])('turns a $encode with EXIF orientation $orientation upright before measuring', async ({ encode, orientation }) => {
    const [width, height] = [480, 320];
    const backdrop = scene(width, height);
    const upright = (x: number, y: number): Rgb => (x < 96 && y < 64 ? [255, 0, 0] : backdrop(x, y));
    const turnedSides = orientation >= 5;
    const toUpright = STORED_FROM_UPRIGHT[orientation](width, height);
    const stored = (x: number, y: number) => upright(...toUpright(x, y));
    const bytes = async (w: number, h: number, colour: (x: number, y: number) => Rgb, exifOrientation?: number) =>
      encode === 'png'
        ? png(w, h, colour, { exif: { orientation: exifOrientation } })
        : withJpegSegments(Buffer.from(await jpegOf(w, h, colour)), { exif: { orientation: exifOrientation } });
    const regions = [
      { name: 'bird', ...SUBJECT },
      { name: 'corner', x: 0, y: 0, width: 0.2, height: 0.2 },
    ];
    const [storedWidth, storedHeight] = turnedSides ? [height, width] : [width, height];

    const turned = await measured({
      path: await file(`turned-${orientation}.${encode}`, await bytes(storedWidth, storedHeight, stored, orientation)),
      regions,
    });
    const plain = await measured({
      path: await file(`upright.${encode}`, await bytes(width, height, upright)),
      regions,
    });

    expect([turned.width, turned.height]).toEqual([width, height]);
    const tolerance = encode === 'png' ? { level: 0, fraction: 0 } : { level: 1, fraction: 0.01 };
    expectClose(turned, plain, tolerance);
    expectClose(turned.bands.top_third, plain.bands.top_third, tolerance);
    expectClose(turned.bands.bottom_third, plain.bands.bottom_third, tolerance);
    turned.regions!.forEach((region, i) => expectClose(region, plain.regions![i], tolerance));
    expect(turned.regions![0].channels.red.fraction_at_255).toBeGreaterThan(0.95);
    expect(turned.regions![1].channels.green.fraction_at_0).toBeGreaterThan(0.95);
    const corner = turned.regions![1].full_resolution;
    if (encode === 'png') {
      expect(corner).toEqual(plain.regions![1].full_resolution);
      expect([corner.near_clip_any_channel, corner.gamut_clip, corner.full_clip_all_channels]).toEqual([1, 1, 0]);
    } else {
      expect(corner.near_clip_any_channel).toBeGreaterThan(0.95);
      expect(corner.gamut_clip).toBeGreaterThan(0.95);
    }
  });

  const SRGB_TO_P3 = [
    [0.8225, 0.1774, 0],
    [0.0332, 0.9669, 0],
    [0.0171, 0.0724, 0.9108],
  ];
  const SRGB_TO_ADOBE = [
    [0.7152, 0.2848, 0],
    [0, 1, 0],
    [0, 0.0412, 0.9588],
  ];
  const decode = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
  const encodeSrgb = (v: number) => (v <= 0.0031308 ? v * 12.92 : 1.055 * v ** (1 / 2.4) - 0.055);
  const reencoded = (matrix: number[][], curve: (v: number) => number) => (rgb: Rgb) => {
    const linear = rgb.map((level) => decode(level / 255));
    return matrix.map((row) =>
      Math.round(
        255 *
          curve(
            Math.min(
              1,
              Math.max(
                0,
                row.reduce((sum, m, i) => sum + m * linear[i], 0),
              ),
            ),
          ),
      ),
    ) as unknown as Rgb;
  };
  const PATCHES: Rgb[] = [
    [94, 150, 214],
    [70, 98, 42],
    [198, 150, 122],
    [134, 130, 125],
    [90, 90, 94],
    [222, 214, 190],
    [160, 60, 52],
    [40, 44, 50],
  ];
  const patches = (convert: (rgb: Rgb) => Rgb) => (x: number) => convert(PATCHES[Math.floor(x / 32)]);

  it.each([
    {
      name: 'Display P3 in a JPEG',
      space: 'Display P3',
      bytes: async () =>
        withJpegSegments(Buffer.from(await jpegOf(256, 64, patches(reencoded(SRGB_TO_P3, encodeSrgb)))), {
          icc: iccProfile(PROFILES.displayP3),
          iccChunk: 100,
        }),
      extension: 'jpg',
      profileName: 'Display P3',
    },
    {
      name: 'Adobe RGB (1998) in a PNG',
      space: 'Adobe RGB (1998)',
      bytes: () =>
        png(256, 64, patches(reencoded(SRGB_TO_ADOBE, (v) => v ** (256 / 563))), {
          icc: iccProfile(PROFILES.adobeRgb),
        }),
      extension: 'png',
      profileName: 'Adobe RGB (1998)',
    },
    {
      name: "Adobe RGB (1998) named only by a camera JPEG's EXIF",
      space: 'Adobe RGB (1998)',
      bytes: async () =>
        withJpegSegments(
          Buffer.from(await jpegOf(256, 64, patches(reencoded(SRGB_TO_ADOBE, (v) => v ** (256 / 563))))),
          {
            exif: { colorSpace: 0xffff, interopIndex: 'R03' },
          },
        ),
      extension: 'jpg',
      profileName: 'Adobe RGB (1998) by EXIF (ColorSpace uncalibrated, InteropIndex R03)',
    },
  ])('converts $name to sRGB and names the conversion', async ({ space, bytes, extension, profileName }) => {
    const regions = PATCHES.map((_, i) => ({
      name: `patch ${i}`,
      x: (i + 0.25) / 8,
      y: 0.25,
      width: 0.0625,
      height: 0.5,
    }));
    const srgb = await measured({
      path: await file(
        'patches-srgb.png',
        png(
          256,
          64,
          patches((rgb) => rgb),
        ),
      ),
      regions,
    });

    const converted = await measured({ path: await file(`patches.${extension}`, await bytes()), regions });

    expectClose(converted, srgb, { level: 1, fraction: 0.01 });
    converted.regions!.forEach((patch, i) => {
      const want = srgb.regions![i];
      expect(Math.abs(patch.mean_luminance - want.mean_luminance)).toBeLessThanOrEqual(1.5);
      for (const name of ['red', 'green', 'blue'] as const) {
        expect(
          Math.abs(channelMean(patch.channels[name].histogram) - channelMean(want.channels[name].histogram)),
        ).toBeLessThanOrEqual(4);
      }
    });
    expect(converted.profile).toEqual({
      name: profileName,
      space,
      assumed: false,
      conversion: expect.stringContaining(`${space} to sRGB`) as unknown,
    });
  });

  it('measures a PNG with an sRGB chunk as sRGB, not as assumed', async () => {
    const result = await measured({ path: await file('chunk.png', png(32, 32, scene(32, 32), { srgbChunk: true })) });

    expect(result.profile).toEqual({ name: 'sRGB', space: 'sRGB', assumed: false, conversion: null });
  });

  it.each([
    { name: 'no EXIF', exif: undefined },
    { name: 'uncalibrated EXIF without InteropIndex R03', exif: { colorSpace: 0xffff, interopIndex: 'R98' } },
    { name: 'EXIF ColorSpace sRGB', exif: { colorSpace: 1, interopIndex: 'R03' } },
  ])('measures a JPEG without a profile and with $name as sRGB and says the profile was assumed', async ({ exif }) => {
    const bytes = withJpegSegments(Buffer.from(await jpegOf(64, 64, scene(64, 64))), exif ? { exif } : {});

    const result = await measured({ path: await file('untagged.jpg', bytes) });

    expect(result.profile).toEqual({ name: null, space: 'sRGB', assumed: true, conversion: null });
  });

  const ICC_SRGB_V4 = readFileSync(new URL('../fixtures/icc/sRGB_v4_ICC_preference.icc', import.meta.url));

  it("recognises the ICC's published sRGB v4 profile, whose connection space is Lab, as sRGB", async () => {
    const encoded = withJpegSegments(Buffer.from(await jpegOf(96, 64, scene(96, 64))), { icc: ICC_SRGB_V4 });

    const result = await measured({ path: await file('srgb-v4.jpg', encoded) });

    expect(result.profile).toEqual({
      name: 'sRGB v4 ICC preference perceptual intent beta',
      space: 'sRGB',
      assumed: false,
      conversion: null,
    });
    expectClose(result, (await photoStats(encoded)) as Measures, { level: 1, fraction: 0.01 });
  });

  it('refuses an altered copy of the sRGB v4 profile by name', async () => {
    const altered = Buffer.from(ICC_SRGB_V4);
    altered[30_000] ^= 0xff;
    const encoded = withJpegSegments(Buffer.from(await jpegOf(32, 32, scene(32, 32))), { icc: altered });

    expect(await refusal({ path: await file('srgb-v4-altered.jpg', encoded) })).toMatch(
      /sRGB v4 ICC preference perceptual intent beta.*export.*sRGB/,
    );
  });

  it('converts 16-bit samples from their profile before rounding to 8 bits', async () => {
    const bytes = png(16, 16, () => [14268, 32650, 16000], {
      kind: 'rgb16',
      wideLevels: true,
      icc: iccProfile(PROFILES.displayP3),
    });

    const result = await measured({ path: await file('p3-16.png', bytes) });

    expect(result.channels.red.fraction_at_0).toBe(1);
    expect(result.channels.green.histogram[129 >> 2]).toBe(1);
    expect(result.channels.blue.histogram[53 >> 2]).toBe(1);
  });

  it.each([
    {
      name: 'a JPEG tagged ProPhoto',
      file: 'prophoto.jpg',
      bytes: async () =>
        withJpegSegments(Buffer.from(await jpegOf(32, 32, scene(32, 32))), { icc: iccProfile(PROFILES.proPhoto) }),
      reason: /ProPhoto RGB.*export.*sRGB/i,
    },
    {
      name: 'a JPEG tagged with a CMYK profile',
      file: 'cmyk.jpg',
      bytes: async () =>
        withJpegSegments(Buffer.from(await jpegOf(32, 32, scene(32, 32))), {
          icc: iccProfile({ ...PROFILES.srgb, name: 'Coated FOGRA39', colorSpace: 'CMYK' }),
        }),
      reason: /Coated FOGRA39.*export.*sRGB/i,
    },
    {
      name: 'an interlaced PNG',
      file: 'interlaced.png',
      bytes: () => png(32, 32, scene(32, 32), { interlaced: true }),
      reason: /interlaced/i,
    },
    {
      name: 'a TIFF',
      file: 'reference.tif',
      bytes: () => Buffer.from([0x49, 0x49, 0x2a, 0x00, 8, 0, 0, 0, 0, 0]),
      reason: /TIFF.*JPEG or PNG/i,
    },
    {
      name: 'a file that is neither JPEG nor PNG',
      file: 'notes.txt',
      bytes: () => Buffer.from('not a picture'),
      reason: /neither a JPEG nor a PNG/i,
    },
  ])('refuses $name with its reason', async ({ file: name, bytes, reason }) => {
    const error = await refusal({ path: await file(name, await bytes()) });

    expect(error).toMatch(reason);
  });

  it("measures a profileless PNG that kept a camera's Adobe RGB EXIF as assumed sRGB", async () => {
    const bytes = png(8, 8, () => [64, 200, 50], { exif: { colorSpace: 0xffff, interopIndex: 'R03' } });

    const result = await measured({ path: await file('inherited-exif.png', bytes) });

    expect(result.profile).toEqual({ name: null, space: 'sRGB', assumed: true, conversion: null });
    expect(result.channels.red.fraction_at_0).toBe(0);
  });

  it('refuses a PNG cut short before its IEND chunk', async () => {
    const whole = png(8, 8, scene(8, 8));

    expect(await refusal({ path: await file('truncated.png', whole.subarray(0, whole.length - 12)) })).toMatch(/IEND/);
  });

  it('refuses a PNG whose chunk CRC is wrong', async () => {
    const bytes = png(8, 8, scene(8, 8));
    bytes[32] ^= 0x01;

    expect(await refusal({ path: await file('bad-crc.png', bytes) })).toMatch(/IHDR.*CRC/);
  });

  it('refuses a path that is not a regular file', async () => {
    const directory = path.join(folder, 'a-folder.png');
    await mkdir(directory);

    expect(await refusal({ path: directory })).toMatch(/not a regular file/);
  });

  it.skipIf(process.platform === 'win32')('refuses a named pipe without waiting for a writer', async () => {
    const fifo = path.join(folder, 'pipe.png');
    execFileSync('mkfifo', [fifo]);

    expect(await refusal({ path: fifo })).toMatch(/not a regular file/);
  });

  it.skipIf(process.platform === 'win32')('refuses a Unix socket as not a regular file', async () => {
    const socketPath = path.join(folder, 'socket.png');
    const server = createServer();
    await new Promise<void>((resolve) => server.listen(socketPath, resolve));
    try {
      expect(await refusal({ path: socketPath })).toMatch(/not a regular file/);
    } finally {
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  });

  it.skipIf(process.platform === 'win32')('refuses a link to a named pipe without waiting for a writer', async () => {
    const fifo = path.join(folder, 'linked-pipe');
    execFileSync('mkfifo', [fifo]);
    const link = path.join(folder, 'link-to-pipe.png');
    await symlink(fifo, link);

    expect(await refusal({ path: link })).toMatch(/not a regular file/);
  });

  const PIXEL_CAP = 110_000_000;
  const MIB = 1024 * 1024;

  it('refuses a file over its size cap before reading it, a cap that admits a 16-bit RGBA PNG at the pixel cap', async () => {
    const [width, height] = [12_000, Math.floor(PIXEL_CAP / 12_000)];
    const rawBytes = height * (1 + width * 8);
    const storedPng =
      8 + 25 + rawBytes + 2 + 5 * Math.ceil(rawBytes / 65_535) + 4 + 12 * Math.ceil(rawBytes / 2 ** 31) + 12;
    const large = await file('large.png', PNG_SIGNATURE);
    await truncate(large, 2 * 1024 * MIB);

    const error = await refusal({ path: large });

    const cap = /reads files up to (\d+) MiB/.exec(error);
    expect(cap).not.toBeNull();
    expect(Number(cap![1]) * MIB).toBeGreaterThanOrEqual(storedPng);
  });

  const fullChroma = (bytes: Buffer) => {
    const frame = bytes.indexOf(Buffer.from([0xff, 0xc0]));
    return { frame, components: [0, 1, 2].map((i) => bytes[frame + 11 + i * 3]) };
  };

  it('measures a small full-chroma (4:4:4) JPEG', async () => {
    const bytes = Buffer.from(await jpegOf(64, 48, scene(64, 48)));
    expect(fullChroma(bytes).components).toEqual([0x11, 0x11, 0x11]);

    const result = await measured({ path: await file('full-chroma.jpg', bytes) });

    expect([result.width, result.height]).toEqual([64, 48]);
  });

  it('admits a 100-megapixel PNG past the size checks, reaching its image data', async () => {
    const bytes = Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(12_000, 8_334, 8, 0),
      pngChunk('IDAT', deflateSync(Buffer.alloc(16))),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);

    expect(await refusal({ path: await file('panorama.png', bytes) })).toMatch(/image data is cut short/);
  });

  it.each([
    {
      name: 'a PNG',
      bytes: () =>
        Buffer.concat([
          PNG_SIGNATURE,
          pngHeader(11_000, 11_000),
          pngChunk('IDAT', deflateSync(Buffer.alloc(16))),
          pngChunk('IEND', Buffer.alloc(0)),
        ]),
    },
    {
      name: 'a JPEG',
      bytes: async () => {
        const encoded = Buffer.from(await jpegOf(16, 16, scene(16, 16)));
        const frame = encoded.indexOf(Buffer.from([0xff, 0xc0]));
        encoded.writeUInt16BE(11_000, frame + 5);
        encoded.writeUInt16BE(11_000, frame + 7);
        return encoded;
      },
    },
  ])('refuses $name over 110 megapixels before decoding it', async ({ name, bytes }) => {
    expect(await refusal({ path: await file(`huge-${name.slice(2)}`, await bytes()) })).toMatch(
      /11000.11000.*up to 110 megapixels/,
    );
  });

  it('decodes PNG image data spread over several IDAT chunks as one stream', async () => {
    const colour = scene(200, 120);
    const whole = png(200, 120, colour);
    const at = whole.indexOf(Buffer.from('IDAT', 'latin1')) - 4;
    const data = whole.subarray(at + 8, at + 8 + whole.readUInt32BE(at));
    const cuts = [0, 7, Math.floor(data.length / 2), data.length];
    const split = Buffer.concat([
      whole.subarray(0, at),
      ...cuts.slice(1).map((end, i) => pngChunk('IDAT', data.subarray(cuts[i], end))),
      whole.subarray(at + 12 + data.length),
    ]);

    const result = await measured({ path: await file('split-idat.png', split) });

    expect(measuresOf(result)).toEqual(measuresOf((await measures(gridOf(rgba(200, 120, colour))))[0]));
  });

  const blackRgba16 = (width: number, height: number) =>
    Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(width, height, 16, 6),
      pngChunk('IDAT', deflateSync(Buffer.alloc(height * (1 + width * 8)), { level: 1 })),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);

  it('decodes a 16-bit RGBA PNG at the pixel cap within its memory', async () => {
    const [width, height] = [12_000, Math.floor(PIXEL_CAP / 12_000)];

    const decoded = await decodeReference(blackRgba16(width, height), PIXEL_CAP, { edge: MEASURE_EDGE });

    expect(decoded.kind === 'measured' && [decoded.width, decoded.height]).toEqual([width, height]);
  }, 120_000);

  it('measures the full-resolution block of a 24-megapixel 16-bit RGBA PNG within its memory', async () => {
    const [width, height] = [6_000, 4_000];

    const result = await measured({ path: await file('twenty-four.png', blackRgba16(width, height)) });

    expect([result.width, result.height]).toEqual([width, height]);
    expect(result.full_resolution).toEqual({
      colourfulness: 0,
      log_average_lightness: 0,
      near_clip_any_channel: 0,
      full_clip_all_channels: 0,
      crushed: 1,
      gamut_clip: 0,
      lightness_percentiles: { p1: 0, p50: 0, p99: 0 },
    });
  }, 120_000);

  it('refuses PNG image data whose compressed stream is cut off, as zlib names it', async () => {
    const stream = deflateSync(Buffer.alloc(8 * (1 + 8 * 3), 7));
    const bytes = Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(8, 8),
      pngChunk('IDAT', stream.subarray(0, stream.length - 6)),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);
    const reference = await file('cut-stream.png', bytes);

    expect(await refusal({ path: reference })).toBe(`${reference} was not measured: unexpected end of file`);
  });

  it.each([
    { side: 'width', offset: 7 },
    { side: 'height', offset: 5 },
  ])('refuses a JPEG whose frame header gives a $side of 0, with its reason', async ({ offset }) => {
    const source = readFileSync(decodeFixture('restart-rows-420.jpg'));
    const frame = source.indexOf(Buffer.from([0xff, 0xc0]));
    const scan = source.indexOf(Buffer.from([0xff, 0xda]));
    const bytes = Buffer.concat([
      source.subarray(0, scan + 2 + source.readUInt16BE(scan + 2)),
      Buffer.from([0xff, 0xd9]),
    ]);
    bytes.writeUInt16BE(0, frame + offset);

    expect(await refusal({ path: await file(`zero-${offset}.jpg`, bytes) })).toMatch(/The JPEG has no pixels\.$/);
  });

  it('runs its decoder in a memory that cannot grow past 3 GiB', () => {
    const module = new WebAssembly.Module(readFileSync(new URL('../../dist/measure-image.wasm', import.meta.url)));
    const imports = Object.fromEntries(WebAssembly.Module.imports(module).map(({ name }) => [name, () => 0]));
    const { memory } = new WebAssembly.Instance(module, { wasi_snapshot_preview1: imports }).exports as {
      memory: WebAssembly.Memory;
    };
    const pages = memory.buffer.byteLength / 65_536;

    expect(() => memory.grow(3 * 16_384 - pages + 1)).toThrow(RangeError);
  });

  const pngOfStreams = (width: number, height: number, parts: Buffer[]) =>
    Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(width, height),
      ...parts.map((part) => pngChunk('IDAT', part)),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);
  const rgbRows = (width: number, height: number) =>
    Buffer.concat(
      Array.from({ length: height }, (_, y) =>
        Buffer.from([0, ...Array.from({ length: width * 3 }, (_, i) => (i * 7 + y * 13) % 256)]),
      ),
    );
  const adler32 = (data: Buffer) => {
    let [a, b] = [1, 0];
    for (const byte of data) [a, b] = [(a + byte) % 65_521, (b + ((a + byte) % 65_521)) % 65_521];
    const out = Buffer.alloc(4);
    out.writeUInt32BE(((b << 16) | a) >>> 0);
    return out;
  };

  it('measures a 1x1 PNG whose stream ends in a later IDAT than its last pixel byte', async () => {
    const stream = deflateSync(rgbRows(1, 1));
    expect(stream.length).toBe(12);

    const result = await measured({
      path: await file('split-1x1.png', pngOfStreams(1, 1, [stream.subarray(0, 7), stream.subarray(7)])),
    });

    expect([result.width, result.height]).toEqual([1, 1]);
  });

  it('measures a 32x32 PNG whose sync-flushed data fills its rows before the end marker arrives', async () => {
    const rows = rgbRows(32, 32);
    const flushed = deflateSync(rows, { finishFlush: zlib.Z_SYNC_FLUSH });
    const end = Buffer.concat([Buffer.from([0x03, 0x00]), adler32(rows)]);

    const result = await measured({
      path: await file('sync-flushed.png', pngOfStreams(32, 32, [flushed.subarray(0, 2), flushed.subarray(2), end])),
    });

    expect([result.width, result.height]).toEqual([32, 32]);
  });

  it('measures a PNG whose second IDAT holds only the final empty block and Adler-32', async () => {
    const rows = rgbRows(16, 8);
    const end = Buffer.concat([Buffer.from([0x03, 0x00]), adler32(rows)]);

    const result = await measured({
      path: await file(
        'end-alone.png',
        pngOfStreams(16, 8, [deflateSync(rows, { finishFlush: zlib.Z_SYNC_FLUSH }), end]),
      ),
    });

    expect([result.width, result.height]).toEqual([16, 8]);
  });

  it('measures a PNG whose image stream is split into two IDATs at every byte', async () => {
    const rows = rgbRows(3, 2);
    const stream = deflateSync(rows);
    const [reference] = await measures(
      gridOf(rgba(3, 2, (x, y) => [...rows.subarray(y * 10 + 1 + x * 3, y * 10 + 4 + x * 3)] as unknown as Rgb)),
    );

    for (let cut = 1; cut < stream.length; cut++) {
      const result = await measured({
        path: await file(`split-${cut}.png`, pngOfStreams(3, 2, [stream.subarray(0, cut), stream.subarray(cut)])),
      });
      expect(measuresOf(result), `split after byte ${cut}`).toEqual(measuresOf(reference));
    }
  });

  it('refuses PNG image data one byte longer than its header allows', async () => {
    const reference = await file('one-over.png', pngOfStreams(1, 1, [deflateSync(Buffer.from([0, 1, 2, 3, 4]))]));

    expect(await refusal({ path: reference })).toBe(
      `${reference} was not measured: The PNG image data is larger than its header's 1×1 pixels allow.`,
    );
  });

  it('refuses PNG image data that inflates past the size its header gives', async () => {
    const bytes = Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(4, 4),
      pngChunk('IDAT', deflateSync(Buffer.alloc(10_000_000))),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);

    expect(await refusal({ path: await file('bomb.png', bytes) })).toMatch(/image data.*larger than/);
  });

  it('refuses a PNG colour profile that inflates past 16 MiB', async () => {
    const bytes = Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(4, 4),
      pngChunk('iCCP', Buffer.concat([Buffer.from('big\0\0', 'latin1'), deflateSync(Buffer.alloc(17 * 1024 * 1024))])),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);

    expect(await refusal({ path: await file('icc-bomb.png', bytes) })).toMatch(/colour profile.*16 MiB/);
  });

  it('measures a PNG to JSON byte-identical to the TypeScript resample of the same pixels turned upright', async () => {
    const [width, height] = [1203, 677];
    const colour = (x: number, y: number): Rgb => [(x * 7 + y * 3) % 256, (x * x + 5 * y) % 251, (x ^ y) & 255];
    const upright = rgba(width, height, colour);
    const stored = (x: number, y: number): Rgb => {
      const at = ((height - 1 - x) * width + y) * 4;
      return [upright.data[at], upright.data[at + 1], upright.data[at + 2]];
    };
    const regions = [
      { name: 'bird', ...SUBJECT },
      { name: 'corner', x: 0, y: 0, width: 0.2, height: 0.2 },
    ];
    const reference = await file('varied-8.png', png(height, width, stored, { exif: { orientation: 8 } }));

    const result = await measured({ path: reference, regions });

    const grid = gridOf(upright);
    const [frame, top, bottom, ...areas] = await measures(grid, [TOP_THIRD, BOTTOM_THIRD, ...regions]);
    expect(result.full_resolution.lightness_percentiles.p99).toBeGreaterThan(0);
    expect(JSON.stringify(result, (key, value: unknown) => (key === 'full_resolution' ? undefined : value))).toBe(
      JSON.stringify({
        path: reference,
        width,
        height,
        profile: { name: null, space: 'sRGB', assumed: true, conversion: null },
        ...frame,
        sharpness: sharpness(grid),
        bands: { top_third: measuresOf(top), bottom_third: measuresOf(bottom) },
        regions: regions.map(({ name }, i) => ({ name, ...areas[i] })),
      }),
    );
  });

  it("gives F11's clipping exception only to the 4:2:0 fixtures with blown saturated edges", () => {
    const excepted = Object.keys(LIBJPEG_TURBO.fixtures).filter((name) =>
      blownSaturated420(readFileSync(decodeFixture(name)), LIBJPEG_TURBO.fixtures[name]),
    );

    expect(excepted).toEqual(['saturated.jpg', 'saturated-no-restart.jpg', 'saturated-progressive.jpg']);
  });

  it("holds reference measures from libjpeg-turbo's full-scale decode of each fixture", () => {
    expect(LIBJPEG_TURBO.decoder).toMatch(/^libjpeg-turbo version \d+\.\d+\.\d+/);
    expect(LIBJPEG_TURBO.command).toBe('djpeg -ppm <fixture>');
  });

  it.each([
    { name: 'a baseline JPEG with restart markers every MCU row', fixture: 'restart-rows-420.jpg', size: [1088, 816] },
    {
      name: 'a full-chroma JPEG with restart markers every MCU row',
      fixture: 'restart-rows-444.jpg',
      size: [1088, 816],
    },
    { name: 'a progressive JPEG', fixture: 'progressive.jpg', size: [1088, 816] },
    { name: 'a JPEG turned by EXIF orientation 6', fixture: 'rotated-6.jpg', size: [1088, 816] },
    { name: 'a JPEG without restart markers', fixture: 'no-restart.jpg', size: [1088, 816] },
    {
      name: 'a JPEG whose restart markers do not fall on rows',
      fixture: 'restart-blocks-unaligned.jpg',
      size: [1088, 816],
    },
    { name: 'a 4:2:0 JPEG with blown saturated edges, in strips', fixture: 'saturated.jpg', size: [1088, 816] },
    {
      name: 'a full-chroma JPEG with blown saturated edges, in strips',
      fixture: 'saturated-444.jpg',
      size: [1088, 816],
    },
    {
      name: 'a 4:2:0 JPEG with blown saturated edges, decoded whole',
      fixture: 'saturated-no-restart.jpg',
      size: [1088, 816],
    },
    {
      name: 'a progressive 4:2:0 JPEG with blown saturated edges',
      fixture: 'saturated-progressive.jpg',
      size: [1088, 816],
    },
    { name: 'a JPEG whose last strip is one row', fixture: 'short-strip-2048x241.jpg', size: [2048, 241] },
    { name: 'a JPEG whose last strip is two rows', fixture: 'short-strip-1600x962.jpg', size: [1600, 962] },
    { name: 'a JPEG whose last of 8-row strips is one row', fixture: 'short-strip-3000x1921.jpg', size: [3000, 1921] },
    { name: 'a JPEG two rows tall', fixture: 'two-rows.jpg', size: [2048, 2] },
    { name: 'a JPEG of thin lines', fixture: 'lines.jpg', size: [1024, 768] },
    { name: 'a full-chroma JPEG of thin lines', fixture: 'lines-444.jpg', size: [1024, 768] },
  ])(
    'measures $name within the decoder tolerances of libjpeg-turbo, native clip shares within 0.003 for decoder rounding at sharp near-white edges',
    async ({ fixture, size }) => {
      const path = decodeFixture(fixture);

      const result = await measured({ path });

      expect([result.width, result.height]).toEqual(size);
      expect(result.profile).toEqual({ name: null, space: 'sRGB', assumed: true, conversion: null });
      expectFixtureWithinDecoderTolerance(fixture, result);
      expectFullResolutionWithinDecoderTolerance(fixture, result.full_resolution);
    },
  );

  it('measures clipping a 512 px grid averages away in the full-resolution block of a region', async () => {
    const stripes = (x: number): Rgb => (x % 5 === 0 ? [255, 255, 255] : [200, 200, 200]);

    const result = await measured({
      path: await file('stripes.png', png(2560, 1600, stripes)),
      regions: [{ name: 'subject', x: 0.25, y: 0.25, width: 0.5, height: 0.5 }],
    });

    const [subject] = result.regions!;
    expect(subject.full_resolution.full_clip_all_channels).toBe(0.2);
    expect(subject.full_resolution.near_clip_any_channel).toBe(0.2);
    expect(subject.channels.red.histogram[211 >> 2]).toBe(1);
    for (const name of ['red', 'green', 'blue'] as const) expect(subject.channels[name].fraction_at_255).toBe(0);
  });

  it.each([
    {
      name: 'eight equal patches at and near the clipping levels',
      width: 80,
      colour: (x: number): Rgb =>
        (
          [
            [255, 255, 255],
            [250, 10, 10],
            [255, 0, 0],
            [80, 150, 255],
            [100, 170, 255],
            [3, 3, 3],
            [4, 3, 3],
            [249, 249, 249],
          ] as Rgb[]
        )[Math.floor(x / 10)],
      expected: { near_clip_any_channel: 0.625, full_clip_all_channels: 0.125, crushed: 0.125, gamut_clip: 0.25 },
    },
    {
      name: '2 % black, 96 % grey 119 and 2 % white',
      width: 100,
      colour: (x: number): Rgb => (x < 2 ? [0, 0, 0] : x >= 98 ? [255, 255, 255] : [119, 119, 119]),
      expected: { lightness_percentiles: { p1: 0, p50: 50, p99: 100 } },
    },
  ])('measures $name at full resolution', async ({ width, colour, expected }) => {
    const result = await measured({ path: await file(`full-${width}.png`, png(width, 10, colour)) });

    const block = result.full_resolution;
    for (const [key, value] of Object.entries(expected)) {
      if (typeof value === 'number')
        expect(Math.abs((block[key as keyof FullResolution] as number) - value)).toBeLessThanOrEqual(1e-6);
      else expect(block[key as keyof FullResolution]).toEqual(value);
    }
  });

  it('gives the whole frame and each region a full-resolution block, and the bands none', async () => {
    const bytes = png(120, 80, scene(120, 80));

    const plain = await measured({ path: await file('blocks.png', bytes) });
    const withRegions = await measured({
      path: await file('blocks.png', bytes),
      regions: [
        { name: 'bird', ...SUBJECT },
        { name: 'sky', ...TOP_THIRD },
      ],
    });

    expect(Object.keys(plain.full_resolution)).toEqual([
      'colourfulness',
      'log_average_lightness',
      'near_clip_any_channel',
      'full_clip_all_channels',
      'crushed',
      'gamut_clip',
      'lightness_percentiles',
    ]);
    expect(plain.regions).toBeUndefined();
    expect('full_resolution' in plain.bands.top_third).toBe(false);
    expect('full_resolution' in plain.bands.bottom_third).toBe(false);
    expect(withRegions.full_resolution).toEqual(plain.full_resolution);
    expect(withRegions.regions!.map(({ full_resolution }) => full_resolution.near_clip_any_channel)).toEqual([1, 0]);
  });

  it('refuses a CMYK JPEG with its reason', async () => {
    expect(await refusal({ path: decodeFixture('cmyk.jpg') })).toMatch(
      /^.*: The JPEG holds CMYK colour, which the image codec does not read; export the reference as an sRGB JPEG or PNG and measure that file\.$/,
    );
  });

  it('refuses a missing file, naming it', async () => {
    const missing = path.join(folder, 'missing.jpg');

    expect(await refusal({ path: missing })).toContain(missing);
  });

  it.each([
    { name: 'a relative path', args: { path: 'reference.jpg' }, message: /absolute/ },
    {
      name: 'a region past the frame',
      args: { path: '/reference.jpg', regions: [{ name: 'edge', x: 0.8, y: 0, width: 0.3, height: 1 }] },
      message: /fit within/,
    },
    {
      name: 'two regions with one name',
      args: {
        path: '/reference.jpg',
        regions: [
          { name: 'bird', ...SUBJECT },
          { name: 'bird', ...TOP_THIRD },
        ],
      },
      message: /unique/,
    },
  ])('refuses $name at the boundary', async ({ args, message }) => {
    expect(await refusal(args)).toMatch(message);
  });
});
