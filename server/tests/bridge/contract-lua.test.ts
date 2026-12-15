import { describe, expect, it } from 'vitest';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { expectedIdentity, pluginBuild, renderContractLua } from '../../src/bridge/contract-lua.js';

const PLUGIN_DIR = path.resolve(process.cwd(), '..', 'plugin', 'LightroomAgent.lrplugin');

describe('generated Lua contract module', () => {
  it('contract_lua_matches_the_bundle: matches the tables of the TypeScript contract; run npm run build after changing them', () => {
    const tracked = fs.readFileSync(path.join(PLUGIN_DIR, 'Contract.lua'), 'utf8');
    expect(tracked).toBe(renderContractLua(expectedIdentity(PLUGIN_DIR)));
  });
});

describe('constants shared with the plug-in', () => {
  const contract = renderContractLua(expectedIdentity(PLUGIN_DIR));

  it.each([
    ['    DETAIL_RENDER_FOLDER = "lightroom-agent-detail",'],
    ['    DETAIL_RENDER_STALE_MS = 360000,'],
    ['    PREVIEW_REPLY_RESERVE_SECONDS = 10,'],
    ['    SAVED_SETTINGS_DATA_BYTES = 1000000,'],
    ['    STRAIGHT_CURVE = { 0, 0, 255, 255 },'],
    ['    POINT_CURVE_MIN_PAIRS = 2,'],
    ['    WRITE_SETTLE_SECONDS = 2,'],
    ['    GUIDED_UPRIGHT_EXPORTS = 2,'],
    ['    SUBJECT_BOX_SIDECAR_WAIT_SECONDS = 2,'],
    ['    MAX_DABS_PER_STROKE = 2000,'],
    ['    DAB_SPACING_IN_RADII = 0.5,'],
    ['    SPOT_ARGUMENT_DEFAULTS = { opacity = 1, feather = 0.2 },'],
    [
      '    DRY_RUN_LIMITS = { detail_targets = 5, detail_bytes = 12000, missing_bytes = 4000, listed_bytes = 6000, data_bytes = 20000, string_characters = 128 },',
    ],
    ['    DETAIL_RENDER = { jpeg_quality = 100, color_space = "sRGB", output_sharpening = "off" },'],
    ['    RENDER_COLOR_SPACE = "sRGB",'],
    ['    EXPORT_JPEG_QUALITY_DEFAULT = 90,'],
    ['    SDR_JPEG_COLOR_SPACE = "sRGB",'],
    ['    EXPORT_LOCK_STALE_SECONDS = 300,'],
    ['    LEFT_BY_EXPORT = { "one Export history step", "the exported mark" },'],
    ['    WRITTEN_BEFORE_STOP = "written before this stopped",'],
    ['    DUPLICATE_PREVIEW_EDGE = 64,'],
    ['    POINT_COLORS_SETTLE_SECONDS = 2.5,'],
    ['    PANEL_STEADY_SECONDS = 4,'],
    ['    CROP_CLOSE_SECONDS = { landing = 4, steady = 1, limit = 7 },'],
    ['    DISPLAYED_BOX_DECIMAL_PLACES = 4,'],
    ['    METADATA_FILE_VERSION = 3,'],
    ['    DEFAULT_PAGE_OFFSET = 0,'],
    ['    CROP_ARGUMENT_DEFAULTS = { scale = 1, angle = 0 },'],
    [
      [
        '    WARP_NEUTRALS = {',
        '        { key = "PerspectiveUpright", neutral = 0, guidedUpright = "admitted" },',
        '        { key = "PerspectiveVertical", neutral = 0, guidedUpright = "admitted" },',
        '        { key = "PerspectiveHorizontal", neutral = 0, guidedUpright = "refused" },',
        '        { key = "PerspectiveRotate", neutral = 0, guidedUpright = "refused" },',
        '        { key = "PerspectiveScale", neutral = 100, guidedUpright = "refused" },',
        '        { key = "PerspectiveAspect", neutral = 0, guidedUpright = "refused" },',
        '        { key = "PerspectiveX", neutral = 0, guidedUpright = "refused" },',
        '        { key = "PerspectiveY", neutral = 0, guidedUpright = "refused" },',
        '        { key = "LensManualDistortionAmount", neutral = 0, guidedUpright = "refused" },',
        '    },',
      ].join('\n'),
    ],
    ['    STYLE_SUMMARY_GROUP_BYTES = 5900,'],
    [
      [
        '    STYLE_SUMMARY_ISO_BANDS = {',
        '        { max = 400, label = "1-400" },',
        '        { max = 1600, label = "401-1600" },',
        '        { max = 6400, label = "1601-6400" },',
        '        { label = "6401+" },',
        '    },',
      ].join('\n'),
    ],
    [
      [
        '    UPRIGHT_MODES = {',
        '        off = 0,',
        '        automatic = { 1, 2, 3, 4 },',
        '        guided = 5,',
        '    },',
      ].join('\n'),
    ],
    [
      [
        '        added = {',
        '            HueShift = 0,',
        '            SatScale = 0,',
        '            LumScale = 0,',
        '            RangeAmount = 0.5,',
        '            Variance = 0,',
        '            HueRange = { LowerNone = 0, LowerFull = 0.3333333333333333, UpperFull = 0.6666666666666666, UpperNone = 1 },',
        '        },',
        '        write_places = 2,',
        '        full_band_width = 0.01,',
      ].join('\n'),
    ],
  ])('carries %s', (entry) => {
    expect(contract).toContain(`\n${entry}\n`);
  });
});

describe('plug-in build identity', () => {
  it('changes with any Lua file of the bundle and the contract body, ignoring line endings, Contract.lua and other files', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lragent-build-'));
    try {
      const write = (file: string, text: string) => {
        fs.mkdirSync(path.dirname(path.join(dir, file)), { recursive: true });
        fs.writeFileSync(path.join(dir, file), text);
      };
      write('Handler.lua', 'return 1\n');
      write('Contract.lua', 'return {}\n');
      write('notes.txt', 'a');
      write('masks/CLAUDE.md', 'a');
      const base = pluginBuild(dir, 'body');
      expect(base).toMatch(/^[0-9a-f]{16}$/);

      write('Handler.lua', 'return 1\r\n');
      write('Contract.lua', 'return { BUILD = "x" }\n');
      write('notes.txt', 'b');
      write('masks/CLAUDE.md', 'b');
      expect(pluginBuild(dir, 'body')).toBe(base);

      expect(pluginBuild(dir, 'other body')).not.toBe(base);
      write('sub/Nested.lua', 'return 2\n');
      const nested = pluginBuild(dir, 'body');
      expect(nested).not.toBe(base);
      write('Handler.lua', 'return 3\n');
      expect(pluginBuild(dir, 'body')).not.toBe(nested);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
