import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { measureImage } from '../../src/catalog/measure-image.js';
import { png } from '../helpers/reference-files.js';

const run = vi.hoisted(() => ({
  outcome: (): { code: number; stdout: Buffer; stderr: string } => ({ code: 0, stdout: Buffer.alloc(0), stderr: '' }),
}));
vi.mock('../../src/catalog/wasi-command.js', () => ({ runWasiCommand: () => run.outcome() }));

const MORE_MEMORY =
  "Decoding this image needs more memory than measure_image's decoder may use: export the reference smaller, since it is measured at 512 px.";

let reference: string;
let folder: string;
beforeAll(async () => {
  folder = await mkdtemp(path.join(tmpdir(), 'reference-decoder-'));
  reference = path.join(folder, 'reference.png');
  await writeFile(
    reference,
    png(8, 8, () => [10, 20, 30]),
  );
});
afterAll(async () => {
  await rm(folder, { recursive: true, force: true });
});

describe('measure_image decoder replies', () => {
  it('refuses with the memory text when the decoder answers out_of_memory', async () => {
    run.outcome = () => ({ code: 0, stdout: Buffer.from('"out_of_memory"\n'), stderr: '' });

    expect(await measureImage({ path: reference })).toEqual({ error: `${reference} was not measured: ${MORE_MEMORY}` });
  });

  it('refuses with the memory text when an allocation inside the decoder fails', async () => {
    run.outcome = () => {
      throw new Error('memory allocation of 1048576 bytes failed', { cause: new Error('unreachable') });
    };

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
