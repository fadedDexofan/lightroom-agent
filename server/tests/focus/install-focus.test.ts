import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { installFocus } from '../../src/focus/install-focus.js';
import { VERSION } from '../../src/version.js';
import { onHost, restoreHost } from '../helpers/host-platform.js';

const RELEASE = `https://github.com/fadedDexofan/lightroom-agent/releases/download/v${VERSION}/`;
const WORKER = 'focus-worker-darwin-arm64';
const HOST_IS_WINDOWS = process.platform === 'win32';
const WORKERS = ['focus-worker-darwin-arm64', 'focus-worker-win32-x64.exe'];
const MODELS = ['bird_detect_v1_dyn.onnx', 'eye_pose_v0_dyn.onnx', 'yunet_2023mar_dyn.onnx'];
const LICENCES = [
  'focus-worker-LICENSE-LGPL-2.1.txt',
  'focus-models-LICENSE-AGPL-3.0.txt',
  'focus-yunet-LICENSE-MIT.txt',
];
const ASSETS = new Map(
  [...WORKERS, ...MODELS, ...LICENCES, 'focus-SOURCE.md'].map((name) => [name, Buffer.from(`asset ${name}`)]),
);
const SUMS = [...ASSETS]
  .map(([name, bytes]) => `${createHash('sha256').update(bytes).digest('hex')}  ${name}\n`)
  .join('');

let home: string | undefined;

function configFolder(): string {
  home = fs.mkdtempSync(path.join(os.tmpdir(), 'install-focus-'));
  vi.spyOn(os, 'homedir').mockReturnValue(home);
  return path.join(home, '.config', 'lightroom-agent');
}

beforeEach(() => onHost('darwin', 'arm64'));

afterEach(() => {
  restoreHost();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
  if (home) fs.rmSync(home, { recursive: true, force: true });
  home = undefined;
});

function serve(replace: Record<string, Buffer> = {}): string[] {
  const requested: string[] = [];
  vi.stubGlobal('fetch', async (url: string, init?: RequestInit) => {
    expect(init?.signal).toBeInstanceOf(AbortSignal);
    requested.push(url);
    const name = url.slice(RELEASE.length);
    const body = name === 'focus-SHA256SUMS' ? Buffer.from(SUMS) : (replace[name] ?? ASSETS.get(name));
    return url.startsWith(RELEASE) && body
      ? new Response(new Uint8Array(body))
      : new Response('Not Found', { status: 404, statusText: 'Not Found' });
  });
  return requested;
}

describe('install-focus', () => {
  it('verifies_checksums_and_names_licences: installs the release assets only when each matches its checksum, and names their licences', async () => {
    const config = configFolder();
    const folder = path.join(config, 'focus');

    serve({ 'eye_pose_v0_dyn.onnx': Buffer.from('tampered') });
    await expect(installFocus()).rejects.toThrow(/eye_pose_v0_dyn\.onnx does not match its checksum/);
    expect(fs.readdirSync(config)).toEqual([]);

    const requested = serve();
    const report = await installFocus();
    const installed = [WORKER, ...MODELS, ...LICENCES, 'focus-SOURCE.md'];
    expect(fs.readdirSync(folder).sort()).toEqual([...installed].sort());
    for (const name of installed) expect(fs.readFileSync(path.join(folder, name))).toEqual(ASSETS.get(name));
    if (!HOST_IS_WINDOWS) expect(fs.statSync(path.join(folder, WORKER)).mode & 0o111).toBe(0o111);
    expect(requested.every((url) => url.startsWith(RELEASE))).toBe(true);
    expect(report).toContain(folder);
    for (const licence of ['MIT', 'LGPL-2.1', 'AGPL-3.0', ...LICENCES, 'focus-SOURCE.md'])
      expect(report).toContain(licence);
  });

  it('keeps the installed component when its verified replacement cannot be moved into place', async () => {
    const config = configFolder();
    const folder = path.join(config, 'focus');
    serve();
    await installFocus();
    fs.writeFileSync(path.join(folder, 'previous'), 'kept');
    const rename = fs.renameSync;
    vi.spyOn(fs, 'renameSync').mockImplementation((from, to) => {
      if (String(from).includes('.installing-')) throw new Error('EPERM: rename refused');
      rename(from, to);
    });
    await expect(installFocus()).rejects.toThrow('EPERM: rename refused');
    expect(fs.readdirSync(config)).toEqual(['focus']);
    expect(fs.readFileSync(path.join(folder, 'previous'), 'utf8')).toBe('kept');
    expect(fs.existsSync(path.join(folder, WORKER))).toBe(true);
  });

  it('puts an interrupted replacement back and clears staging folders left by earlier runs', async () => {
    const config = configFolder();
    const ended = spawnSync(process.execPath, ['-e', '']).pid;
    fs.mkdirSync(path.join(config, `focus.replaced-${ended}`), { recursive: true });
    fs.writeFileSync(path.join(config, `focus.replaced-${ended}`, 'previous'), 'kept');
    fs.mkdirSync(path.join(config, `focus.installing-${ended}-2`));
    fs.writeFileSync(path.join(config, `focus.installing-${ended}-2`, WORKER), 'partial');
    serve({ 'eye_pose_v0_dyn.onnx': Buffer.from('tampered') });
    await expect(installFocus()).rejects.toThrow(/does not match its checksum/);
    expect(fs.readdirSync(config)).toEqual(['focus']);
    expect(fs.readFileSync(path.join(config, 'focus', 'previous'), 'utf8')).toBe('kept');
  });

  it('leaves the folders of an installer that is still running and names them', async () => {
    const config = configFolder();
    serve();
    await installFocus();
    const live = path.join(config, `focus.installing-${process.ppid}-1`);
    fs.mkdirSync(live);
    fs.writeFileSync(path.join(live, WORKER), 'in progress');
    const report = await installFocus();
    expect(fs.readFileSync(path.join(live, WORKER), 'utf8')).toBe('in progress');
    expect(fs.readdirSync(config).sort()).toEqual(['focus', path.basename(live)].sort());
    expect(report).toContain(`${live} (pid ${process.ppid})`);
  });

  it.each([
    ['darwin', 'x64'],
    ['linux', 'x64'],
  ])('refuses %s-%s, a platform without a published worker, before downloading anything', async (platform, arch) => {
    configFolder();
    onHost(platform, arch);
    const requested = serve();
    await expect(installFocus()).rejects.toThrow(
      `No focus worker is built for ${platform}-${arch}, only for darwin-arm64, win32-x64`,
    );
    expect(requested).toEqual([]);
  });
});
