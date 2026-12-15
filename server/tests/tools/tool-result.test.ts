import { afterEach, describe, expect, it } from 'vitest';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import {
  DETAIL_RENDER_FOLDER,
  finishLost,
  finishReply,
  toolResponse,
  type PluginReply,
  settlePluginReply,
  type ToolResult,
} from '../../src/tools/tool-result.js';

const photo = (id: string) => ({ photo_id: id, reason: 'refused' });

const cases: Array<[string, boolean, PluginReply, ToolResult['outcome']]> = [
  ['refusal from a write', false, { error: 'no', effect: 'none' }, 'failed'],
  ['unmarked error from a write', false, { error: 'boom', effect: 'unknown' }, 'unknown'],
  ['unmarked error from a read', true, { error: 'boom', effect: 'unknown' }, 'failed'],
  ['data alone', false, { result: { data: { ok: 1 } } }, 'done'],
  ['nothing at all', false, { result: {} }, 'done'],
  ['data with a failed item', false, { result: { data: [1], failed: [photo('2')] } }, 'partial'],
  ['data with not found inputs', true, { result: { data: [1], not_found: ['x'] } }, 'partial'],
  ['data with remaining inputs', false, { result: { data: [1], remaining: [3] } }, 'partial'],
  [
    'data with a single-target problem',
    false,
    { result: { data: { written: 2 }, problem: 'third slider not kept' } },
    'partial',
  ],
  ['failed items without data', false, { result: { failed: [photo('1')] } }, 'failed'],
  ['only not found inputs', false, { result: { not_found: ['x'] } }, 'failed'],
  ['only remaining inputs', false, { result: { remaining: ['1'] } }, 'failed'],
  ['an unknown item with data', false, { result: { data: [1], unknown: [photo('2')] } }, 'unknown'],
  [
    'a preset reply with one photo read back changed after a refused apply',
    false,
    {
      result: {
        data: { applied: 1, preset: 'Bright', ai_updated: 0 },
        unknown: [
          {
            photo_id: '1',
            reason:
              'The catalog stayed busy with another write for 10 s, so Lightroom did not run Apply Develop Preset; written before this stopped: settings Lightroom now shows changed',
          },
        ],
      },
    },
    'unknown',
  ],
  ['an unknown item alone', false, { result: { unknown: [photo('2')], failed: [photo('3')] } }, 'unknown'],
  [
    'a write left by the call with only remaining inputs',
    false,
    { result: { remaining: ['1'], written: ['/out/new'] } },
    'unknown',
  ],
];

describe('finishReply', () => {
  it.each(cases)('maps %s to its outcome', (_name, readOnly, reply, outcome) => {
    const result = finishReply(readOnly, reply);
    expect(result.outcome).toBe(outcome);
    const response = toolResponse(result);
    expect(response.isError === true).toBe(outcome !== 'done');
    if (result.outcome === 'done') {
      for (const key of ['error', 'failed', 'unknown', 'not_found', 'remaining'])
        expect(result).not.toHaveProperty(key);
    } else {
      expect(result.error.length).toBeGreaterThan(0);
    }
  });

  it('composes the error from the lists and the problem', () => {
    const result = finishReply(false, {
      result: {
        data: [1],
        failed: [photo('2')],
        remaining: [3, 4],
        problem: 'stopped on cancel',
      },
    });
    expect(result).toEqual({
      outcome: 'partial',
      data: [1],
      failed: [photo('2')],
      remaining: [3, 4],
      error: '1 failed, 2 still to process (resend remaining); stopped on cancel',
    });
  });

  it('names the writes the call left beside the lists when no item claims them', () => {
    expect(
      finishReply(false, { result: { failed: [photo('2')], remaining: [3], written: ['/out/new', 'Undo'] } }),
    ).toEqual({
      outcome: 'unknown',
      failed: [photo('2')],
      remaining: [3],
      error: '1 failed, 1 still to process (resend remaining); written before this stopped: /out/new, Undo',
    });
  });

  it('omits empty lists and keeps warnings with any outcome', () => {
    expect(finishReply(false, { result: { data: 1, failed: [], warnings: ['view not restored'] } })).toEqual({
      outcome: 'done',
      data: 1,
      warnings: ['view not restored'],
    });
  });
});

