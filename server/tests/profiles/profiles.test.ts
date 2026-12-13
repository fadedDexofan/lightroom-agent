import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { jpegOfPixels } from '../helpers/jpeg.js';
import { envelopeOf } from '../helpers/envelope.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';

const FIXTURES = path.join(import.meta.dirname, '..', 'fixtures', 'profiles');
const LISTED = JSON.parse(fs.readFileSync(path.join(FIXTURES, 'listed.json'), 'utf8')) as Record<string, unknown>[];
const realPlatform = process.platform;
const realEnv = { ProgramFiles: process.env.ProgramFiles, APPDATA: process.env.APPDATA };

function handlerWith(answer: (action: string) => PluginResponse) {
  const call = vi.fn(async (action: string, _params: unknown, _timeout?: number, _options?: unknown) => answer(action));
  return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), call };
}

function sentProfiles(call: ReturnType<typeof handlerWith>['call']): unknown {
  return (call.mock.calls[0][1] as { profiles: unknown }).profiles;
}

beforeEach(() => {
  Object.defineProperty(process, 'platform', { value: 'win32', configurable: true });
  process.env.ProgramFiles = path.join(FIXTURES, 'ProgramFiles');
  process.env.APPDATA = path.join(FIXTURES, 'AppData');
});

afterEach(() => {
  vi.restoreAllMocks();
  Object.defineProperty(process, 'platform', { value: realPlatform, configurable: true });
  for (const [key, value] of Object.entries(realEnv)) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
});

describe('list_profiles', () => {
  it('parses_the_profiles_list_profiles_filters: sends every Look and camera profile of both folders, grouped', async () => {
    const { handler, call } = handlerWith(() => ({
      id: '1',
      result: {
        data: {
          photo_id: '7',
          camera: 'Canon EOS R7',
          camera_matched: true,
          choices: [
            { index: 13, settable: true, treatment: 'color' },
            { index: 1, settable: true, treatment: 'color' },
            { index: 12, settable: true, treatment: 'black_and_white' },
            { index: 10, settable: true, treatment: 'color' },
            { index: 8, settable: false, treatment: 'color', reason: 'requires per-photo AI data' },
          ],
        },
      },
    }));

    const reply = await handler('list_profiles', { photo_ids: [7] });

    expect(call.mock.calls[0][0]).toBe('read_profile_choices');
    expect(call.mock.calls[0][1]).toMatchObject({ photo_ids: [7] });
    expect(sentProfiles(call)).toEqual(LISTED);
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'done',
      data: {
        photo_id: '7',
        camera: 'Canon EOS R7',
        groups: [
          {
            group: 'Adaptive',
            profiles: [{ name: 'Adaptive: Portrait', settable: false, why_not: 'requires per-photo AI data' }],
          },
          {
            group: 'Adobe Raw',
            profiles: [{ name: 'Adobe Color', uuid: 'B952C231111CD8E0ECCF14B86BAA7077', settable: true }],
          },
          {
            group: 'Camera Matching',
            profiles: [
              { name: 'Camera Monochrome', settable: true, treatment: 'black_and_white' },
              { name: 'Camera Standard', settable: true, treatment: 'color' },
            ],
          },
          { group: 'Legacy', profiles: [{ name: 'Adobe Standard', settable: true }] },
        ],
      },
    });
  });

  it('warns when no camera-specific profile matched a raw', async () => {
    const { handler } = handlerWith(() => ({
      id: '1',
      result: { data: { photo_id: '7', camera: 'Canon EOS Kiss X10', camera_matched: false, choices: [] } },
    }));

    const reply = await handler('list_profiles', { photo_ids: [7] });

    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'done',
      warnings: ["no camera-specific profiles matched 'Canon EOS Kiss X10'"],
    });
  });

  it("fails, sending nothing to Lightroom, when Lightroom Classic's folder is missing", async () => {
    process.env.ProgramFiles = path.join(FIXTURES, 'Nowhere');
    const { handler, call } = handlerWith(() => ({ id: '1', result: { data: {} } }));

    const reply = await handler('list_profiles', { photo_ids: [7] });

    expect(call).not.toHaveBeenCalled();
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'failed',
      error: expect.stringContaining(
        path.join(FIXTURES, 'Nowhere', 'Adobe', 'Adobe Lightroom Classic', 'Resources'),
      ) as unknown,
    });
  });
});

