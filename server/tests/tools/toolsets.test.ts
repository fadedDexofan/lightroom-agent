import { describe, it, expect } from 'vitest';
import fs from 'node:fs';
import path from 'node:path';
import { parseToolsets, type Toolset } from '../../src/tools/toolsets.js';
import { TOOL_DEFINITIONS, listToolsHandler } from '../../src/tools/list-tools-handler.js';
import { PLUGIN_ACTIONS, TOOL_CONTRACTS, toolsetsOf } from '../../src/tools/tool-contracts.js';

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
        toolsets: toolsetsOf(contract),
        preflight: contract.preflight,
        run:
          'plugin' in contract.run
            ? contract.run.plugin
            : 'server' in contract.run
              ? 'server'
              : 'job' in contract.run
                ? contract.run.job + '_job'
                : 'local',
        duration: contract.duration,
        develop: contract.develop,
        rules: contract.rules?.map((rule) => rule.text),
      })),
      plugin_actions: PLUGIN_ACTIONS,
    };
    await expect(JSON.stringify(published, null, 2) + '\n').toMatchFileSnapshot('../fixtures/published-tools.json');
  });
});

describe('preflight tools', () => {
  const byName = new Map(TOOL_CONTRACTS.map((contract) => [contract.name, contract]));
  const guarded = TOOL_CONTRACTS.filter((contract) => contract.preflight !== undefined);
  const preflights = new Set(guarded.map((contract) => contract.preflight!));
  const listed = (toolset: Toolset, readOnly = false) =>
    listToolsHandler(new Set(parseToolsets(toolset)), readOnly).tools.map((tool) => tool.name);

  it('lists get_mask_write_admission under develop', () => {
    expect(listed('develop')).toContain('get_mask_write_admission');
    expect(listed('develop', true)).toContain('get_mask_write_admission');
  });

  it('names a read tool as every guarded tool preflight', () => {
    expect(guarded.length).toBeGreaterThan(0);
    for (const contract of guarded) {
      const preflight = byName.get(contract.preflight!);
      expect(preflight, contract.name).toBeDefined();
      expect(preflight!.annotations.readOnlyHint, contract.name).toBe(true);
    }
  });

  it.each(guarded.map((contract) => [contract.name, contract.toolset, contract.preflight!] as const))(
    'lists %s and its preflight together under %s',
    (name, toolset, preflight) => {
      expect(listed(toolset)).toEqual(expect.arrayContaining([name, preflight]));
    },
  );

  it('marks every tool whose description sends the caller to a preflight', () => {
    for (const contract of TOOL_CONTRACTS) {
      const named = [...preflights].find(
        (preflight) => preflight !== contract.name && contract.description.includes(preflight),
      );
      if (named) expect(contract.preflight, contract.name).toBe(named);
    }
  });

  it('offers a preflight in no toolset that holds none of its guarded tools', () => {
    for (const toolset of ['core', 'develop', 'masks'] as const) {
      const names = listed(toolset);
      for (const preflight of preflights) {
        expect(names.includes(preflight), `${preflight} under ${toolset}`).toBe(
          guarded.some((contract) => contract.preflight === preflight && names.includes(contract.name)),
        );
      }
    }
  });
});

describe('get_subject_box', () => {
  const listed = (readOnly: boolean) => listToolsHandler(new Set(parseToolsets(undefined)), readOnly).tools;

  it('is a core tool that writes a temporary copy and drives Develop', () => {
    const tool = listed(false).find((candidate) => candidate.name === 'get_subject_box');
    expect(tool?.annotations).toMatchObject({ readOnlyHint: false, destructiveHint: false, openWorldHint: false });
    const contract = TOOL_CONTRACTS.find((candidate) => candidate.name === 'get_subject_box');
    expect(contract).toMatchObject({
      toolset: 'core',
      duration: 'long',
      develop: 'drives',
      run: { plugin: 'masks/HandlerSubjectBox.read' },
    });
  });

  it('is hidden in read-only mode', () => {
    expect(listed(true).map((tool) => tool.name)).not.toContain('get_subject_box');
  });
});