describe('copy_develop_settings replies the plug-in produces', () => {
  const fixture = JSON.parse(fs.readFileSync('tests/fixtures/copy-replies.json', 'utf8')) as Array<{
    case: string;
    reply: PluginReply;
  }>;
  const expected: Record<string, ToolResult['outcome']> = {
    'all refused': 'failed',
    mixed: 'partial',
    'unknown read-back': 'unknown',
    'unknown and adjusted on one target': 'unknown',
    'all not found': 'failed',
    'budget exhausted': 'failed',
    'confirmed and remaining': 'partial',
  };

  it('cover the cases this test classifies', () => {
    expect(fixture.map(({ case: name }) => name).sort()).toEqual(Object.keys(expected).sort());
  });

  it.each(fixture.map(({ case: name, reply }) => [name, reply] as const))('classify %s', (name, reply) => {
    const result = finishReply(false, reply);

    expect(result.outcome).toBe(expected[name]);
    if (name === 'unknown and adjusted on one target') {
      expect(result).toMatchObject({
        error: expect.stringContaining('Lightroom stored other values than written: Exposure2012') as unknown,
      });
    }
  });
});

describe('finishLost', () => {
  it.each([
    [false, true, 'unknown'],
    [true, true, 'failed'],
    [false, false, 'failed'],
  ] as const)('a lost reply (read-only %s, sent %s) is %s', (readOnly, sent, outcome) => {
    expect(finishLost(readOnly, 'connection lost', sent)).toEqual({ outcome, error: 'connection lost' });
  });
});

describe('toolResponse', () => {
  it('moves a preview image out of data into an image block', () => {
    const response = toolResponse({
      outcome: 'done',
      data: { width: 2, image: { data: 'abc', mime_type: 'image/jpeg' } },
    });
    expect(JSON.parse(response.content[0].text)).toEqual({ outcome: 'done', data: { width: 2 } });
    expect(response.content[1]).toEqual({ type: 'image', data: 'abc', mimeType: 'image/jpeg' });
    expect(response.isError).toBeUndefined();
  });
});

describe('settlePluginReply', () => {
  const roots: string[] = [];
  afterEach(() => roots.splice(0).forEach((root) => fs.rmSync(root, { recursive: true, force: true })));
  function renderFolders(...names: string[]) {
    const root = fs.mkdtempSync(join(tmpdir(), 'lragent-settle-'));
    roots.push(root);
    return names.map((name) => {
      const folder = join(root, DETAIL_RENDER_FOLDER, name);
      fs.mkdirSync(folder, { recursive: true });
      return folder;
    });
  }
  const data = { photo_id: '7' };

  it('removes a confirmed render folder with the file it consumed', async () => {
    const [folder] = renderFolders('1-1');
    const file = join(folder, 'a.jpg');
    fs.writeFileSync(file, 'render');

    const settled = await settlePluginReply({ created_folders: [folder], result: { data } }, async (raw) => ({
      answer: raw,
      file,
    }));

    expect(settled).toEqual({ result: { data } });
    expect(fs.existsSync(folder)).toBe(false);
    expect(fs.existsSync(dirname(folder))).toBe(true);
  });

  it('leaves a file in an unconfirmed folder with its warning and still removes the other folder it created', async () => {
    const [unconfirmed, second] = renderFolders('1-1', '2-2');
    const file = join(unconfirmed, 'a.jpg');
    fs.writeFileSync(file, 'render');

    const settled = await settlePluginReply(
      { created_folders: [unconfirmed, second], result: { data } },
      async (raw) => ({ answer: raw, file }),
    );

    expect(settled).toEqual({
      result: {
        data,
        warnings: [
          `Left the render file ${file}: the plug-in did not confirm its render directory`,
          `Could not remove the render folder ${unconfirmed}: ENOTEMPTY`,
        ],
      },
    });
    expect(fs.readFileSync(file, 'utf8')).toBe('render');
    expect(fs.existsSync(second)).toBe(false);
  });
});
