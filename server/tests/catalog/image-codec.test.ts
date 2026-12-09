import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { measureImage } from '../../src/catalog/measure-image.js';
import { MAX_DECODE_MEGAPIXELS } from '../../src/catalog/image-codec.js';
import { IMAGE_LIMIT } from '../../src/export/preview-sizes.js';
import { logTimingTo } from '../../src/bridge/timing-log.js';
import { withLocalTools } from '../../src/tools/local-tools.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';
import type * as WasiCommand from '../../src/catalog/wasi-command.js';
import { envelopeOf } from '../helpers/envelope.js';
import { png } from '../helpers/reference-files.js';

type Run = typeof WasiCommand.runWasiCommand;
const run = vi.hoisted(() => ({ outcome: undefined as Run | undefined, real: undefined as Run | undefined }));
vi.mock('../../src/catalog/wasi-command.js', async (importOriginal) => {
  const real = await importOriginal<typeof WasiCommand>();
  run.real = real.runWasiCommand;
  return { ...real, runWasiCommand: (...args: Parameters<Run>) => (run.outcome ?? real.runWasiCommand)(...args) };
});

const MORE_MEMORY =
  "Decoding this image needs more memory than measure_image's decoder may use: export the reference smaller, since it is measured at 512 px.";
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
  it('refuses with the memory text when the codec answers out_of_memory', async () => {
    run.outcome = () => ({ code: 0, stdout: Buffer.from('"out_of_memory"\n'), stderr: '' });

    expect(await measureImage({ path: reference })).toEqual({ error: `${reference} was not measured: ${MORE_MEMORY}` });
  });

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
        expect.stringMatching(/^\[timing\] call=\d+ tool=measure_image phase=tool ms=…$/),
      ]);
      expect(lines[0].match(/call=(\d+)/)?.[1]).toBe(lines[1].match(/call=(\d+)/)?.[1]);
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
        : { id: 'r', result: { data: { photo_id: '7', path: render, source: 'export', left_on_photo: [] } } };
    const response = await createCallToolHandler({ admitted: () => 0, dispatcher: { call } })('get_photo_detail', {
      photo_ids: [7],
      regions: [{ x: 0, y: 0, width: 0.05, height: 0.05 }],
    });

    expect(envelopeOf(response).error).toBe(
      `Region 1 exceeds the ${IMAGE_LIMIT} byte limit even at JPEG quality 30; the render left  on the photo`,
    );
  });
});