describe('the profile cache', () => {
  function profileReads(root: string): string[] {
    const reads: string[] = [];
    const readFile = fs.readFileSync;
    const open = fs.openSync;
    vi.spyOn(fs, 'readFileSync').mockImplementation(((file: fs.PathOrFileDescriptor, options?: unknown) => {
      if (String(file).startsWith(root)) reads.push(path.basename(String(file)));
      return readFile(file, options as BufferEncoding);
    }) as typeof fs.readFileSync);
    vi.spyOn(fs, 'openSync').mockImplementation(((file: fs.PathLike, flags: fs.OpenMode) => {
      if (String(file).startsWith(root)) reads.push(path.basename(String(file)));
      return open(file, flags);
    }) as typeof fs.openSync);
    return reads;
  }

  it('parses no profile file again until one changes, is added or is removed', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'lragent-profiles-'));
    try {
      fs.cpSync(FIXTURES, root, { recursive: true });
      process.env.ProgramFiles = path.join(root, 'ProgramFiles');
      process.env.APPDATA = path.join(root, 'AppData');
      const looks = path.join(root, 'AppData', 'Adobe', 'CameraRaw', 'Settings', 'My Looks');
      const warm = path.join(looks, 'Warm Base.xmp');
      const artistic = path.join(
        root,
        'ProgramFiles',
        'Adobe',
        'Adobe Lightroom Classic',
        'Resources',
        'Settings',
        'Adobe',
        'Profiles',
        'Artistic',
        'Artistic 01.xmp',
      );
      const listedTime = new Date(Date.UTC(2029, 0, 1));
      for (const file of [warm, artistic]) fs.utimesSync(file, listedTime, listedTime);
      const { handler, call } = handlerWith(() => ({
        id: '1',
        result: { data: { photo_id: '7', camera: 'X', choices: [] } },
      }));
      const names = (index: number) =>
        (call.mock.calls[index][1] as { profiles: { name: string }[] }).profiles.map(({ name }) => name);
      await handler('list_profiles', { photo_ids: [7] });
      const reads = profileReads(root);

      await handler('list_profiles', { photo_ids: [7] });

      expect(reads).toEqual([]);
      expect(call.mock.calls[1][1]).toEqual(call.mock.calls[0][1]);

      const original = fs.readFileSync(warm, 'utf8');
      const sameSize = original.replace('Warm &#x42;ase', 'Warm Base Edit');
      expect(Buffer.byteLength(sameSize)).toBe(Buffer.byteLength(original));
      fs.writeFileSync(warm, sameSize);
      fs.utimesSync(warm, new Date(Date.UTC(2030, 0, 1)), new Date(Date.UTC(2030, 0, 1)));
      fs.writeFileSync(artistic, fs.readFileSync(artistic, 'utf8').replaceAll('Artistic 01', 'Artistic 01 Renamed'));
      fs.utimesSync(artistic, listedTime, listedTime);
      fs.writeFileSync(
        path.join(looks, 'Cool Base.xmp'),
        sameSize
          .replace('Warm Base Edit', 'Cool Base')
          .replace('11112222333344445555666677778888', '99992222333344445555666677778888'),
      );
      fs.rmSync(path.join(root, 'AppData', 'Adobe', 'CameraRaw', 'CameraProfiles', 'Canon EOS R7 ND Filter.dcp'));
      reads.length = 0;

      await handler('list_profiles', { photo_ids: [7] });

      expect(reads.sort()).toEqual(['Artistic 01.xmp', 'Cool Base.xmp', 'Warm Base.xmp']);
      const renamed: Record<string, string[]> = {
        'Artistic 01': ['Artistic 01 Renamed'],
        'Warm Base': ['Cool Base', 'Warm Base Edit'],
      };
      expect(names(2)).toEqual(
        names(0)
          .filter((name) => name !== 'ND Filter')
          .flatMap((name) => renamed[name] ?? [name]),
      );
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });
});

