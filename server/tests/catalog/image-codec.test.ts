import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { closeSync, fstatSync, openSync, readFileSync, readSync } from 'node:fs';
import { WASI } from 'node:wasi';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { measureImage } from '../../src/catalog/measure-image.js';
import { createHash } from 'node:crypto';
import {
  decodedCellSums,
  decodedGrid,
  decodeReference,
  type DecodedReference,
  encodedCrops,
  MAX_DECODE_MEGAPIXELS,
} from '../../src/catalog/image-codec.js';
import { MAX_IMAGE_BYTES } from '../../src/export/preview-sizes.js';
import { IMAGE_LIMIT } from '../../src/export/preview-sizes.js';
import { logTimingTo } from '../../src/bridge/timing-log.js';
import { withLocalTools } from '../../src/tools/local-tools.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';
import type * as WasiCommand from '../../src/catalog/wasi-command.js';
import { envelopeOf } from '../helpers/envelope.js';
import { iccProfile, png, PROFILES, type Rgb, withJpegSegments } from '../helpers/reference-files.js';

type Run = typeof WasiCommand.runWasiCommand;
const run = vi.hoisted(() => ({ outcome: undefined as Run | undefined, real: undefined as Run | undefined }));
vi.mock('../../src/catalog/wasi-command.js', async (importOriginal) => {
  const real = await importOriginal<typeof WasiCommand>();
  run.real = real.runWasiCommand;
  return { ...real, runWasiCommand: (...args: Parameters<Run>) => (run.outcome ?? real.runWasiCommand)(...args) };
});

const MORE_MEMORY =
  "Decoding this image needs more memory than measure_image's decoder may use: export the reference smaller.";
const SERVER_MORE_MEMORY = "Decoding this image needs more memory than the server's image codec may use.";
const ALLOCATION_FAILED = () => {
  throw new Error('memory allocation of 1048576 bytes failed', { cause: new Error('unreachable') });
};

const fixture = (name: string) => readFileSync(new URL(`../../../measure-image/fixtures/${name}`, import.meta.url));

let reference: string;
let folder: string;
beforeAll(async () => {
  folder = await mkdtemp(path.join(tmpdir(), 'image-codec-'));
  reference = path.join(folder, 'reference.png');
  await writeFile(
    reference,
    png(8, 8, () => [10, 20, 30]),
  );
});
afterAll(async () => {
  await rm(folder, { recursive: true, force: true });
});

function previewOf(jpeg: Buffer) {
  const response: PluginResponse = {
    id: 'preview',
    result: { data: { photo_id: 914, image: { mime_type: 'image/jpeg', data: jpeg.toString('base64') } } },
  };
  return createCallToolHandler({ admitted: () => 0, dispatcher: { call: async () => response } });
}

async function regionReason(jpeg: Buffer) {
  const result = await previewOf(jpeg)('get_photo_preview', {
    photo_ids: [914],
    region: { x: 0, y: 0, width: 1, height: 1 },
  });
  const envelope = envelopeOf(result) as { failed?: { reason: string }[] };
  return envelope.failed?.[0]?.reason;
}

function withFrame(jpeg: Buffer, width: number, height: number) {
  const bytes = Buffer.from(jpeg);
  const frame = bytes.indexOf(Buffer.from([0xff, 0xc0]));
  bytes.writeUInt16BE(height, frame + 5);
  bytes.writeUInt16BE(width, frame + 7);
  return bytes;
}

describe('measure_image replies to image codec outcomes', () => {
  it('refuses with the memory text when an allocation inside the codec fails', async () => {
    run.outcome = ALLOCATION_FAILED;

    expect(await measureImage({ path: reference })).toEqual({ error: `${reference} was not measured: ${MORE_MEMORY}` });
  });

  it('passes any other trap on with its message', async () => {
    run.outcome = () => {
      throw new Error('panicked at src/png.rs:1:1:\nindex out of bounds');
    };

    expect(await measureImage({ path: reference })).toEqual({
      error: `${reference} was not measured: panicked at src/png.rs:1:1:\nindex out of bounds`,
    });
  });
});

