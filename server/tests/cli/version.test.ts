import fs from 'node:fs';
import { describe, it, expect } from 'vitest';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { helpText } from '../../src/cli/cli.js';
import { VERSION } from '../../src/version.js';
import { createMcpServer } from '../../src/cli/create-server.js';
import { createToolAccess } from '../../src/tools/tool-access.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';

describe('published settings', () => {
  it('allowed_catalogs_published_everywhere: beside the read-only setting, with one syntax', () => {
    const published = (file: string) => fs.readFileSync(`../${file}`, 'utf8');
    const manifest = JSON.parse(published('mcpb/manifest.json')) as {
      server: { mcp_config: { env: Record<string, string> } };
      user_config: Record<string, { type: string; default: unknown; required: boolean; description: string }>;
    };
    const registry = JSON.parse(published('server.json')) as {
      packages: { environmentVariables: { name: string; description: string }[] }[];
    };
    const after = (names: string[]) => names[names.indexOf('LIGHTROOM_AGENT_READ_ONLY') + 1];
    const variables = registry.packages[0].environmentVariables;
    const help = helpText().split('\n');
    const helpAt = help.findIndex((line) => line.includes('LIGHTROOM_AGENT_READ_ONLY')) + 1;
    const table = published('docs/reference.md').split('\n');
    const row = table[table.findIndex((line) => line.startsWith('| `LIGHTROOM_AGENT_READ_ONLY`')) + 1];

    expect(help[helpAt]).toContain('LIGHTROOM_AGENT_ALLOWED_CATALOGS');
    expect(row).toContain('`LIGHTROOM_AGENT_ALLOWED_CATALOGS`');
    expect(after(variables.map(({ name }) => name))).toBe('LIGHTROOM_AGENT_ALLOWED_CATALOGS');
    expect(after(Object.keys(manifest.server.mcp_config.env))).toBe('LIGHTROOM_AGENT_ALLOWED_CATALOGS');
    expect(manifest.server.mcp_config.env.LIGHTROOM_AGENT_ALLOWED_CATALOGS).toBe('${user_config.allowed_catalogs}');
    expect(manifest.user_config.allowed_catalogs).toMatchObject({ type: 'string', default: '', required: false });
    for (const description of [
      help.slice(helpAt, helpAt + 2).join(' '),
      row,
      variables.find(({ name }) => name === 'LIGHTROOM_AGENT_ALLOWED_CATALOGS')!.description,
      manifest.user_config.allowed_catalogs.description,
    ]) {
      expect(description.replace(/\s+/g, ' ')).toContain('JSON array of absolute catalog paths or globs');
    }
  });
});

describe('server version', () => {
  it('MCP server reports the shared version', async () => {
    const server = createMcpServer(
      createCallToolHandler({
        admitted: () => 0,
        dispatcher: { call: async () => ({ id: 'x', result: {} }) },
      }),
      createToolAccess({ toolsets: ['core'], readOnly: false }),
    );
    const client = new Client({ name: 'test-client', version: '1.0.0' });
    const [clientT, serverT] = InMemoryTransport.createLinkedPair();
    await Promise.all([server.connect(serverT), client.connect(clientT)]);
    expect(client.getServerVersion()?.version).toBe(VERSION);
    await client.close();
  });
});