describe('render_photo', () => {
  it('resolves all profile names before the first render', async () => {
    const { handler, call } = handlerWith(() => ({ id: '1', error: 'too late' }));
    const reply = await handler('render_photo', {
      photo_ids: [7],
      variants: [{ label: 'base' }, { label: 'missing', profile: 'Absent' }],
    });
    expect(call).not.toHaveBeenCalled();
    expect(envelopeOf(reply)).toMatchObject({ outcome: 'failed', error: expect.stringContaining('Absent') as unknown });
  });

  it('checks the profile of a later variant against the camera before rendering the saved variant', async () => {
    const { handler, call } = handlerWith((action) => ({
      id: 'r',
      error: action === 'prepare_renders' ? 'Camera mismatch' : 'acquired',
      effect: 'none',
    }));
    const reply = await handler('render_photo', {
      photo_ids: [7],
      variants: [{ label: 'base' }, { label: 'trial', profile: 'Camera Standard' }],
    });
    expect(call.mock.calls.map(([action]) => action)).toEqual(['prepare_renders']);
    expect(envelopeOf(reply).error).toContain('Camera mismatch');
  });

  it('selects installed profiles by group and uuid before rendering', async () => {
    const { handler, call } = handlerWith(() => ({ id: 'r', error: 'copy route', effect: 'none' }));
    await handler('render_photo', {
      photo_ids: [7],
      variants: [
        { label: 'group', profile: { profile: 'Camera Standard', group: 'Camera Matching' } },
        { label: 'uuid', profile: { uuid: 'DEA6FAEE53043AC17C1EB384D11F32F7' } },
      ],
    });
    expect(call.mock.calls.map(([action, params]) => [action, params])).toMatchObject([
      [
        'prepare_renders',
        {
          developments: [
            { profile: { candidates: [{ name: 'Camera Standard' }] } },
            { profile: { candidates: [{ name: 'Artistic 01' }] } },
          ],
        },
      ],
    ]);
  });

  it('supplies complete Look tables, base profiles and DCP settings to the renderer', async () => {
    const { handler, call } = handlerWith(() => ({ id: '1', error: 'copy route', effect: 'none' }));
    await handler('render_photo', {
      photo_ids: [7],
      variants: [
        { label: 'look', profile: 'Adobe Color' },
        { label: 'dcp', profile: 'Camera Standard' },
      ],
    });
    expect(call.mock.calls.map(([action, params]) => [action, params])).toMatchObject([
      [
        'prepare_renders',
        {
          photo_ids: [7],
          developments: [
            {
              profile: {
                candidates: [
                  {
                    name: 'Adobe Color',
                    settings: {
                      CameraProfile: 'Adobe Standard',
                      Look: { Name: 'Adobe Color' },
                      Table_E1095149FDB39D7A057BAB208837E2E1: 'fixture-look-table',
                    },
                  },
                ],
                bases: [
                  { name: 'Adobe Standard', camera: 'Canon EOS R7' },
                  { name: 'Adobe Standard', camera: 'Fujifilm X-T4' },
                ],
              },
            },
            { profile: { candidates: [{ settings: { CameraProfile: 'Camera Standard', Look: {} } }] } },
          ],
        },
      ],
    ]);
  });
});