describe('image codec timing', () => {
  it("logs_codec_time: each run's request kind, file size and time, also when the codec traps", async () => {
    const logs: string[] = [];
    logTimingTo((line) => logs.push(line));
    vi.useFakeTimers({ toFake: ['Date'] });
    try {
      const bytes = readFileSync(reference).length;
      run.outcome = () => {
        vi.setSystemTime(Date.now() + 37);
        return { code: 0, stdout: Buffer.from('"out_of_memory"\n'), stderr: '' };
      };
      await measureImage({ path: reference });
      run.outcome = () => {
        vi.setSystemTime(Date.now() + 5);
        return ALLOCATION_FAILED();
      };
      await measureImage({ path: reference });
      expect(logs.filter((line) => line.startsWith('[timing]') && !line.includes('codec_compile'))).toEqual([
        `[timing] phase=codec_measure bytes=${bytes} ms=37`,
        `[timing] phase=codec_measure bytes=${bytes} ms=5`,
      ]);
    } finally {
      vi.useRealTimers();
      logTimingTo(null);
      vi.restoreAllMocks();
      run.outcome = undefined;
    }
  });
});

describe('local tool timing', () => {
  it("logs_a_local_tool_call: measure_image gets a whole-call line sharing its codec line's call id", async () => {
    const logs: string[] = [];
    logTimingTo((line) => logs.push(line));
    try {
      run.outcome = undefined;
      await withLocalTools(async () => {
        throw new Error('reached the bridge');
      })('measure_image', { path: reference });
      const lines = logs.filter((line) => !line.includes('codec_compile'));
      expect(lines.map((line) => line.replace(/ms=\d+$/, 'ms=…'))).toEqual([
        expect.stringMatching(/^\[timing\] call=\d+ phase=codec_measure bytes=\d+ ms=…$/),
        expect.stringMatching(/^\[timing\] call=\d+ phase=codec_measure bytes=\d+ ms=…$/),
        expect.stringMatching(/^\[timing\] call=\d+ phase=codec_colour bytes=\d+ ms=…$/),
        expect.stringMatching(/^\[timing\] call=\d+ phase=codec_colour bytes=\d+ ms=…$/),
        expect.stringMatching(/^\[timing\] call=\d+ tool=measure_image phase=tool ms=…$/),
      ]);
      expect(new Set(lines.map((line) => line.match(/call=(\d+)/)?.[1])).size).toBe(1);
    } finally {
      logTimingTo(null);
    }
  });
});

describe('server image codec refusals', () => {
  it('refuses a preview over the decode cap, naming the cap from MAX_DECODE_MEGAPIXELS', async () => {
    run.outcome = undefined;

    expect(await regionReason(withFrame(fixture('no-restart.jpg'), 20000, 20000))).toBe(
      `The image is 20000×20000 (400.0 megapixels); the server decodes images up to ${MAX_DECODE_MEGAPIXELS} megapixels.`,
    );
  });

  it("refuses a preview with the server codec's memory text when an allocation fails", async () => {
    run.outcome = ALLOCATION_FAILED;

    expect(await regionReason(fixture('no-restart.jpg'))).toBe(SERVER_MORE_MEMORY);
  });

  it('refuses a CMYK preview without measure_image advice', async () => {
    run.outcome = undefined;

    expect(await regionReason(fixture('cmyk.jpg'))).toBe(
      'The JPEG holds CMYK colour, which the image codec does not read.',
    );
  });

  it('refuses a detail region still over the byte limit at the lowest quality, naming the limit', async () => {
    run.outcome = () => ({
      code: 0,
      stdout: Buffer.from(
        `${JSON.stringify({ encoded: { width: 64, height: 48, crops: [{ too_large: { width: 64, height: 48, quality: 30, bytes: 4_000_000 } }] } })}\n`,
      ),
      stderr: '',
    });
    const render = path.join(folder, 'render.jpg');
    await writeFile(render, fixture('no-restart.jpg'));
    const call = async (action: string): Promise<PluginResponse> =>
      action === 'get_crop'
        ? { id: 'c', result: { data: { size: { width: 1088, height: 816 } } } }
        : {
            id: 'r',
            result: {
              data: {
                photo_id: '7',
                path: render,
                route: 'export',
                left_on_photo: ['one Export history step', 'the exported mark'],
              },
            },
          };
    const response = await createCallToolHandler({ admitted: () => 0, dispatcher: { call } })('get_photo_detail', {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.05, height: 0.05 }],
    });

    expect(envelopeOf(response).error).toBe(
      `Region 1 exceeds the ${IMAGE_LIMIT} byte limit even at JPEG quality 30; the render left one Export history step and the exported mark on the photo; Left the render file ${render}: the plug-in did not confirm its render directory`,
    );
  });
});

