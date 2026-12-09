import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import fs from 'node:fs';
import path from 'node:path';
import { requestPort, responsePort, writePortDefaults } from '../../src/bridge/ports.js';

describe('ports', () => {
  const originalReq = process.env.LIGHTROOM_AGENT_REQUEST_PORT;
  const originalRes = process.env.LIGHTROOM_AGENT_RESPONSE_PORT;

  beforeEach(() => {
    delete process.env.LIGHTROOM_AGENT_REQUEST_PORT;
    delete process.env.LIGHTROOM_AGENT_RESPONSE_PORT;
  });

  afterEach(() => {
    if (originalReq === undefined) delete process.env.LIGHTROOM_AGENT_REQUEST_PORT;
    else process.env.LIGHTROOM_AGENT_REQUEST_PORT = originalReq;
    if (originalRes === undefined) delete process.env.LIGHTROOM_AGENT_RESPONSE_PORT;
    else process.env.LIGHTROOM_AGENT_RESPONSE_PORT = originalRes;
  });

  const PORTS = [
    ['LIGHTROOM_AGENT_REQUEST_PORT', requestPort, 58763],
    ['LIGHTROOM_AGENT_RESPONSE_PORT', responsePort, 58764],
  ] as const;

  it.each(PORTS)('%s defaults when unset, empty or blank', (name, port, fallback) => {
    expect(port()).toBe(fallback);
    for (const blank of ['', '   ']) {
      process.env[name] = blank;
      expect(port()).toBe(fallback);
    }
  });

  it.each([
    ['12345', 12345],
    ['  9000  ', 9000],
    ['1', 1],
    ['65535', 65535],
  ])('accepts %j as port %i', (value, expected) => {
    for (const [name, port] of PORTS) {
      process.env[name] = value;
      expect(port()).toBe(expected);
    }
  });

  it.each(['abc', '0', '65536', '-1', '1234.5'])('refuses %j, naming the variable and the value', (value) => {
    for (const [name, port] of PORTS) {
      process.env[name] = value;
      expect(() => port()).toThrow(name);
      expect(() => port()).toThrow(value);
    }
  });

  it('carries changed defaults into the desktop bundle and the registry, and the bundle hands them to the server', () => {
    type Manifest = Parameters<typeof writePortDefaults>[0];
    type Registry = Parameters<typeof writePortDefaults>[1];
    const read = <T>(file: string): T =>
      JSON.parse(fs.readFileSync(path.resolve(process.cwd(), '..', file), 'utf8')) as T;
    const manifest = read<Manifest>('mcpb/manifest.json');
    const registry = read<Registry>('server.json');

    writePortDefaults(manifest, registry, { request: 50001, response: 50002 });

    const env = manifest.server.mcp_config.env;
    for (const name of ['LIGHTROOM_AGENT_REQUEST_PORT', 'LIGHTROOM_AGENT_RESPONSE_PORT']) {
      process.env[name] = env[name].replace(/^\$\{user_config\.(\w+)\}$/, (_, key: string) =>
        String(manifest.user_config[key].default),
      );
    }
    expect([requestPort(), responsePort()]).toEqual([50001, 50002]);
    const variables = registry.packages
      .flatMap((entry) => entry.environmentVariables ?? [])
      .filter((variable) => variable.name.endsWith('_PORT'));
    expect(variables.map((variable) => [variable.name, variable.default])).toEqual([
      ['LIGHTROOM_AGENT_REQUEST_PORT', '50001'],
      ['LIGHTROOM_AGENT_RESPONSE_PORT', '50002'],
    ]);
  });
});
