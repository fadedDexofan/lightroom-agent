import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { mkdir, mkdtemp, rm, truncate, writeFile } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { deflateSync } from 'node:zlib';
import { tmpdir } from 'node:os';
import path from 'node:path';
import jpeg from 'jpeg-js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { photoStats } from '../../src/catalog/photo-stats.js';
import { measuredImage, measures } from '../../src/catalog/image-measures.js';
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
    expect(measuresOf(fromJpeg)).toEqual(measuresOf(target as Measures));
    expect(measuresOf(fromJpeg.bands.top_third)).toEqual(measuresOf(top));
    expect(measuresOf(fromJpeg.bands.bottom_third)).toEqual(measuresOf(bottom));
    expect(fromJpeg.regions).toEqual([bird]);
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
    expect(measuresOf(result)).toEqual(measuresOf(photoStats(encoded) as Measures));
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

  it("refuses a full-chroma JPEG whose decode would pass the decoder's memory budget, before decoding", async () => {
    const bytes = Buffer.from(jpegOf(16, 16, scene(16, 16)));
    const { frame } = fullChroma(bytes);
    bytes.writeUInt16BE(8_736, frame + 5);
    bytes.writeUInt16BE(11_648, frame + 7);

    expect(await refusal({ path: await file('panorama-444.jpg', bytes) })).toMatch(
      /11648.8736.*2048 MiB.*export it smaller/,
    );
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