describe('set_profile', () => {
  const adobeStandard = LISTED.filter((profile) => profile.kind === 'dcp' && profile.name === 'Adobe Standard');

  it.each([
    [
      'B&W 01',
      {
        Look: {
          Name: 'B&W 01',
          Parameters: { ConvertToGrayscale: true, RGBTable: '0A0B0C0D0E0F10111213141516171819' },
        },
        Table_0A0B0C0D0E0F10111213141516171819: 'fixture-bw-table',
      },
    ],
    ['Camera Monochrome', { CameraProfile: 'Camera Monochrome', Look: {} }],
  ] as const)(
    'sends the treatment alongside %s for both a write and a temporary development',
    async (profile, settings) => {
      const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'profile-render-'));
      try {
        const jpeg = await jpegOfPixels({ width: 24, height: 16, data: Buffer.alloc(24 * 16 * 4, 128) });
        const file = path.join(dir, 'copy.jpg');
        fs.writeFileSync(file, jpeg);
        const companions = [{ key: 'ConvertToGrayscale', value: true }];
        const { handler, call } = handlerWith((action) => {
          if (action === 'prepare_renders')
            return { id: 'p', result: { data: { rows: [{ photo_id: '7', copy: true, companions }] } } };
          if (action === 'render_copy')
            return {
              id: 'c',
              result: { data: { photo_id: '7', path: file, route: 'temporary_copy', left_on_photo: [] } },
            };
          return { id: 'w', result: { data: { photo_id: '7' } } };
        });
        await handler('set_profile', { photo_ids: [7], profile });
        const response = await handler('render_photo', {
          photo_ids: [7],
          develop: { profile, settings: { GrayMixerRed: -40 } },
        });
        const choice = { candidates: [{ name: profile, settings: { ...settings, ConvertToGrayscale: true } }] };
        expect(call.mock.calls.map(([action, params]) => [action, params])).toMatchObject([
          ['write_profile', choice],
          ['prepare_renders', { developments: [{ profile: choice }] }],
          ['render_copy', { photo_id: '7', develop: { profile: choice, settings: { GrayMixerRed: -40 }, companions } }],
        ]);
        expect(envelopeOf(response)).toMatchObject({
          outcome: 'done',
          data: { route: 'temporary_copy', left_on_photo: [], width: 24, height: 16 },
        });
        expect(response.content[1]).toEqual({ type: 'image', mimeType: 'image/jpeg', data: jpeg.toString('base64') });
      } finally {
        fs.rmSync(dir, { recursive: true, force: true });
      }
    },
  );

  it('identifies an Adaptive profile for the gate and reports its refusal per photo', async () => {
    const { handler, call } = handlerWith(() => ({
      id: '1',
      result: { failed: [{ photo_id: '7', reason: 'An Adaptive profile requires per-photo AI data' }] },
    }));
    const reply = await handler('set_profile', { photo_ids: [7], profile: 'Adaptive: Portrait' });
    expect(call.mock.calls[0][1]).toMatchObject({ candidates: [{ name: 'Adaptive: Portrait', adaptive: true }] });
    expect(envelopeOf(reply)).toMatchObject({
      outcome: 'failed',
      failed: [{ photo_id: '7', reason: 'An Adaptive profile requires per-photo AI data' }],
    });
  });

  it('sends_the_profile_read_from_its_file: the expanded Look with its tables, or a camera profile with an empty Look', async () => {
    const { handler, call } = handlerWith(() => ({ id: '1', result: { data: { photo_id: '7' } } }));

    await handler('set_profile', { photo_ids: [7], profile: 'Adobe Color' });
    await handler('set_profile', { photo_ids: [7], profile: 'Adobe Monochrome' });
    await handler('set_profile', { photo_ids: [7], uuid: 'DEA6FAEE53043AC17C1EB384D11F32F7' });
    await handler('set_profile', { photo_ids: [7], profile: 'Camera Standard', group: 'Camera Matching' });
    await handler('set_profile', { photo_ids: [7], profile: 'Warm Base' });

    expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual([
      [
        'write_profile',
        {
          photo_ids: [7],
          candidates: [
            {
              ...LISTED[0],
              settings: {
                CameraProfile: 'Adobe Standard',
                Look: {
                  Name: 'Adobe Color',
                  UUID: 'B952C231111CD8E0ECCF14B86BAA7077',
                  Amount: 1,
                  SupportsAmount: false,
                  SupportsMonochrome: false,
                  SupportsOutputReferred: false,
                  Copyright: '© 2018 Adobe Systems, Inc.',
                  Group: { 'x-default': 'Profiles' },
                  Parameters: {
                    Version: '10.3',
                    ProcessVersion: '10.0',
                    ConvertToGrayscale: false,
                    CameraProfile: 'Adobe Standard',
                    LookTable: 'E1095149FDB39D7A057BAB208837E2E1',
                    ToneCurvePV2012: [0, 0, 22, 16, 255, 255],
                    ToneCurvePV2012Red: [0, 0, 255, 255],
                  },
                },
                Table_E1095149FDB39D7A057BAB208837E2E1: 'fixture-look-table',
              },
            },
          ],
          bases: adobeStandard,
        },
      ],
      [
        'write_profile',
        {
          photo_ids: [7],
          candidates: [
            {
              ...LISTED[1],
              settings: {
                CameraProfile: 'Adobe Standard',
                ConvertToGrayscale: true,
                Look: {
                  Name: 'Adobe Monochrome',
                  UUID: '0CFE8F8AB5F63B2A73CE0B0077D20817',
                  Amount: 1,
                  SupportsAmount: false,
                  SupportsMonochrome: false,
                  SupportsOutputReferred: false,
                  Copyright: '© 2018 Adobe Systems, Inc.',
                  Group: { 'x-default': 'Profiles' },
                  Parameters: {
                    Version: '10.3',
                    ProcessVersion: '10.0',
                    Clarity2012: 8,
                    ConvertToGrayscale: true,
                    CameraProfile: 'Adobe Standard',
                    LookTable: '73ED6C18DDE909DD7EA2D771F5AC282D',
                    ToneCurvePV2012: [0, 0, 64, 56, 128, 128, 192, 197, 255, 255],
                    ToneCurvePV2012Red: [0, 0, 255, 255],
                    ToneCurvePV2012Green: [0, 0, 255, 255],
                    ToneCurvePV2012Blue: [0, 0, 255, 255],
                  },
                },
                Table_73ED6C18DDE909DD7EA2D771F5AC282D: 'fixture-monochrome-table',
              },
            },
          ],
          bases: adobeStandard,
        },
      ],
      [
        'write_profile',
        {
          photo_ids: [7],
          candidates: [
            {
              ...LISTED[2],
              settings: {
                Look: {
                  Name: 'Artistic 01',
                  UUID: 'DEA6FAEE53043AC17C1EB384D11F32F7',
                  Amount: 1,
                  SupportsAmount: true,
                  SupportsMonochrome: false,
                  SupportsOutputReferred: true,
                  Copyright: '© 2018 Adobe Systems, Inc.',
                  Group: { 'x-default': 'Artistic' },
                  Parameters: {
                    Version: '10.3',
                    ProcessVersion: '10.0',
                    ConvertToGrayscale: false,
                    LookTable: 'E1095149FDB39D7A057BAB208837E2E1',
                    RGBTable: 'BD510A12D9BF555B0328CD473B1392E0',
                    RGBTableAmount: 0.5,
                  },
                },
                Table_E1095149FDB39D7A057BAB208837E2E1: 'fixture-look-table',
                Table_BD510A12D9BF555B0328CD473B1392E0: 'fixture-rgb-table',
              },
            },
          ],
          bases: [],
        },
      ],
      [
        'write_profile',
        {
          photo_ids: [7],
          candidates: [{ ...LISTED[12], settings: { CameraProfile: 'Camera Standard', Look: {} } }],
          bases: [],
        },
      ],
      [
        'write_profile',
        {
          photo_ids: [7],
          candidates: [
            {
              ...LISTED[8],
              settings: {
                CameraProfile: 'Adobe Standard',
                Look: {
                  Name: 'Warm Base',
                  UUID: '11112222333344445555666677778888',
                  Amount: 1,
                  SupportsAmount: false,
                  SupportsMonochrome: false,
                  SupportsOutputReferred: false,
                  Copyright: '',
                  Group: { 'x-default': 'My Looks' },
                  Parameters: {
                    Version: '16.0',
                    ProcessVersion: '15.4',
                    ConvertToGrayscale: false,
                    CameraProfile: 'Adobe Standard',
                    Saturation: 8,
                  },
                },
              },
            },
          ],
          bases: adobeStandard,
        },
      ],
    ]);
  });

  it('selects_identity_and_write_from_one_read: a file replaced after the listing does not change the write', async () => {
    const { handler, call } = handlerWith(() => ({ id: '1', result: { data: { photo_id: '7' } } }));
    const color = path.join(
      FIXTURES,
      'ProgramFiles',
      'Adobe',
      'Adobe Lightroom Classic',
      'Resources',
      'Settings',
      'Adobe',
      'Profiles',
      'Adobe Raw',
      'Adobe Color.xmp',
    );
    const blackAndWhite = fs.readFileSync(path.join(path.dirname(color), '..', 'B&W', 'B&W 01.xmp'), 'utf8');
    const read = fs.readFileSync;
    let reads = 0;
    vi.spyOn(fs, 'readFileSync').mockImplementation(((file: fs.PathOrFileDescriptor, options?: unknown) => {
      if (file === color && reads++ > 0) return blackAndWhite;
      return read(file, options as BufferEncoding);
    }) as typeof fs.readFileSync);

    await handler('set_profile', { photo_ids: [7], profile: 'Adobe Color' });

    const [candidate] = (
      call.mock.calls[0][1] as {
        candidates: { name: string; monochrome: boolean; settings: { Look: { Name: string } } }[];
      }
    ).candidates;
    expect([candidate.name, candidate.monochrome, candidate.settings.Look.Name]).toEqual([
      'Adobe Color',
      false,
      'Adobe Color',
    ]);
  });

  it('fails, writing nothing, when no installed profile has that name', async () => {
    const { handler, call } = handlerWith(() => ({ id: '1', result: { data: {} } }));

    const reply = await handler('set_profile', { photo_ids: [7], profile: 'Camera Standard', group: 'Legacy' });

    expect(call).not.toHaveBeenCalled();
    expect(envelopeOf(reply)).toMatchObject({ outcome: 'failed' });
  });

  it('sends an amount to the plug-in without reading the profile files', async () => {
    process.env.ProgramFiles = path.join(FIXTURES, 'Nowhere');
    const { handler, call } = handlerWith(() => ({ id: '1', result: { data: { photo_id: '7', amount: 70 } } }));

    await handler('set_profile', { photo_ids: [7], amount: 70 });

    expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual([
      ['write_profile', { photo_ids: [7], amount: 70 }],
    ]);
  });
});
