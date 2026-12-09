import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { mkdir, mkdtemp, rm, truncate, writeFile } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { constants as zlib, deflateSync } from 'node:zlib';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import jpeg from 'jpeg-js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { photoStats } from '../../src/catalog/photo-stats.js';
import { measuredImage, measures, regionMeasures } from '../../src/catalog/image-measures.js';
import { pixelBox, readJpegHeader } from '../../src/export/rendered-image.js';
import { dataOf, envelopeOf } from '../helpers/envelope.js';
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

type Measures = ReturnType<typeof measures>;

interface MeasuredImage extends Measures {
  path: string;
  width: number;
  height: number;
  profile: { name: string | null; space: string; assumed: boolean; conversion: string | null };
  bands: { top_third: Measures; bottom_third: Measures };
  regions?: ({ name: string } & Measures)[];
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
  jpeg.encode(rgba(width, height, colour), 100).data;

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

const noLightroom = createCallToolHandler({
  admitted: () => null,
  dispatcher: {
    call: async () => {
      throw new Error('measure_image called Lightroom');
    },
  },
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

const F11 = { luma: 0.04, channel: 0.06, clipping: 0.001, cast: 0.1 };
const BLOWN_SATURATED_420_CLIPPING = 0.003;
const l1 = (got: number[], want: number[]) => got.reduce((total, share, bin) => total + Math.abs(share - want[bin]), 0);

function expectWithinDecoderTolerance(actual: Measures, expected: Measures, clipping = F11.clipping) {
  expect(l1(actual.histogram, expected.histogram)).toBeLessThanOrEqual(F11.luma);
  for (const name of ['red', 'green', 'blue'] as const) {
    const [got, want] = [actual.channels[name], expected.channels[name]];
    expect(l1(got.histogram, want.histogram)).toBeLessThanOrEqual(F11.channel);
    expect(Math.abs(got.fraction_at_0 - want.fraction_at_0)).toBeLessThanOrEqual(clipping);
    expect(Math.abs(got.fraction_at_255 - want.fraction_at_255)).toBeLessThanOrEqual(clipping);
  }
  expect(actual.cast.a === null).toBe(expected.cast.a === null);
  if (actual.cast.a !== null && expected.cast.a !== null && actual.cast.b !== null && expected.cast.b !== null) {
    expect(Math.abs(actual.cast.a - expected.cast.a)).toBeLessThanOrEqual(F11.cast);
    expect(Math.abs(actual.cast.b - expected.cast.b)).toBeLessThanOrEqual(F11.cast);
  }
}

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
  it('measures an sRGB JPEG and an RGB PNG of one picture as get_photo_stats measures the target, without Lightroom', async () => {
    const colour = scene(768, 512);
    const encoded = withJpegSegments(Buffer.from(jpegOf(768, 512, colour)), { icc: iccProfile(PROFILES.srgb) });
    const target = photoStats(encoded, [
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

    const exact = measuredImage(rgba(768, 512, colour));
    expect(measuresOf(fromPng)).toEqual(measures(exact));
    expect(fromPng.regions![0].channels.red.fraction_at_255).toBeGreaterThan(0.95);
    expect(fromPng.bands.top_third.cast).toEqual(measures(exact, { x: 0, y: 0, width: 512, height: 114 }).cast);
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

      expect(measuresOf(result)).toEqual(measures(measuredImage(rgba(200, 120, colour))));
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
  });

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
    const bytes = (w: number, h: number, colour: (x: number, y: number) => Rgb, exifOrientation?: number) =>
      encode === 'png'
        ? png(w, h, colour, { exif: { orientation: exifOrientation } })
        : withJpegSegments(Buffer.from(jpegOf(w, h, colour)), { exif: { orientation: exifOrientation } });
    const regions = [
      { name: 'bird', ...SUBJECT },
      { name: 'corner', x: 0, y: 0, width: 0.2, height: 0.2 },
    ];
    const [storedWidth, storedHeight] = turnedSides ? [height, width] : [width, height];

    const turned = await measured({
      path: await file(`turned-${orientation}.${encode}`, bytes(storedWidth, storedHeight, stored, orientation)),
      regions,
    });
    const plain = await measured({ path: await file(`upright.${encode}`, bytes(width, height, upright)), regions });

    expect([turned.width, turned.height]).toEqual([width, height]);
    const tolerance = encode === 'png' ? { level: 0, fraction: 0 } : { level: 1, fraction: 0.01 };
    expectClose(turned, plain, tolerance);
    expectClose(turned.bands.top_third, plain.bands.top_third, tolerance);
    expectClose(turned.bands.bottom_third, plain.bands.bottom_third, tolerance);
    turned.regions!.forEach((region, i) => expectClose(region, plain.regions![i], tolerance));
    expect(turned.regions![0].channels.red.fraction_at_255).toBeGreaterThan(0.95);
    expect(turned.regions![1].channels.green.fraction_at_0).toBeGreaterThan(0.95);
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
      bytes: () =>
        withJpegSegments(Buffer.from(jpegOf(256, 64, patches(reencoded(SRGB_TO_P3, encodeSrgb)))), {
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
      bytes: () =>
        withJpegSegments(Buffer.from(jpegOf(256, 64, patches(reencoded(SRGB_TO_ADOBE, (v) => v ** (256 / 563))))), {
          exif: { colorSpace: 0xffff, interopIndex: 'R03' },
        }),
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

    const converted = await measured({ path: await file(`patches.${extension}`, bytes()), regions });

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
      conversion: expect.stringMatching(new RegExp(`${space.replace(/[()]/g, '\\$&')} to sRGB`)) as unknown,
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
    const bytes = withJpegSegments(Buffer.from(jpegOf(64, 64, scene(64, 64))), exif ? { exif } : {});

    const result = await measured({ path: await file('untagged.jpg', bytes) });

    expect(result.profile).toEqual({ name: null, space: 'sRGB', assumed: true, conversion: null });
  });

  const ICC_SRGB_V4 = readFileSync(new URL('../fixtures/icc/sRGB_v4_ICC_preference.icc', import.meta.url));

  it("recognises the ICC's published sRGB v4 profile, whose connection space is Lab, as sRGB", async () => {
    const encoded = withJpegSegments(Buffer.from(jpegOf(96, 64, scene(96, 64))), { icc: ICC_SRGB_V4 });

    const result = await measured({ path: await file('srgb-v4.jpg', encoded) });

    expect(result.profile).toEqual({
      name: 'sRGB v4 ICC preference perceptual intent beta',
      space: 'sRGB',
      assumed: false,
      conversion: null,
    });
    expectClose(result, photoStats(encoded) as Measures, { level: 1, fraction: 0.01 });
  });

  it('refuses an altered copy of the sRGB v4 profile by name', async () => {
    const altered = Buffer.from(ICC_SRGB_V4);
    altered[30_000] ^= 0xff;
    const encoded = withJpegSegments(Buffer.from(jpegOf(32, 32, scene(32, 32))), { icc: altered });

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
      bytes: () => withJpegSegments(Buffer.from(jpegOf(32, 32, scene(32, 32))), { icc: iccProfile(PROFILES.proPhoto) }),
      reason: /ProPhoto RGB.*export.*sRGB/i,
    },
    {
      name: 'a JPEG tagged with a CMYK profile',
      file: 'cmyk.jpg',
      bytes: () =>
        withJpegSegments(Buffer.from(jpegOf(32, 32, scene(32, 32))), {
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
    const error = await refusal({ path: await file(name, bytes()) });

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
    const bytes = Buffer.from(jpegOf(64, 48, scene(64, 48)));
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
      bytes: () => {
        const encoded = Buffer.from(jpegOf(16, 16, scene(16, 16)));
        const frame = encoded.indexOf(Buffer.from([0xff, 0xc0]));
        encoded.writeUInt16BE(11_000, frame + 5);
        encoded.writeUInt16BE(11_000, frame + 7);
        return encoded;
      },
    },
  ])('refuses $name over 110 megapixels before decoding it', async ({ name, bytes }) => {
    expect(await refusal({ path: await file(`huge-${name.slice(2)}`, bytes()) })).toMatch(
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

    expect(measuresOf(result)).toEqual(measures(measuredImage(rgba(200, 120, colour))));
  });

  it('decodes a 16-bit RGBA PNG at the pixel cap within its memory', async () => {
    const [width, height] = [12_000, Math.floor(PIXEL_CAP / 12_000)];
    const bytes = Buffer.concat([
      PNG_SIGNATURE,
      pngHeader(width, height, 16, 6),
      pngChunk('IDAT', deflateSync(Buffer.alloc(height * (1 + width * 8)), { level: 1 })),
      pngChunk('IEND', Buffer.alloc(0)),
    ]);

    const result = await measured({ path: await file('at-cap.png', bytes) });

    expect([result.width, result.height]).toEqual([width, height]);
    expect(result.channels.red.fraction_at_0).toBe(1);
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
    const reference = measures(
      measuredImage(rgba(3, 2, (x, y) => [...rows.subarray(y * 10 + 1 + x * 3, y * 10 + 4 + x * 3)] as unknown as Rgb)),
    );

    for (let cut = 1; cut < stream.length; cut++) {
      const result = await measured({
        path: await file(`split-${cut}.png`, pngOfStreams(3, 2, [stream.subarray(0, cut), stream.subarray(cut)])),
      });
      expect(measuresOf(result), `split after byte ${cut}`).toEqual(reference);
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

    const grid = measuredImage(upright);
    const band = (region: typeof TOP_THIRD) => measures(grid, pixelBox(region, grid.width, grid.height));
    expect(JSON.stringify(result)).toBe(
      JSON.stringify({
        path: reference,
        width,
        height,
        profile: { name: null, space: 'sRGB', assumed: true, conversion: null },
        ...measures(grid),
        bands: { top_third: band(TOP_THIRD), bottom_third: band(BOTTOM_THIRD) },
        regions: regionMeasures(grid, regions),
      }),
    );
  });

  const decodeFixture = (name: string) =>
    fileURLToPath(new URL(`../../../measure-image/fixtures/${name}`, import.meta.url));

  const LIBJPEG_TURBO = JSON.parse(readFileSync(decodeFixture('references.json'), 'utf8')) as {
    decoder: string;
    command: string;
    fixtures: Record<string, Measures>;
  };

  const blownSaturated420 = (bytes: Buffer, reference: Measures) => {
    const sampling = readJpegHeader(bytes).frame?.sampling ?? [];
    const subsampled =
      sampling.length === 3 &&
      sampling[0].h === 2 &&
      sampling[0].v === 2 &&
      sampling.slice(1).every(({ h, v }) => h === 1 && v === 1);
    const channels = Object.values(reference.channels);
    return (
      subsampled &&
      channels.some((channel) => channel.fraction_at_255 > 0) &&
      channels.some((channel) => channel.fraction_at_0 > 0)
    );
  };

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
  ])('measures $name within the decoder tolerances of libjpeg-turbo', async ({ fixture, size }) => {
    const path = decodeFixture(fixture);
    const reference = LIBJPEG_TURBO.fixtures[fixture];
    const clipping = blownSaturated420(readFileSync(path), reference) ? BLOWN_SATURATED_420_CLIPPING : F11.clipping;

    const result = await measured({ path });

    expect([result.width, result.height]).toEqual(size);
    expect(result.profile).toEqual({ name: null, space: 'sRGB', assumed: true, conversion: null });
    expectWithinDecoderTolerance(result, reference, clipping);
  });

  it('refuses a CMYK JPEG with its reason', async () => {
    expect(await refusal({ path: decodeFixture('cmyk.jpg') })).toMatch(
      /CMYK colour, which measure_image does not read; export the reference as an sRGB JPEG or PNG/,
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