const GOLDEN_JPEGS = [
  'cmyk.jpg',
  'lines.jpg',
  'no-restart.jpg',
  'progressive.jpg',
  'restart-blocks-unaligned.jpg',
  'restart-rows-420.jpg',
  'restart-rows-444.jpg',
  'rotated-6.jpg',
  'saturated-no-restart.jpg',
  'saturated-progressive.jpg',
  'saturated.jpg',
  'short-strip-1600x962.jpg',
  'short-strip-2048x241.jpg',
  'short-strip-3000x1921.jpg',
  'two-rows.jpg',
];

const shade = (x: number, y: number): Rgb => [(x * 37 + y * 11) % 256, (x * 5 + y * 29) % 256, (x * y + 77) % 256];

function goldenInputs(): [string, Buffer][] {
  const pngs: [string, Buffer][] = [
    ...(['rgb', 'grey', 'grey16', 'grey-alpha', 'rgb16', 'rgba', 'palette'] as const).map((kind): [string, Buffer] => [
      `png ${kind}`,
      png(37, 23, kind === 'palette' ? (x, y) => shade(x % 9, y % 7) : shade, { kind }),
    ]),
    ['png 700x500', png(700, 500, shade)],
    ['png srgb chunk', png(37, 23, shade, { srgbChunk: true })],
    ...Object.entries(PROFILES).map(([name, profile]): [string, Buffer] => [
      `png icc ${name}`,
      png(37, 23, shade, { icc: iccProfile(profile) }),
    ]),
    [
      'png icc displayP3 16-bit',
      png(37, 23, shade, { kind: 'rgb16', icc: iccProfile(PROFILES.displayP3), wideLevels: true }),
    ],
    [
      'png icc v4 preference',
      png(37, 23, shade, {
        icc: readFileSync(new URL('../fixtures/icc/sRGB_v4_ICC_preference.icc', import.meta.url)),
      }),
    ],
    ['png exif adobe rgb', png(37, 23, shade, { exif: { colorSpace: 0xffff, interopIndex: 'R03' } })],
    ...[1, 2, 3, 4, 5, 6, 7, 8].map((orientation): [string, Buffer] => [
      `png orientation ${orientation}`,
      png(37, 23, shade, { exif: { orientation } }),
    ]),
  ];
  const jpeg = fixture('no-restart.jpg');
  const jpegs: [string, Buffer][] = [
    ...GOLDEN_JPEGS.map((name): [string, Buffer] => [name, fixture(name)]),
    ['jpeg exif adobe rgb', withJpegSegments(jpeg, { exif: { colorSpace: 0xffff, interopIndex: 'R03' } })],
    ['jpeg orientation 5', withJpegSegments(jpeg, { exif: { orientation: 5 } })],
    ['jpeg icc displayP3 in parts', withJpegSegments(jpeg, { icc: iccProfile(PROFILES.displayP3), iccChunk: 100 })],
  ];
  return [...jpegs, ...pngs];
}

const digest = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');

async function outcome(work: () => Promise<unknown>): Promise<unknown> {
  try {
    return await work();
  } catch (error) {
    return { error: error instanceof Error ? error.message : String(error) };
  }
}

function summary(value: unknown): unknown {
  if (value instanceof Uint8Array) return { bytes: value.length, sha256: digest(value) };
  if (Array.isArray(value)) {
    return value.length > 64
      ? { values: value.length, sha256: digest(Buffer.from(JSON.stringify(value))) }
      : value.map(summary);
  }
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([key, entry]) => [key, summary(entry)]));
  }
  return value;
}

