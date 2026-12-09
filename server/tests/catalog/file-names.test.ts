import fs, { mkdtemp, readdir, readFile, rm, stat, writeFile, type FileHandle } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { envelopeOf } from '../helpers/envelope.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { PluginTimeoutError, type PluginResponse } from '../../src/bridge/dispatcher.js';

interface Written {
  folder: string;
  file: { path: string; bytes: number };
}

const CATALOG: Record<string, string[]> = {
  'img_1.cr3': ['11'],
  'img_2.cr3': ['21', '22'],
};

const candidate = (id: string) => ({ photo_id: id, filename: 'x', path: `/photos/${id}` });

function lookup(onCall?: (names: string[]) => PluginResponse | void) {
  const calls: { action: string; names: string[] }[] = [];
  const call = vi.fn(async (action: string, params: unknown): Promise<PluginResponse> => {
    const names = (params as { file_names: string[] }).file_names;
    calls.push({ action, names });
    const replaced = onCall?.(names);
    if (replaced) return replaced;
    return {
      id: 'lookup',
      result: {
        data: {
          names: names.map((name) => ({
            file_name: name,
            candidates: (CATALOG[name.toLowerCase()] ?? []).map(candidate),
          })),
        },
      },
    };
  });
  return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), calls };
}

const folders: string[] = [];
afterEach(async () => {
  for (const folder of folders.splice(0)) await rm(folder, { recursive: true, force: true });
});

async function scratch(): Promise<string> {
  const folder = await mkdtemp(path.join(os.tmpdir(), 'file-names-test-'));
  folders.push(folder);
  return folder;
}

