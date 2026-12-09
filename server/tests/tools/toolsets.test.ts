import { describe, it, expect } from 'vitest';
import fs from 'node:fs';
import path from 'node:path';
import { parseToolsets } from '../../src/tools/toolsets.js';
import { TOOL_DEFINITIONS } from '../../src/tools/list-tools-handler.js';
import { PLUGIN_ACTIONS, TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';

describe('toolset parser', () => {
  it.each([undefined, '', '   ', '\t\n'])('defaults %o to core', (raw) => {
    expect(parseToolsets(raw)).toEqual(['core']);
  });

  it.each([
    ['core', ['core']],
    ['develop', ['core', 'develop']],
    ['masks', ['core', 'masks']],
    ['masks, develop,core,develop', ['core', 'develop', 'masks']],
    ['all', ['core', 'develop', 'masks']],
    ['all,develop', ['core', 'develop', 'masks']],
  ])('parses %s', (raw, expected) => {
    expect(parseToolsets(raw)).toEqual(expected);
  });

  it.each(['develp', 'Develop', 'all,typo', ',', 'develop,', '${user_config.toolsets}'])(
    'rejects %s with valid names',
    (raw) => {
      expect(() => parseToolsets(raw)).toThrow('LIGHTROOM_AGENT_TOOLSETS');
      expect(() => parseToolsets(raw)).toThrow('Valid names: core, develop, masks, all');
    },
  );

  it('wires every bundle environment reference to a defined setting with a default', () => {
    const manifest = JSON.parse(fs.readFileSync(path.resolve(process.cwd(), '..', 'mcpb/manifest.json'), 'utf8')) as {
      user_config: Record<string, { default: string | boolean; type: string }>;
      server: { mcp_config: { env: Record<string, string> } };
    };
    const env = manifest.server.mcp_config.env;
    expect(env.LIGHTROOM_AGENT_TOOLSETS).toBe('${user_config.toolsets}');
    expect(manifest.user_config.toolsets.default).toBe('all');
    expect(env.LIGHTROOM_AGENT_READ_ONLY).toBe('${user_config.read_only}');
    expect(manifest.user_config.read_only.default).toBe(false);
    expect(manifest.user_config.read_only.type).toBe('boolean');
    for (const value of Object.values(env)) {
      for (const match of value.matchAll(/\$\{user_config\.([^}]+)\}/g)) {
        expect(manifest.user_config).toHaveProperty(match[1]);
        expect(manifest.user_config[match[1]].default).toBeDefined();
      }
    }
  });
});

describe('published tool contracts', () => {
  it('published_tools_are_identical_across_the_move: every tool keeps its name, schema, rules, description and run target', async () => {
    const published = {
      tools: TOOL_CONTRACTS.map((contract, index) => ({
        ...TOOL_DEFINITIONS[index],
        toolset: contract.toolset,
        run: 'plugin' in contract.run ? contract.run.plugin : 'server' in contract.run ? 'server' : 'local',
        duration: contract.duration,
        develop: contract.develop,
        rules: contract.rules?.map((rule) => rule.text),
      })),
      plugin_actions: PLUGIN_ACTIONS,
    };
    await expect(JSON.stringify(published, null, 2) + '\n').toMatchFileSnapshot('../fixtures/published-tools.json');
  });
});