async function goldenReplies(file: Buffer) {
  let reference: DecodedReference | { error: string };
  try {
    reference = await decodeReference(file, 110_000_000, { edge: 512 });
  } catch (error) {
    reference = { error: error instanceof Error ? error.message : String(error) };
  }
  const frame = 'kind' in reference && reference.kind === 'measured' ? reference : undefined;
  const crops = [
    { x: 0, y: 0, width: 1, height: 1 },
    { x: 3, y: 2, width: 17, height: 11 },
  ];
  return summary({
    reference,
    grid_64: await outcome(() => decodedGrid(file, { edge: 64 })),
    grid_exact: frame
      ? await outcome(() => decodedGrid(file, { cells: { width: frame.width, height: frame.height } }))
      : null,
    sums: await outcome(() => decodedCellSums(file, { width: 9, height: 8 })),
    whole: await outcome(() => encodedCrops(file, { edge: 2000, maxBytes: MAX_IMAGE_BYTES })),
    crops: await outcome(() => encodedCrops(file, { crops, maxBytes: MAX_IMAGE_BYTES })),
    crops_scaled: await outcome(() => encodedCrops(file, { crops, edge: 16, maxBytes: MAX_IMAGE_BYTES })),
    ladder: await outcome(() => encodedCrops(file, { maxBytes: 6_000 })),
    ladder_mid: await outcome(() => encodedCrops(file, { maxBytes: 90_000 })),
  });
}

describe('image codec replies', () => {
  it("answer every fixture byte for byte as v0.6.0's codec did", { timeout: 300_000 }, async () => {
    run.outcome = undefined;
    const replies: Record<string, unknown> = {};
    for (const [name, file] of goldenInputs()) replies[name] = await goldenReplies(file);

    await expect(`${JSON.stringify(replies, null, 2)}\n`).toMatchFileSnapshot('../fixtures/codec-golden.json');
  });
});

describe('image codec memory', () => {
  it('answers out_of_memory when a request needs more than its memory may grow to', { timeout: 120_000 }, async () => {
    run.outcome = undefined;

    await expect(decodedCellSums(png(8, 8, shade), { width: 9_000, height: 9_000 })).rejects.toThrow(
      SERVER_MORE_MEMORY,
    );
  });
});

describe('image codec memory use', () => {
  it('scales a 3000x1921 JPEG to a 2000 px edge without a second copy of its cell totals', async () => {
    const file = fixture('short-strip-3000x1921.jpg');
    const request = { encode: { max_pixels: 200e6, crops: null, edge: 2000, quality: 95, max_bytes: MAX_IMAGE_BYTES } };
    const source = path.join(folder, 'short-strip.jpg');
    await writeFile(source, file);
    const stdin = openSync(source, 'r');
    const replyPath = path.join(folder, 'reply.bin');
    const stdout = openSync(replyPath, 'w+');
    try {
      const wasi = new WASI({
        version: 'preview1',
        args: ['measure-image', JSON.stringify(request), String(file.length)],
        stdin,
        stdout,
        returnOnExit: true,
      });
      const module = new WebAssembly.Module(readFileSync(new URL('../../dist/measure-image.wasm', import.meta.url)));
      const instance = new WebAssembly.Instance(
        module,
        wasi.getImportObject() as Record<string, Record<string, (...args: never[]) => unknown>>,
      );

      expect(wasi.start(instance)).toBe(0);
      const reply = Buffer.alloc(fstatSync(stdout).size);
      readSync(stdout, reply, 0, reply.length, 0);
      const end = reply.indexOf(0x0a);
      expect(JSON.parse(reply.toString('utf8', 0, end))).toEqual({
        encoded: {
          width: 3000,
          height: 1921,
          crops: [{ fitted: { width: 2000, height: 1281, quality: 95, bytes: reply.length - end - 1 } }],
        },
      });
      expect(reply.length - end - 1).toBeGreaterThan(0);
      expect((instance.exports.memory as WebAssembly.Memory).buffer.byteLength).toBeLessThan(100 * 1024 * 1024);
    } finally {
      closeSync(stdin);
      closeSync(stdout);
    }
  });
});