describe('resolve_file_names', () => {
  it('file_names_resolve_to_ids_in_one_file_with_its_path_and_size: missing and ambiguous names beside the resolved ones', async () => {
    const { handler, calls } = lookup();
    const envelope = envelopeOf(
      await handler('resolve_file_names', { file_names: ['IMG_1.CR3', 'IMG_9.CR3', 'img_2.cr3'] }),
    );
    const data = envelope.data as Written;

    expect(envelope.outcome).toBe('done');
    expect(calls.map((call) => call.action)).toEqual(['read_photos_by_file_name']);
    expect(data.file).toBeDefined();
    expect(path.dirname(data.folder)).toBe(os.tmpdir());
    expect(path.basename(data.folder)).toMatch(/^lightroom-agent-./);
    folders.push(data.folder);
    const { file } = data;
    expect(path.dirname(file.path)).toBe(data.folder);
    const written = await readFile(file.path);
    expect(file.bytes).toBe(written.length);
    expect(JSON.parse(written.toString('utf8'))).toEqual({
      resolved: { 'IMG_1.CR3': '11' },
      missing: ['IMG_9.CR3'],
      ambiguous: { 'img_2.cr3': [candidate('21'), candidate('22')] },
    });
  });

  it('file_names_stop_at_the_budget_and_list_remaining: the file holds only the names examined', async () => {
    vi.useFakeTimers();
    try {
      const folder = await scratch();
      const names = Array.from({ length: 1000 }, (_, i) => (i % 2 ? `IMG_1.CR3` : `DSC_${i}.ARW`));
      const { handler, calls } = lookup(() => {
        vi.advanceTimersByTime(20_001);
      });
      const envelope = envelopeOf(await handler('resolve_file_names', { file_names: names, folder }));
      const data = envelope.data as Written;

      expect(calls).toHaveLength(1);
      const examined = calls[0].names;
      expect(examined.length).toBeLessThan(names.length);
      expect(envelope.remaining).toEqual(names.slice(examined.length));
      expect(envelope.error).toContain(`Stopped at ${names[examined.length]}`);
      expect(data.folder).toBe(folder);
      const content = JSON.parse(await readFile(data.file.path, 'utf8')) as unknown;
      expect(content).toEqual({
        resolved: { 'IMG_1.CR3': '11' },
        missing: examined.filter((name) => name !== 'IMG_1.CR3'),
        ambiguous: {},
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it('writes beside a file the folder already holds without replacing it', async () => {
    const folder = await scratch();
    const { handler } = lookup();
    const first = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_1.CR3'], folder }));
    const kept = (first.data as Written).file.path;
    await writeFile(kept, 'mine');

    const second = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_9.CR3'], folder }));
    const written = (second.data as Written).file.path;

    expect(written).not.toBe(kept);
    expect(path.dirname(written)).toBe(folder);
    expect(await readFile(kept, 'utf8')).toBe('mine');
    expect(JSON.parse(await readFile(written, 'utf8')).missing).toEqual(['IMG_9.CR3']);
  });

  it('creates the folder it is given when missing', async () => {
    const folder = path.join(await scratch(), 'ids', 'new');
    const { handler } = lookup();
    const envelope = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_1.CR3'], folder }));
    const data = envelope.data as Written;
    expect(data.folder).toBe(folder);
    expect(path.dirname(data.file.path)).toBe(folder);
  });

  it('fails before asking Lightroom when the folder names a file', async () => {
    const blocker = path.join(await scratch(), 'taken');
    await writeFile(blocker, 'mine');
    const { handler, calls } = lookup();
    const envelope = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_1.CR3'], folder: blocker }));

    expect(envelope.outcome).toBe('failed');
    expect(calls).toHaveLength(0);
    expect(await readFile(blocker, 'utf8')).toBe('mine');
  });

  it('keeps the names examined before a lookup that fails and lists the rest remaining', async () => {
    const folder = await scratch();
    const names = Array.from({ length: 1000 }, (_, i) => `DSC_${i}.ARW`);
    let sent = 0;
    const { handler, calls } = lookup(() => {
      sent += 1;
      if (sent === 2) throw new Error('Plugin request timed out');
    });
    const envelope = envelopeOf(await handler('resolve_file_names', { file_names: names, folder }));
    const examined = calls[0].names;

    expect(calls).toHaveLength(2);
    expect(envelope.outcome).toBe('partial');
    expect(envelope.remaining).toEqual(names.slice(examined.length));
    expect(envelope.error).toContain(`Stopped at ${names[examined.length]}: Plugin request timed out`);
    expect(envelope.warnings).toBeUndefined();
    const content = JSON.parse(await readFile((envelope.data as Written).file.path, 'utf8')) as { missing: string[] };
    expect(content.missing).toEqual(examined);
  });

  it('keeps the file of the names examined when a later lookup times out', async () => {
    const folder = await scratch();
    const names = Array.from({ length: 1000 }, (_, i) => `DSC_${i}.ARW`);
    let sent = 0;
    const { handler, calls } = lookup(() => {
      sent += 1;
      if (sent === 2) throw new PluginTimeoutError(30_000, Promise.resolve());
    });
    const envelope = envelopeOf(await handler('resolve_file_names', { file_names: names, folder }));
    const examined = calls[0].names;

    expect(envelope.outcome).toBe('partial');
    expect(envelope.remaining).toEqual(names.slice(examined.length));
    expect(envelope.error).toContain(`Stopped at ${names[examined.length]}: Plugin response timeout (30s)`);
    const content = JSON.parse(await readFile((envelope.data as Written).file.path, 'utf8')) as { missing: string[] };
    expect(content.missing).toEqual(examined);
  });

  it.each([
    { lookups: 1, outcome: 'failed', case: 'the only lookup' },
    { lookups: 2, outcome: 'partial', case: 'a later lookup' },
  ])('treats $case answering without names as a lookup that failed', async ({ lookups, outcome }) => {
    const folder = await scratch();
    const names = lookups === 1 ? ['IMG_1.CR3'] : Array.from({ length: 1000 }, (_, i) => `DSC_${i}.ARW`);
    const { handler, calls } = lookup(() =>
      calls.length === lookups ? { id: 'lookup', result: { data: {} } } : undefined,
    );
    const envelope = envelopeOf(await handler('resolve_file_names', { file_names: names, folder }));
    const stoppedAt = lookups === 1 ? 0 : calls[0].names.length;

    expect(envelope.outcome).toBe(outcome);
    expect(envelope.remaining).toEqual(names.slice(stoppedAt));
    expect(envelope.error).toContain(`Stopped at ${names[stoppedAt]}`);
  });

  it('writes no file and removes its folder when the call is cancelled while the folder is made', async () => {
    const cancel = new AbortController();
    const made: string[] = [];
    const mkdtempOf = fs.mkdtemp.bind(fs);
    vi.spyOn(fs, 'mkdtemp').mockImplementation(async (prefix: string) => {
      const folder = await mkdtempOf(prefix);
      made.push(folder);
      cancel.abort();
      return folder;
    });
    try {
      const { handler } = lookup();
      const envelope = envelopeOf(
        await handler('resolve_file_names', { file_names: ['IMG_1.CR3'] }, { signal: cancel.signal }),
      );

      expect(envelope.outcome).toBe('failed');
      expect(envelope.data).toBeUndefined();
      expect(envelope.remaining).toEqual(['IMG_1.CR3']);
      expect(made).toHaveLength(1);
      await expect(stat(made[0])).rejects.toMatchObject({ code: 'ENOENT' });
    } finally {
      vi.restoreAllMocks();
    }
  });

  it('writes no file when the first lookup fails', async () => {
    const folder = await scratch();
    const { handler } = lookup(() => {
      throw new Error('Plugin request timed out');
    });
    const envelope = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_1.CR3'], folder }));

    expect(envelope.outcome).toBe('failed');
    expect(envelope.data).toBeUndefined();
    expect(envelope.remaining).toEqual(['IMG_1.CR3']);
    expect(envelope.error).toContain('Stopped at IMG_1.CR3: Plugin request timed out');
    expect(await readdir(folder)).toEqual([]);
  });

  const MANY = Array.from({ length: 1000 }, (_, i) => `DSC_${i}.ARW`);
  it.each([
    { names: ['IMG_1.CR3'], ending: 'answers', case: 'after the only lookup answers' },
    { names: MANY, ending: 'answers', case: 'after the first of two lookups answers' },
    { names: MANY, ending: 'Request cancelled', case: 'when the cancellation escapes the lookup' },
    { names: MANY, ending: 'Plugin request timed out', case: 'when a timeout escapes the cancelled lookup' },
  ])('a cancellation noticed $case writes no file and keeps every name remaining', async ({ names, ending }) => {
    const folder = await scratch();
    const cancel = new AbortController();
    const { handler } = lookup(() => {
      cancel.abort();
      if (ending !== 'answers') throw new Error(ending);
    });
    const envelope = envelopeOf(
      await handler('resolve_file_names', { file_names: names, folder }, { signal: cancel.signal }),
    );

    expect(envelope.outcome).toBe('failed');
    expect(envelope.data).toBeUndefined();
    expect(envelope.remaining).toEqual(names);
    expect(await readdir(folder)).toEqual([]);
  });

  it('fails with every name remaining and the cause in its error when the file cannot be opened', async () => {
    const folder = await scratch();
    vi.spyOn(fs, 'open').mockRejectedValue(Object.assign(new Error('EACCES: permission denied'), { code: 'EACCES' }));
    try {
      const { handler } = lookup();
      const envelope = envelopeOf(
        await handler('resolve_file_names', { file_names: ['IMG_1.CR3', 'IMG_9.CR3'], folder }),
      );

      expect(envelope.outcome).toBe('failed');
      expect(envelope.data).toBeUndefined();
      expect(envelope.remaining).toEqual(['IMG_1.CR3', 'IMG_9.CR3']);
      expect(envelope.error).toContain('EACCES: permission denied');
      expect(await readdir(folder)).toEqual([]);
    } finally {
      vi.restoreAllMocks();
    }
  });

  it('removes the per-call folder it made when the file cannot be opened', async () => {
    const made: string[] = [];
    const mkdtempOf = fs.mkdtemp.bind(fs);
    vi.spyOn(fs, 'mkdtemp').mockImplementation(async (prefix: string) => {
      const folder = await mkdtempOf(prefix);
      made.push(folder);
      return folder;
    });
    vi.spyOn(fs, 'open').mockRejectedValue(Object.assign(new Error('EACCES: permission denied'), { code: 'EACCES' }));
    try {
      const { handler } = lookup();
      const envelope = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_1.CR3'] }));

      expect(envelope.outcome).toBe('failed');
      expect(made).toHaveLength(1);
      await expect(stat(made[0])).rejects.toMatchObject({ code: 'ENOENT' });
    } finally {
      vi.restoreAllMocks();
    }
  });

  it('answers unknown naming a cut-short file whose removal cannot be confirmed', async () => {
    const folder = await scratch();
    const cutShort = {
      writeFile: () => Promise.reject(new Error('ENOSPC: no space left on device')),
      close: () => Promise.resolve(),
    } as unknown as FileHandle;
    vi.spyOn(fs, 'open').mockResolvedValue(cutShort);
    try {
      const { handler } = lookup();
      const envelope = envelopeOf(await handler('resolve_file_names', { file_names: ['IMG_1.CR3'], folder }));

      expect(envelope.outcome).toBe('unknown');
      expect(envelope.remaining).toEqual(['IMG_1.CR3']);
      expect(envelope.error).toContain(`written before this stopped: ${path.join(folder, 'photo-ids.json')}`);
    } finally {
      vi.restoreAllMocks();
    }
  });

  it('refuses a folder that is not an absolute path before asking Lightroom', async () => {
    const { handler, calls } = lookup();
    const envelope = envelopeOf(
      await handler('resolve_file_names', { file_names: ['IMG_1.CR3'], folder: 'photos/ids' }),
    );
    expect(envelope.outcome).toBe('failed');
    expect(calls).toHaveLength(0);
  });
});
