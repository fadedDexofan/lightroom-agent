import fs from 'node:fs';
import { describe, it, expect } from 'vitest';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import { helpText } from '../../src/cli/cli.js';
import { VERSION } from '../../src/version.js';
import { createMcpServer } from '../../src/cli/create-server.js';
import { createToolAccess } from '../../src/tools/tool-access.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';

describe('published settings', () => {
  it('settings_published_alike: help and reference name the same variables, the registry and the bundle the same', () => {
    const published = (file: string) => fs.readFileSync(`../${file}`, 'utf8');
    const manifest = JSON.parse(published('mcpb/manifest.json')) as {
      server: { mcp_config: { env: Record<string, string> } };
    };
    const registry = JSON.parse(published('server.json')) as {
      packages: { environmentVariables: { name: string }[] }[];
    };
    const named = (text: string, form: RegExp) => [...text.matchAll(form)].map((match) => match[1]).sort();

    expect(named(helpText(), /^ {2}(LIGHTROOM_AGENT_\w+)/gm)).toEqual(
      named(published('docs/reference.md'), /^\| `(LIGHTROOM_AGENT_\w+)`/gm),
    );
    expect(registry.packages[0].environmentVariables.map(({ name }) => name).sort()).toEqual(
      Object.keys(manifest.server.mcp_config.env).sort(),
    );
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
