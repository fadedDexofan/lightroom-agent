import { describe, it, expect } from 'vitest';
import { Client, InMemoryTransport } from '@modelcontextprotocol/client';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawnSync } from 'node:child_process';
import { createMcpServer } from '../../src/cli/create-server.js';
import { createToolAccess } from '../../src/tools/tool-access.js';
import { createCallToolHandler, NOT_CONNECTED_MESSAGE } from '../../src/tools/tool-handler.js';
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
      admitted: () => ({ generation: 0, reason: NOT_CONNECTED_MESSAGE }),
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
const TOOLS_DIR = path.join(SKILL_ROOT, 'references', 'tools');
const NAMED_AS_NOT_SETTABLE = new Set(['ChromaticAberrationR']);

function skillFiles(dir = SKILL_ROOT): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const entryPath = path.join(dir, entry.name);
    if (entry.isDirectory()) return skillFiles(entryPath);
    return [entryPath];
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
      if (!file.endsWith('.md')) continue;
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
      .readFileSync(path.join(TOOLS_DIR, 'tools.md'), 'utf8')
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

  it.each(skillFiles(TOOLS_DIR))('keeps %s under 25 KB', (file) => {
    expect(fs.statSync(file).size).toBeLessThan(25 * 1024);
  });
});

describe('skill size check in the build', () => {
  const SKILL_MD = '---\nname: lightroom-agent\ndescription: A fixture skill.\n---\n\n# Fixture\n';
  const SKILL_MD_BYTES = Buffer.byteLength(SKILL_MD);

  function generateWith(references: Record<string, number>): { status: number | null; stderr: string } {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'skill-size-'));
    try {
      const skill = path.join(root, 'skills', 'lightroom-agent');
      fs.mkdirSync(path.join(root, 'server', 'scripts'), { recursive: true });
      fs.mkdirSync(path.join(root, 'server', 'src', 'cli'), { recursive: true });
      fs.mkdirSync(path.join(root, 'mcpb'));
      fs.copyFileSync(
        path.resolve('scripts', 'generate-skill.mjs'),
        path.join(root, 'server', 'scripts', 'generate-skill.mjs'),
      );
      fs.writeFileSync(path.join(root, 'mcpb', 'manifest.json'), '{}');
      fs.mkdirSync(skill, { recursive: true });
      fs.writeFileSync(path.join(skill, 'SKILL.md'), SKILL_MD);
      for (const group of ['tools', 'workflow', 'genres'])
        fs.mkdirSync(path.join(skill, 'references', group), { recursive: true });
      for (const [file, bytes] of Object.entries(references)) {
        fs.writeFileSync(path.join(skill, 'references', file), 'a'.repeat(bytes));
      }
      const result = spawnSync(process.execPath, [path.join(root, 'server', 'scripts', 'generate-skill.mjs')], {
        encoding: 'utf8',
      });
      return { status: result.status, stderr: result.stderr };
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  }

  it('builds a skill whose largest file holds 100,000 bytes', () => {
    expect(generateWith({ 'tools/largest.md': 100_000, 'workflow/flow.md': 10, 'genres/notes.txt': 10 })).toMatchObject(
      {
        status: 0,
      },
    );
  });

  it('fails on a file over 100,000 bytes', () => {
    const { status, stderr } = generateWith({ 'tools/large.txt': 100_001 });
    expect(status).not.toBe(0);
    expect(stderr).toContain('references/tools/large.txt (100001 bytes) passes the 100000-byte limit');
  });

  it('fails on a skill over 400,000 bytes, counting every file of the reference groups', () => {
    const { status, stderr } = generateWith({
      'tools/a.md': 100_000,
      'workflow/b.md': 100_000,
      'genres/c.txt': 100_000,
      'genres/d.md': 100_001 - SKILL_MD_BYTES,
    });
    expect(status).not.toBe(0);
    expect(stderr).toContain("the skill's 5 files hold 400001 bytes, past the 400000-byte limit");
  });
});
