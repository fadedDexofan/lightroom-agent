import { ChildProcess, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import {
  closeSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import fsp from 'node:fs/promises';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { envelopeOf } from '../helpers/envelope.js';

let root: string;
let catalog: string;
let alias: string;

beforeEach(() => {
  root = realpathSync(mkdtempSync(join(tmpdir(), 'export-overwrite-')));
  catalog = join(root, 'photos');
  alias = join(root, 'link');
  mkdirSync(catalog);
  symlinkSync(catalog, alias, 'junction');
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
  rmSync(root, { recursive: true });
});

async function overwrite(destinations: Record<string, string>, folders = [catalog], hdr = false) {
  const writes: unknown[] = [];
  const args = { photo_ids: Object.keys(destinations), on_existing: 'overwrite', export_preset: 'Delivery' };
  const handler = createCallToolHandler({
    admitted: () => 0,
    dispatcher: {
      async call(action, params) {
        if (action === 'read_export_folders') {
          expect(params).toEqual(args);
          return { id: '0', result: { data: { destinations, catalog_folders: folders } } };
        }
        if (action === 'read_settings_by_input')
          return {
            id: '2',
            result: { data: { rows: args.photo_ids.map((photo_id) => ({ photo_id, settings: { HDREditMode: 1 } })) } },
          };
        expect(action).toBe('write_exports');
        writes.push(params);
        if (hdr && writes.length === 1) return { id: '1', result: { data: { needs_hdr_modes: true } } };
        return { id: '3', result: { data: {} } };
      },
    },
  });
  await handler('export_photos', args);
  return writes;
}

function refusal(destination: string) {
  return {
    reason: `on_existing overwrite would export into ${destination}, a folder of this catalog, and could replace a cataloged photo's file; choose a folder outside the catalog or on_existing rename or skip`,
  };
}

async function refused(destination: string, folders?: string[]) {
  const writes = await overwrite({ 1: destination }, folders);
  expect(writes).toMatchObject([{ overwrite_checks: { 1: refusal(destination) } }]);
}

it('refuses the catalog folder itself', async () => refused(catalog));
it('checks overwrites when the built-in Node host refuses to spawn itself', async () => {
  const prototype = ChildProcess.prototype as ChildProcess & { spawn: (options: { file: string }) => number };
  const spawn = prototype.spawn;
  const calls = vi.spyOn(prototype, 'spawn').mockImplementation(function (this: ChildProcess, options) {
    if (options.file === process.execPath) options.file = join(root, '.built-in-node-refused');
    return spawn.call(this, options);
  });
  const destination = join(root, 'delivery');
  expect(await overwrite({ 1: destination, 2: alias })).toMatchObject([
    { overwrite_checks: { 1: { destination }, 2: refusal(alias) } },
  ]);
  expect(calls).not.toHaveBeenCalled();
});
it('refuses a link to the catalog folder', async () => refused(alias));
it('refuses a catalog folder stored under a link spelling', async () => refused(catalog, [alias]));
it('refuses a link to the parent followed by the catalog folder name', async () => {
  const parent = join(root, 'parent');
  symlinkSync(root, parent, 'junction');
  await refused(join(parent, 'photos'));
});
it.skipIf(!existsSync('/System/Volumes/Data'))('refuses the Data firmlink spelling', async () => {
  await refused('/System/Volumes/Data' + catalog);
});
it('retains the spelling check for an offline catalog folder', async () => {
  const missing = join(root, 'offline');
  await refused(missing, [missing]);
  expect(await overwrite({ 1: alias }, [missing])).toMatchObject([{ overwrite_checks: { 1: { destination: alias } } }]);
  expect(existsSync(missing)).toBe(false);
});
it.each(['plain', 'link'])('approves a missing child under the %s spelling', async (via) => {
  const destination = join(via === 'link' ? alias : catalog, 'delivery');
  const writes = await overwrite({ 1: destination });
  expect(writes).toMatchObject([{ overwrite_checks: { 1: { destination } } }]);
});

it.each([true, false])('binds each approval and refusal to its photo and catalog (HDR %s)', async (hdr) => {
  const destination = join(root, 'delivery');
  mkdirSync(destination);
  const writes = await overwrite({ 1: destination, 2: alias, 3: destination }, [catalog], hdr);
  const approval = {
    checked_catalog_folders: [catalog],
    overwrite_checks: { 1: { destination }, 2: refusal(alias), 3: { destination } },
  };
  expect(writes).toMatchObject(
    hdr
      ? [
          approval,
          {
            ...approval,
            hdr_modes: [
              { photo_id: '1', settings: { HDREditMode: 1 } },
              { photo_id: '2', settings: { HDREditMode: 1 } },
              { photo_id: '3', settings: { HDREditMode: 1 } },
            ],
          },
        ]
      : [approval],
  );
});

function interceptStats(body: string, asyncBody = '') {
  const preload = join(root, 'stall.cjs');
  writeFileSync(
    preload,
    `
    const fs = require('node:fs');
    if (!require('node:worker_threads').isMainThread) {
      const statSync = fs.statSync;
      fs.statSync = (path, options) => {
        ${body}
        return statSync(path, options);
      };
    }
    const stat = fs.promises.stat;
    fs.promises.stat = async (path, options) => {
      ${asyncBody}
      return stat(path, options);
    };
    module.exports = () => { fs.promises.stat = stat; };
  `,
  );
  vi.stubEnv('NODE_OPTIONS', `--require=${JSON.stringify(preload)}`);
  const restore = createRequire(import.meta.url)(preload) as () => void;
  const exits: Promise<unknown>[] = [];
  const track: NodeJS.WorkerListener = (worker) => exits.push(once(worker, 'exit'));
  process.on('worker', track);
  return async () => {
    process.off('worker', track);
    restore();
    await Promise.all(exits);
  };
}

it('withholds an existing alias when the matching catalog stat misses the deadline', async () => {
  const stalled = join(root, 'stalled');
  const offline = join(root, 'offline');
  const destination = join(root, 'delivery');
  const restore = interceptStats(`
    if (path === ${JSON.stringify(offline)}) throw Object.assign(new Error('denied'), { code: 'EACCES' });
    if (path === ${JSON.stringify(stalled)}) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 15000);
  `);
  try {
    const sent = await overwrite({ 1: destination, 2: alias, 3: offline, 4: stalled, 5: catalog }, [offline, catalog]);
    expect(sent).toMatchObject([
      {
        checked_catalog_folders: [offline, catalog],
        overwrite_checks: {
          1: { destination },
          2: {
            reason: `Could not confirm ${alias} is not a catalog folder in time (no answer for ${catalog}); retry export_photos`,
          },
          3: refusal(offline),
          4: { reason: `Could not check overwrite destination ${stalled}: stat timed out` },
          5: refusal(catalog),
        },
      },
    ]);
  } finally {
    await restore();
  }
}, 10000);

it.skipIf(process.platform === 'win32')(
  'keeps the server filesystem responsive after four blocked catalog stats',
  async () => {
    const pipes = [1, 2, 3, 4].map((n) => join(root, `pipe-${n}`));
    execFileSync('mkfifo', pipes);
    vi.stubEnv('UV_THREADPOOL_SIZE', '4');
    const restore = interceptStats(
      `if (${JSON.stringify(pipes)}.includes(path)) fs.closeSync(fs.openSync(path, 'r'));`,
      `if (${JSON.stringify(pipes)}.includes(path)) await (await fs.promises.open(path, 'r')).close();`,
    );
    const release = () => {
      for (const pipe of pipes) closeSync(openSync(pipe, 'r+'));
    };
    const rescue = setTimeout(release, 8000);
    try {
      const destination = join(root, 'delivery');
      const check = () => overwrite({ 1: alias, 2: destination }, [...pipes, catalog]);
      const start = performance.now();
      const writes = await Promise.all([check(), check()]);
      expect(performance.now() - start).toBeLessThan(7000);
      const unanswered = (path: string) => ({
        reason: `Could not confirm ${path} is not a catalog folder in time (no answer for ${pipes[0]}); retry export_photos`,
      });
      const partial = [{ overwrite_checks: { 1: unanswered(alias), 2: { destination } } }];
      expect(writes).toMatchObject([partial, partial]);
      const responsive = await Promise.race([
        fsp.stat(catalog).then((stat) => stat.isDirectory()),
        new Promise((resolve) => setTimeout(() => resolve(false), 1000).unref()),
      ]);
      expect(responsive).toBe(true);
      const retry = performance.now();
      expect(await check()).toMatchObject([{ overwrite_checks: { 1: unanswered(alias), 2: unanswered(destination) } }]);
      expect(performance.now() - retry).toBeLessThan(1000);
    } finally {
      clearTimeout(rescue);
      release();
      await restore();
    }
  },
  15000,
);

it.each([
  ['a lost folder read', 'connection lost; nothing was written'],
  ['a failed stat worker', 'Could not run the overwrite folder check; nothing was written'],
])('%s is failed without dispatching an overwrite', async (failure, error) => {
  const actions: string[] = [];
  const handler = createCallToolHandler({
    admitted: () => 0,
    dispatcher: {
      async call(action) {
        actions.push(action);
        if (failure === 'a lost folder read') throw new Error('connection lost');
        return { id: '0', result: { data: { destinations: { 1: alias }, catalog_folders: [catalog] } } };
      },
    },
  });
  vi.stubEnv('NODE_OPTIONS', `--require=${JSON.stringify(join(root, 'missing.cjs'))}`);
  const reply = envelopeOf(
    await handler('export_photos', { photo_ids: ['1'], destination: alias, on_existing: 'overwrite' }),
  );
  expect(reply).toEqual({ outcome: 'failed', error });
  expect(actions).toEqual(['read_export_folders']);
});
