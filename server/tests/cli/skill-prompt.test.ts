import { describe, it, expect } from 'vitest';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import fs from 'node:fs';
import path from 'node:path';
import { createMcpServer } from '../../src/cli/create-server.js';
import { createToolAccess } from '../../src/tools/tool-access.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import { TOOL_DEFINITIONS } from '../../src/tools/list-tools-handler.js';
import { SERVER_INSTRUCTIONS } from '../../src/cli/server-instructions.js';

interface ManifestPrompt {
  name: string;
  description?: string;
  arguments?: string[];
  text: string;
}

function readManifestPrompts(): ManifestPrompt[] {
  const manifestPath = path.resolve(process.cwd(), '..', 'mcpb', 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { prompts?: ManifestPrompt[] };
  return manifest.prompts ?? [];
}

async function connect(): Promise<Client> {
  const server = createMcpServer(
    createCallToolHandler({
      admitted: () => null,
      dispatcher: { call: async () => ({ id: 'x', result: {} }) },
    }),
    createToolAccess({ toolsets: ['core'], readOnly: false }),
  );
  const client = new Client({ name: 'test-client', version: '1.0.0' });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
  return client;
}

describe('served prompts vs mcpb manifest', () => {
  it('declares exactly the prompts the server lists', async () => {
    const client = await connect();
    const { prompts } = await client.listPrompts();
    await client.close();

    expect(readManifestPrompts().map((prompt) => [prompt.name, prompt.description])).toEqual(
      prompts.map((prompt) => [prompt.name, prompt.description]),
    );
  });

  it('declares the joined, trimmed text Claude Desktop compares with each served prompt', async () => {
    const client = await connect();
    const declared = readManifestPrompts();
    const served = await Promise.all(
      declared.map(async (prompt) => {
        const { messages } = await client.getPrompt({ name: prompt.name });
        return messages
          .map((message) => (message.content.type === 'text' ? message.content.text : ''))
          .join('\n')
          .trim();
      }),
    );
    await client.close();

    expect(declared.length).toBeGreaterThan(0);
    for (const [index, prompt] of declared.entries()) {
      expect(prompt.arguments).toBeUndefined();
      expect(prompt.text).not.toMatch(/\$\{arguments\.\w+\}/);
      expect(prompt.text).toBe(served[index]);
    }
  });
});

const SKILL_ROOT = path.resolve(process.cwd(), '..', 'skills', 'lightroom-agent');
const TOOLS_REFERENCE = path.join(SKILL_ROOT, 'references', 'tools', 'tools.md');
const NAMED_AS_NOT_SETTABLE = new Set(['ChromaticAberrationR']);

function skillFiles(dir = SKILL_ROOT): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const entryPath = path.join(dir, entry.name);
    if (entry.isDirectory()) return skillFiles(entryPath);
    return entry.name.endsWith('.md') ? [entryPath] : [];
  });
}

function publishedWords(): Set<string> {
  const serverEntry = JSON.parse(fs.readFileSync(path.resolve(process.cwd(), '..', 'server.json'), 'utf8')) as {
    packages: { environmentVariables?: { name: string }[] }[];
  };
  const settings = serverEntry.packages.flatMap((entry) => (entry.environmentVariables ?? []).map(({ name }) => name));
  const corpus = [JSON.stringify(TOOL_DEFINITIONS), SERVER_INSTRUCTIONS, ...settings].join('\n');
  return new Set(corpus.match(/[A-Za-z_][A-Za-z0-9_]*/g));
}

function looksLikeIdentifier(word: string, span: string): boolean {
  return (
    /^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*\*?$/.test(span) ||
    new RegExp(`^${word}:\\s`).test(span) ||
    word.includes('_') ||
    /[a-z][A-Z]/.test(word)
  );
}

describe('bundled skill vs tool contracts', () => {
  it('names only identifiers the published contracts, server instructions or settings carry', () => {
    const words = publishedWords();
    const missing: string[] = [];
    for (const file of skillFiles()) {
      for (const [, span] of fs.readFileSync(file, 'utf8').matchAll(/`([^`\n]+)`/g)) {
        for (const match of span.matchAll(/([A-Za-z_][A-Za-z0-9_]*)(\*)?/g)) {
          const [, word, wildcard] = match;
          if (!looksLikeIdentifier(word, span) || NAMED_AS_NOT_SETTABLE.has(word)) continue;
          const known = wildcard ? [...words].some((candidate) => candidate.startsWith(word)) : words.has(word);
          if (!known) missing.push(`${path.relative(SKILL_ROOT, file)}: ${word}`);
        }
      }
    }
    expect(missing).toEqual([]);
  });

  it('lists exactly the writers whose descriptions leave remaining what the time budget did not reach', () => {
    const line = fs
      .readFileSync(TOOLS_REFERENCE, 'utf8')
      .split('\n')
      .find((text) => text.startsWith('- Photo-list writers:'));
    const listed = [...(line ?? '').split('. ')[0].matchAll(/`([a-z_]+)`/g)].map(([, name]) => name).sort();
    const writers = TOOL_DEFINITIONS.filter(
      (tool) =>
        tool.annotations?.readOnlyHint !== true &&
        (tool.description ?? '')
          .split(/\.\s/)
          .some((sentence) => /time budget/.test(sentence) && /\bremaining\b/.test(sentence)),
    )
      .map((tool) => tool.name)
      .sort();

    expect(writers.length).toBeGreaterThan(0);
    expect(listed).toEqual(writers);
  });

  it('keeps the tools reference under 25 KB', () => {
    expect(fs.statSync(TOOLS_REFERENCE).size).toBeLessThan(25 * 1024);
  });
});
