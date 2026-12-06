import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { parseAllowedCatalogs, type AllowedCatalogs } from '../../src/tools/allowed-catalogs.js';

const hostPlatform = Object.getOwnPropertyDescriptor(process, 'platform')!;

function onPlatform(platform: string) {
  Object.defineProperty(process, 'platform', { ...hostPlatform, value: platform });
}

const parse = (...entries: unknown[]) => parseAllowedCatalogs(JSON.stringify(entries));

afterEach(() => {
  Object.defineProperty(process, 'platform', hostPlatform);
  vi.restoreAllMocks();
});

describe('allowed catalogs parser', () => {
  const cases = JSON.parse(fs.readFileSync('tests/fixtures/allowed-catalogs.json', 'utf8')) as {
    case: string;
    platform: string;
    allowed: string[];
    parsed: AllowedCatalogs;
  }[];

  it.each(cases)('parses $case on $platform', ({ platform, allowed, parsed }) => {
    onPlatform(platform);
    expect(parse(...allowed)).toEqual(parsed);
  });

  it.each([undefined, '', '   ', '\t\n'])('is off for %o', (raw) => {
    expect(parseAllowedCatalogs(raw)).toBeUndefined();
  });

  function refusalOf(raw: string) {
    let message = '';
    try {
      parseAllowedCatalogs(raw);
    } catch (error) {
      message = (error as Error).message;
    }
    const [problem, accepted = ''] = message.split('Accepted form:');
    return { problem, accepted };
  }

  function expectRefused(raw: string, ...cause: string[]) {
    const { problem, accepted } = refusalOf(raw);
    expect(problem).toContain('LIGHTROOM_AGENT_ALLOWED_CATALOGS');
    for (const part of cause) expect(problem).toContain(part);
    for (const part of ['JSON array', 'one or more', 'absolute catalog paths', 'globs']) {
      expect(accepted).toContain(part);
    }
  }

  it.each([
    ['an empty array', '[]'],
    ['an object', '{"0":"/a.lrcat"}'],
    ['a string', '"/a.lrcat"'],
    ['null', 'null'],
  ])('rejects %s, naming the setting, the cause and the accepted form', (_what, raw) => {
    expectRefused(raw, 'array');
  });

  it.each([
    ['plain paths', '/a.lrcat,/b.lrcat'],
    ['a trailing comma', '["/a.lrcat",]'],
    ['an unexpanded desktop setting', '${user_config.allowed_catalogs}'],
  ])('allowed_catalogs_keeps_json_cause: rejects %s with what the JSON parser said', (_what, raw) => {
    let detail = '';
    try {
      JSON.parse(raw);
    } catch (error) {
      detail = (error as Error).message;
    }
    expect(detail).not.toBe('');
    expectRefused(raw, 'JSON', detail);
  });

  it.each([
    ['an entry that is not a string', 7, 'string'],
    ['an empty entry', '', 'absolute'],
    ['a relative entry', 'Catalogs/b.lrcat', 'absolute'],
    ['another user home', '~someone/a.lrcat', 'absolute'],
    ['a Windows path', 'C:\\a.lrcat', 'absolute'],
    ['a set in brackets', '/[ab].lrcat', '[*]'],
    ['an unclosed bracket', '/a[.lrcat', '[*]'],
    ['an empty name', '/a//b.lrcat', 'empty'],
    ['a trailing separator', '/a/', 'empty'],
    ['the root alone', '/', 'empty'],
    ['a . name', '/a/./b.lrcat', '"."'],
    ['a .. name', '/a/../b.lrcat', '".."'],
    ['a .. name after ~/', '~/../b.lrcat', '".."'],
  ])('rejects %s on macOS, naming the setting, the entry and the accepted form', (_what, entry, cause) => {
    onPlatform('darwin');
    vi.spyOn(os, 'homedir').mockReturnValue('/Users/me');
    expectRefused(JSON.stringify(['/a.lrcat', entry]), JSON.stringify(entry), cause);
  });

  it.each([
    ['/Users/me/a.lrcat', 'absolute'],
    ['\\a.lrcat', 'absolute'],
    ['C:a.lrcat', 'absolute'],
    ['C:\\a\\\\b.lrcat', 'empty'],
    ['C:/a/../b.lrcat', '".."'],
    ['C:\\', 'empty'],
  ])('rejects %s on Windows, naming the setting, the entry, the cause and the accepted form', (entry, cause) => {
    onPlatform('win32');
    expectRefused(JSON.stringify([entry]), JSON.stringify(entry), cause);
  });

  it.each([
    ['darwin', 'a NUL', '/a\0.lrcat', 'NUL'],
    ['win32', 'a NUL', 'C:\\a\0.lrcat', 'NUL'],
    ['darwin', 'a lone high surrogate', '/a\ud83d.lrcat', 'surrogate'],
    ['darwin', 'a lone low surrogate in a glob', '/*\ude00', 'surrogate'],
    ['win32', 'a lone surrogate', 'C:\\a\ud83d.lrcat', 'surrogate'],
    ['darwin', 'a backslash', '/a\\b.lrcat', 'backslash'],
    ['darwin', 'a backslash in a glob', '/a\\*', 'backslash'],
  ])('allowed_catalogs_rejects_unmatchable_names: on %s, %s', (platform, _what, entry, cause) => {
    onPlatform(platform);
    const error = vi.spyOn(console, 'error').mockImplementation(() => {});
    expectRefused(JSON.stringify([entry]), JSON.stringify(entry), cause);
    expect(error).not.toHaveBeenCalled();
  });

  it('keeps a surrogate pair', () => {
    onPlatform('darwin');
    expect(parse('/\u{1f600}/*')).toEqual([{ root: '/', names: [['\u{1f600}'], [{ any: 'run' }]] }]);
  });

  it('expands ~/ to the home folder, whose own characters are literal', () => {
    onPlatform('darwin');
    vi.spyOn(os, 'homedir').mockReturnValue('/Users/me*');
    expect(parse('~/Cat?.lrcat')).toEqual([
      { root: '/', names: [['Users'], ['me', '*'], ['Cat', { any: 'character' }, '.lrcat']] },
    ]);
  });

  it.each(['~/Main.lrcat', '~\\Main.lrcat'])('expands %s on Windows', (entry) => {
    onPlatform('win32');
    vi.spyOn(os, 'homedir').mockReturnValue('C:\\Users\\me');
    expect(parse(entry)).toEqual([{ root: 'C:\\', names: [['Users'], ['me'], ['Main.lrcat']] }]);
  });

  describe('real paths', () => {
    const dirs: string[] = [];
    afterEach(() => {
      while (dirs.length > 0) fs.rmSync(dirs.pop()!, { recursive: true, force: true });
    });

    function scratch() {
      const dir = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'lragent-')));
      dirs.push(dir);
      return dir;
    }

    function linkedCatalog() {
      const dir = scratch();
      fs.mkdirSync(path.join(dir, 'real[1]'));
      fs.writeFileSync(path.join(dir, 'real[1]', 'Main.lrcat'), '');
      fs.symlinkSync(path.join(dir, 'real[1]'), path.join(dir, 'link'), 'junction');
      return { written: path.join(dir, 'link', 'Main.lrcat'), real: path.join(dir, 'real[1]', 'Main.lrcat') };
    }

    const plain = ({ root, names }: AllowedCatalogs[number]) =>
      root +
      names
        .map((name) => ('any' in name ? '**' : name.map((part) => (typeof part === 'string' ? part : '*')).join('')))
        .join(process.platform === 'win32' ? '\\' : '/');

    it('keeps a literal entry as written and adds its real path, whose characters are literal', () => {
      const { written, real } = linkedCatalog();
      expect(parse(written)?.map(plain)).toEqual([written, real]);
    });

    it('adds nothing for an entry already at its real path, a missing one or a glob', () => {
      const error = vi.spyOn(console, 'error').mockImplementation(() => {});
      const { written, real } = linkedCatalog();
      expect(parse(real.replace('[1]', '[[]1]'))).toHaveLength(1);
      expect(parse(path.join(path.dirname(written), 'Missing.lrcat'))).toHaveLength(1);
      expect(parse(path.join(written, 'below-a-file.lrcat'))).toHaveLength(1);
      expect(parse(path.join(path.dirname(written), '*'))).toHaveLength(1);
      expect(error).not.toHaveBeenCalled();
    });

    it('allowed_catalogs_real_path_has_disk_spelling: adds the spelling on a disk that ignores case', (context) => {
      const dir = scratch();
      const onDisk = path.join(dir, 'Main.lrcat');
      fs.writeFileSync(onDisk, '');
      const written = path.join(dir, 'main.LRCAT');
      context.skip(!fs.existsSync(written), 'this disk tells upper and lower case apart');
      expect(parse(written)?.map(plain)).toEqual([written, onDisk]);
    });

    it.skipIf(process.platform === 'win32')(
      'adds a real path with a backslash instead of judging it as if it were written',
      () => {
        const dir = scratch();
        const real = path.join(dir, 'back\\slash.lrcat');
        fs.writeFileSync(real, '');
        const written = path.join(dir, 'link.lrcat');
        fs.symlinkSync(real, written);
        expect(parse(written)?.map(plain)).toEqual([written, real]);
      },
    );

    it.skipIf(process.platform === 'win32').each(['loop', 'lo\nop', 'lo\r\nop'])(
      'allowed_catalogs_real_path_error_on_one_line: keeps %j as written and says why',
      (name) => {
        const error = vi.spyOn(console, 'error').mockImplementation(() => {});
        const loop = path.join(scratch(), name);
        fs.symlinkSync(loop, loop);
        expect(parse(loop)?.map(plain)).toEqual([loop]);
        expect(error).toHaveBeenCalledTimes(1);
        const line = error.mock.calls[0].join(' ');
        expect(line).toContain('LIGHTROOM_AGENT_ALLOWED_CATALOGS');
        expect(line).toContain(JSON.stringify(loop));
        expect(line).toContain('ELOOP');
        expect(line).not.toMatch(/[\r\n]/);
      },
    );
  });
});
