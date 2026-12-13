import { describe, it, expect, beforeAll, afterAll, afterEach } from 'vitest';
import { execFile, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';
import { pathToFileURL } from 'node:url';
import { listToolsHandler } from '../../src/tools/list-tools-handler.js';
import { FakePlugin, type FakePluginOptions } from '../helpers/fake-plugin.js';
import { parseCli, unsupportedSettings } from '../../src/cli/cli.js';
import { brokerPath } from '../../src/bridge/broker.js';
import { VERSION } from '../../src/version.js';
import { serverIdentity } from '../../src/bridge/server-identity.js';
import { expectedIdentity, renderContractLua } from '../../src/bridge/contract-lua.js';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { SkillsClient } from '@modelcontextprotocol/client/ext/skills';
import type { ToolResponse } from '../../src/tools/tool-result.js';
import { png } from '../helpers/reference-files.js';
import { jpegOfPixels } from '../helpers/jpeg.js';

let BUILD = '';

describe('unsupportedSettings', () => {
  it.each([
    ['darwin', 'lightroom-agent does not read LIGHTROOM_AGENT_READ_only;'],
    ['win32', undefined],
  ] as const)('compares setting names as %s does', (platform, notice) => {
    const reported = unsupportedSettings(
      { LIGHTROOM_AGENT_READ_only: 'true', LIGHTROOM_AGENT_TOOLSETS: 'all' },
      platform,
    );
    if (notice === undefined) expect(reported).toBeUndefined();
    else expect(reported?.startsWith(notice)).toBe(true);
  });

  it('keeps the spelling of an unknown name on win32', () => {
    expect(unsupportedSettings({ Lightroom_Agent_Toolset: 'all' }, 'win32')).toMatch(
      /^lightroom-agent does not read Lightroom_Agent_Toolset;/,
    );
  });
});

describe('parseCli', () => {
  function p(...args: string[]) {
    return parseCli(['node', 'index.js', ...args]);
  }

  it.each([
    [[], 'stdio'],
    [['stdio'], 'stdio'],
    [['install-plugin'], 'install-plugin'],
    [['install-focus'], 'install-focus'],
    [['--help'], 'help'],
    [['-h'], 'help'],
    [['--version'], 'version'],
    [['-v'], 'version'],
  ])('parses %j as the %s command', (args, command) => {
    expect(p(...args).command).toBe(command);
  });

  it('throws on unknown command', () => {
    expect(() => p('frobnicate')).toThrow(/Unknown command/);
  });
});

describe('tool command parsing', () => {
  function p(...args: string[]) {
    return parseCli(['node', 'index.js', ...args]);
  }

  it('lists tools or selects one tool by exact name', () => {
    expect(p('tools')).toEqual({ command: 'tools' });
    expect(p('tools', 'get_photo_preview')).toEqual({ command: 'tools', name: 'get_photo_preview' });
  });

  it('parses a tool call with object arguments', () => {
    expect(p('call', 'search_photos', '{"rating":5}')).toEqual({
      command: 'call',
      name: 'search_photos',
      args: { rating: 5 },
    });
    expect(p('call', 'list_collections')).toEqual({ command: 'call', name: 'list_collections', args: {} });
  });

  it.each(['null', '[]', '"text"', '1', 'true'])('rejects non-object arguments %s', (args) => {
    expect(() => p('call', 'search_photos', args)).toThrow(/JSON object/);
  });

  it('rejects malformed JSON', () => {
    expect(() => p('call', 'search_photos', '{')).toThrow(/JSON/);
  });

  it('requires a nonempty tool name', () => {
    expect(() => p('call')).toThrow(/tool name/);
    expect(() => p('call', '')).toThrow(/tool name/);
  });

  it('rejects extra arguments to new commands', () => {
    expect(() => p('tools', 'search_photos', 'extra')).toThrow(/Usage/);
    expect(() => p('call', 'search_photos', '{}', 'extra')).toThrow(/Usage/);
  });
});

const PROCESS_SLOWDOWN = process.platform === 'win32' ? 6 : 1;
const CLI_SPAWN_MS = 30_000 * PROCESS_SLOWDOWN;

async function waitUntilTrue(check: () => boolean, timeoutMs = 10_000 * PROCESS_SLOWDOWN): Promise<void> {
  const start = Date.now();
  while (!check()) {
    if (Date.now() - start > timeoutMs) throw new Error('condition not reached');
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
}
const CLI_TEST_MS = CLI_SPAWN_MS + 5_000 * PROCESS_SLOWDOWN;

describe('CLI process', () => {
  let directory: string;
  let build: string;
  let plugin: FakePlugin | undefined;

  beforeAll(async () => {
    directory = fs.mkdtempSync(path.join(os.tmpdir(), 'lr-cli-'));
    build = path.join(directory, 'package', 'dist');
    await promisify(execFile)(
      process.execPath,
      [path.resolve('node_modules/typescript/bin/tsc'), '-p', 'tsconfig.build.json', '--outDir', build],
      { cwd: process.cwd() },
    );
    fs.writeFileSync(path.join(build, 'package.json'), '{"type":"module"}');
    fs.copyFileSync(path.resolve('dist', 'measure-image.wasm'), path.join(build, 'measure-image.wasm'));
    fs.symlinkSync(path.resolve('node_modules'), path.join(directory, 'node_modules'), 'junction');
    const bundle = path.join(directory, 'package', 'LightroomAgent.lrplugin');
    fs.mkdirSync(bundle);
    fs.writeFileSync(path.join(bundle, 'Info.lua'), 'return {}');
    BUILD = expectedIdentity(bundle).build;
    fs.writeFileSync(path.join(bundle, 'Contract.lua'), renderContractLua({ version: VERSION, build: BUILD }));
    fs.writeFileSync(path.join(build, 'plugin-build.json'), JSON.stringify({ build: BUILD }));
  }, 30_000);

  afterEach(async () => {
    await plugin?.stop();
    plugin = undefined;
  });

  afterAll(() => {
    fs.rmSync(directory, { recursive: true, force: true });
  });

  type State = { state: string; testHome: string; preload: string };

  function newState(): State {
    const state = fs.mkdtempSync(path.join(directory, 'state-'));
    const testHome = path.join(state, 'home');
    fs.mkdirSync(testHome);
    const preload = path.join(state, 'home.mjs');
    fs.writeFileSync(preload, `import os from 'node:os'; os.homedir = () => ${JSON.stringify(testHome)};`);
    return { state, testHome, preload };
  }

  function processEnv({ state }: State, env: NodeJS.ProcessEnv): Record<string, string> {
    return Object.fromEntries(
      Object.entries({
        ...Object.fromEntries(Object.entries(process.env).filter(([name]) => !/^LIGHTROOM_AGENT_/i.test(name))),
        APPDATA: path.join(state, 'appdata'),
        LIGHTROOM_AGENT_TOKEN_PATH: path.join(state, 'missing-token'),
        LIGHTROOM_AGENT_REQUEST_PORT: 'invalid',
        LIGHTROOM_AGENT_RESPONSE_PORT: 'invalid',
        LIGHTROOM_AGENT_TOOLSETS: 'core',
        LIGHTROOM_AGENT_READ_ONLY: 'false',
        ...env,
      }).filter((entry): entry is [string, string] => entry[1] !== undefined),
    );
  }

  function checkout(edit: (tree: { dist: string; bundle: string }) => void = () => {}): string {
    const root = fs.mkdtempSync(path.join(directory, 'checkout-'));
    const dist = path.join(root, 'server', 'dist');
    fs.cpSync(build, dist, { recursive: true, verbatimSymlinks: true });
    const bundle = path.join(root, 'plugin', 'LightroomAgent.lrplugin');
    fs.cpSync(path.join(directory, 'package', 'LightroomAgent.lrplugin'), bundle, { recursive: true });
    edit({ dist, bundle });
    return dist;
  }

  const STALE_LUA = ({ bundle }: { bundle: string }) =>
    fs.writeFileSync(path.join(bundle, 'Handler.lua'), 'return 2\n');
  const LOADED_ELSEWHERE = (loaded: string, action: string) =>
    `Lightroom has loaded a different plug-in build (loaded: ${loaded}; this server's: version ${VERSION}, build ${BUILD}). ${action}`;
  const INSTALL_ACTION =
    "Quit the lightroom-agent clients, run this build's install-plugin, check its result, restart Lightroom, then start the clients again.";
  const RESTART_ACTION = "This server's build is the installed one: restart Lightroom to load it.";
  const REBUILD =
    "This server's build does not match its plug-in folder; rebuild it (npm --prefix server run build in the " +
    'checkout), then restart your client.';

  const clients: Client[] = [];
  afterEach(async () => {
    while (clients.length > 0) await clients.pop()!.close();
  });

  type Stdio = {
    client: Client;
    pid: number | null;
    call: (name: string) => Promise<ToolResponse>;
    stderr: () => string;
  };

  async function stdio(
    dist: string,
    home: State,
    env: NodeJS.ProcessEnv,
    preloads: string[] = [],
    era: 'legacy' | 'modern' = 'legacy',
  ): Promise<Stdio> {
    const client = new Client(
      { name: 'cli-test', version: '1.0.0' },
      era === 'modern' ? { versionNegotiation: { mode: { pin: '2026-07-28' } } } : {},
    );
    const transport = new StdioClientTransport({
      command: process.execPath,
      args: [
        ...[home.preload, ...preloads].flatMap((file) => ['--import', pathToFileURL(file).href]),
        path.join(dist, 'index.js'),
      ],
      env: processEnv(home, env),
      stderr: 'pipe',
    });
    let stderr = '';
    transport.stderr?.on('data', (chunk: Buffer) => {
      stderr += chunk.toString();
    });
    clients.push(client);
    await client.connect(transport);
    return {
      client,
      pid: transport.pid,
      call: async (name) => (await client.callTool({ name, arguments: {} })) as ToolResponse,
      stderr: () => stderr,
    };
  }

  function modulesDir(home: State): string {
    if (process.platform === 'win32') return path.join(home.state, 'appdata', 'Adobe', 'Lightroom', 'Modules');
    return path.join(home.testHome, 'Library', 'Application Support', 'Adobe', 'Lightroom', 'Modules');
  }

  function installedBuild(home: State): string | undefined {
    return /\n    BUILD = "([^"]+)",\n/.exec(
      fs.readFileSync(path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua'), 'utf8'),
    )?.[1];
  }

  function rebuilt({ dist, bundle }: { dist: string; bundle: string }): string {
    fs.writeFileSync(path.join(bundle, 'Extra.lua'), "return 'another build'\n");
    const identity = expectedIdentity(bundle);
    fs.writeFileSync(path.join(bundle, 'Contract.lua'), renderContractLua(identity));
    fs.writeFileSync(path.join(dist, 'plugin-build.json'), JSON.stringify({ build: identity.build }));
    return identity.build;
  }

  function installOld(home: State, version = '0.0.1'): string {
    const installed = path.join(modulesDir(home), 'LightroomAgent.lrplugin');
    fs.cpSync(path.join(directory, 'package', 'LightroomAgent.lrplugin'), installed, { recursive: true });
    const contract = path.join(installed, 'Contract.lua');
    fs.writeFileSync(
      contract,
      fs
        .readFileSync(contract, 'utf8')
        .replace(/BUILD = "[^"]+"/, 'BUILD = "0000000000000000"')
        .replace(/VERSION = "[^"]+"/, `VERSION = "${version}"`),
    );
    return fs.readFileSync(contract, 'utf8');
  }

  function pairedAt(version: string): { dist: string; bundle: string; build: string } {
    let tree = { dist: '', bundle: '' };
    checkout((created) => {
      tree = created;
    });
    const compiled = path.join(tree.dist, 'version.js');
    fs.writeFileSync(
      compiled,
      fs.readFileSync(compiled, 'utf8').replace(/VERSION = "[^"]+"/, `VERSION = "${version}"`),
    );
    const rendering = execFileSync(
      process.execPath,
      [
        '--input-type=module',
        '-e',
        [
          `const { expectedIdentity, renderContractLua } = await import(${JSON.stringify(pathToFileURL(path.join(tree.dist, 'bridge', 'contract-lua.js')).href)});`,
          `const identity = expectedIdentity(${JSON.stringify(tree.bundle)});`,
          'process.stdout.write(JSON.stringify({ build: identity.build, contract: renderContractLua(identity) }));',
        ].join('\n'),
      ],
      { encoding: 'utf8' },
    );
    const { build, contract } = JSON.parse(rendering) as { build: string; contract: string };
    fs.writeFileSync(path.join(tree.bundle, 'Contract.lua'), contract);
    fs.writeFileSync(path.join(tree.dist, 'plugin-build.json'), JSON.stringify({ build }));
    return { ...tree, build };
  }

  const NEWER = (installed: string) =>
    `Lightroom's installed plug-in is version ${installed}, newer than this server's version ${VERSION}, ` +
    'so this server leaves it alone and does not connect to Lightroom. Update lightroom-agent in this client, ' +
    'or remove an outdated server entry, then restart the client.';
  const UNORDERED = (installed: string) =>
    `Lightroom's installed plug-in is another build (installed: ${installed}; ` +
    `this server's: version ${VERSION}, build ${BUILD}), so this server leaves it alone and does not connect to Lightroom. ` +
    "To use this server's build, quit the lightroom-agent clients, run this build's install-plugin, restart Lightroom, then start the clients again.";

  function preload(home: State, name: string, body: string): string {
    const file = path.join(home.state, `${name}.mjs`);
    fs.writeFileSync(file, `import fs from 'node:fs';\n${body}\n`);
    return file;
  }

  const answering = (action: string) =>
    action === 'ping' ? { pong: true, version: VERSION, build: BUILD } : { collections: [] };
  const isDone = (response: ToolResponse) => !response.isError;

  async function closeClient(client: Client): Promise<void> {
    clients.splice(clients.indexOf(client), 1);
    await client.close();
  }

  async function run(
    args: string[],
    env: NodeJS.ProcessEnv = {},
    interruption?: { ready: Promise<void>; signal: NodeJS.Signals },
    options: { dist?: string; home?: State } = {},
  ) {
    const home = options.home ?? newState();
    const { state, testHome, preload } = home;
    const result = await new Promise<{ code: number; stdout: string; stderr: string }>((resolve, reject) => {
      const child = execFile(
        process.execPath,
        ['--import', pathToFileURL(preload).href, path.join(options.dist ?? build, 'index.js'), ...args],
        {
          env: processEnv(home, env),
          timeout: CLI_SPAWN_MS,
          maxBuffer: 16 * 1024 * 1024,
        },
        (error, stdout, stderr) => {
          if (error && typeof error.code !== 'number') {
            reject(error);
            return;
          }
          resolve({ code: typeof error?.code === 'number' ? error.code : 0, stdout, stderr });
        },
      );
      if (interruption) void interruption.ready.then(() => child.kill(interruption.signal));
    });
    const ports = [env.LIGHTROOM_AGENT_REQUEST_PORT, env.LIGHTROOM_AGENT_RESPONSE_PORT].map(Number);
    if (interruption && ports.every(Number.isInteger))
      fs.rmSync(brokerPath(ports[0], ports[1], path.join(testHome, '.config', 'lightroom-agent')), { force: true });
    if (options.home === undefined) {
      expect(fs.existsSync(path.join(testHome, 'Library'))).toBe(false);
      expect(fs.existsSync(path.join(state, 'appdata'))).toBe(false);
    }
    return { ...result, testHome };
  }

  async function startPlugin(handler: FakePluginOptions['handler']) {
    const tokenPath = path.join(directory, 'token');
    const token = 'cli-process-test-token';
    fs.writeFileSync(tokenPath, token);
    plugin = new FakePlugin({ token, handler, sendWaitMs: 100 });
    await plugin.start();
    return {
      LIGHTROOM_AGENT_REQUEST_PORT: String(plugin.requestPort),
      LIGHTROOM_AGENT_RESPONSE_PORT: String(plugin.responsePort),
      LIGHTROOM_AGENT_TOKEN_PATH: tokenPath,
    };
  }

  it(
    'discovers schemas without ports, credentials, locks or plugin installation',
    async () => {
      const result = await run(['tools']);
      expect(result.code).toBe(0);
      expect(result.stderr).toBe('');
      expect(JSON.parse(result.stdout)).toEqual(listToolsHandler(new Set(['core']), false));
      expect(fs.readdirSync(result.testHome)).toEqual([]);
    },
    CLI_TEST_MS,
  );

  it(
    'discovers one enabled tool',
    async () => {
      const result = await run(['tools', 'set_develop_settings'], { LIGHTROOM_AGENT_TOOLSETS: 'all' });
      expect(result.code).toBe(0);
      expect(JSON.parse(result.stdout)).toEqual(
        listToolsHandler(new Set(['core', 'develop', 'masks']), false).tools.find(
          (tool) => tool.name === 'set_develop_settings',
        ),
      );
    },
    CLI_TEST_MS,
  );

  it(
    'refuses discovery of a tool its toolset does not enable',
    async () => {
      const disabled = await run(['tools', 'set_develop_settings']);
      expect(disabled.code).toBe(1);
      expect(disabled.stdout).toBe('');
      expect(disabled.stderr).toContain('not available');
    },
    CLI_TEST_MS,
  );

  it(
    'uses the same read-only discovery policy as MCP',
    async () => {
      const result = await run(['tools'], { LIGHTROOM_AGENT_TOOLSETS: 'all', LIGHTROOM_AGENT_READ_ONLY: 'true' });
      expect(result.code).toBe(0);
      expect(JSON.parse(result.stdout)).toEqual(listToolsHandler(new Set(['core', 'develop', 'masks']), true));
    },
    CLI_TEST_MS,
  );

  const SUPPORTED_SETTINGS =
    'LIGHTROOM_AGENT_REQUEST_PORT, LIGHTROOM_AGENT_RESPONSE_PORT, LIGHTROOM_AGENT_TOOLSETS, ' +
    'LIGHTROOM_AGENT_READ_ONLY, LIGHTROOM_AGENT_SERVE_SKILL, LIGHTROOM_AGENT_TOKEN_PATH';
  const UNSUPPORTED_NOTICE =
    'lightroom-agent does not read LIGHTROOM_AGENT_READONLY, LIGHTROOM_AGENT_TOOLSET; ' +
    `the settings it reads are ${SUPPORTED_SETTINGS}`;

  it(
    'unsupported_settings_reported_at_start: the CLI names each unknown setting and the supported ones, and runs on',
    async () => {
      const result = await run(['tools'], { LIGHTROOM_AGENT_TOOLSET: 'all', LIGHTROOM_AGENT_READONLY: 'secret' });
      expect(result.code).toBe(0);
      expect(JSON.parse(result.stdout)).toEqual(listToolsHandler(new Set(['core']), false));
      expect(result.stderr.trim()).toBe(UNSUPPORTED_NOTICE);
      expect(result.stderr).not.toContain('secret');
    },
    CLI_TEST_MS,
  );

  it(
    'unsupported_settings_reported_at_start: the MCP server names them on stderr and keeps serving',
    async () => {
      const env = await startPlugin((action) =>
        action === 'ping' ? { pong: true, version: VERSION, build: BUILD } : { collections: [] },
      );
      const server = await stdio(build, newState(), {
        ...env,
        LIGHTROOM_AGENT_TOOLSET: 'all',
        LIGHTROOM_AGENT_READONLY: 'secret',
      });
      expect((await server.client.listTools()).tools.length).toBeGreaterThan(0);
      expect(server.stderr()).toContain(UNSUPPORTED_NOTICE);
      expect(server.stderr()).not.toContain('secret');
    },
    CLI_TEST_MS,
  );

  it(
    'connects the plug-in on the first request of a 2026-07-28 client, before any tool call, and serves the skill',
    async () => {
      const env = await startPlugin(answering);
      const server = await stdio(build, newState(), env, [], 'modern');
      await server.client.listTools();
      await waitUntilTrue(() => plugin!.events.some((event) => event.kind === 'request_connected'));
      expect(new SkillsClient(server.client).supported).toBe(true);
      expect(isDone(await server.call('list_collections'))).toBe(true);
    },
    CLI_TEST_MS,
  );

  it(
    'refuses an invalid LIGHTROOM_AGENT_SERVE_SKILL before serving',
    async () => {
      const result = await run(['tools'], { LIGHTROOM_AGENT_SERVE_SKILL: 'no' });
      expect(result.code).toBe(1);
      expect(result.stderr).toContain('LIGHTROOM_AGENT_SERVE_SKILL has invalid value "no"');
    },
    CLI_TEST_MS,
  );

  it(
    'reports nothing at start when every setting is supported',
    async () => {
      const result = await run(['tools']);
      expect(result.stderr).not.toContain('does not read');
    },
    CLI_TEST_MS,
  );

  it(
    'reports invalid call syntax with exit 2 before connection',
    async () => {
      const result = await run(['call', 'search_photos', '[]']);
      expect(result.code).toBe(2);
      expect(result.stdout).toBe('');
      expect(result.stderr).toContain('JSON object');
    },
    CLI_TEST_MS,
  );

  const outcomeOf = (response: ToolResponse) => (JSON.parse(response.content[0].text) as { outcome: string }).outcome;

  function referenceImage(): string {
    const image = path.join(fs.mkdtempSync(path.join(directory, 'reference-')), 'reference.png');
    fs.writeFileSync(
      image,
      png(8, 8, () => [10, 200, 30]),
    );
    return image;
  }

  it(
    'measures a local image with no Lightroom, no ports and no pairing, taking no lock',
    async () => {
      const result = await run(['call', 'measure_image', JSON.stringify({ path: referenceImage() })], {}, undefined, {
        dist: checkout(STALE_LUA),
      });

      expect({ code: result.code, stderr: result.stderr }).toEqual({ code: 0, stderr: '' });
      expect(outcomeOf(JSON.parse(result.stdout) as ToolResponse)).toBe('done');
      expect(fs.readdirSync(result.testHome)).toEqual([]);
    },
    CLI_TEST_MS,
  );

  it(
    'measures a local image over stdio from a server unpaired from its plug-in, refusing the Lightroom tools',
    async () => {
      const server = await stdio(checkout(STALE_LUA), newState(), {
        LIGHTROOM_AGENT_REQUEST_PORT: '58993',
        LIGHTROOM_AGENT_RESPONSE_PORT: '58994',
      });

      const measured = (await server.client.callTool({
        name: 'measure_image',
        arguments: { path: referenceImage() },
      })) as ToolResponse;
      const listed = await server.call('list_collections');

      expect(outcomeOf(measured)).toBe('done');
      expect(listed.content[0].text).toContain('rebuild it');
    },
    CLI_TEST_MS,
  );

  it(
    'returns the complete preview response and exits after releasing its connection',
    async () => {
      const pixels = Buffer.alloc(240 * 180 * 4);
      for (let i = 0; i < pixels.length; i++) pixels[i] = (i * 7919) % 251;
      const image = (await jpegOfPixels({ width: 240, height: 180, data: pixels })).toString('base64');
      expect(image.length).toBeGreaterThan(80_000);
      const called: string[] = [];
      const env = await startPlugin((action, params) => {
        called.push(action);
        if (action === 'ping') return { pong: true, version: VERSION, build: BUILD };
        expect(params).toEqual({ photo_ids: ['914'], size: 864 });
        return { photo_id: 914, image: { data: image, mime_type: 'image/jpeg' } };
      });
      const { code, stdout, stderr, testHome } = await run(['call', 'get_photo_preview', '{"photo_ids":["914"]}'], env);
      const seen = { code, stderr };
      expect(seen).toEqual({ ...seen, code: 0 });
      expect(JSON.parse(stdout)).toEqual({
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              outcome: 'done',
              data: {
                photo_id: '914',
                requested_size: 864,
                width: 240,
                height: 180,
                bytes: Buffer.from(image, 'base64').length,
                scaled_by_server: false,
              },
            }),
          },
          { type: 'image', data: image, mimeType: 'image/jpeg' },
        ],
      });
      expect(called).toContain('render_preview');
      const configDir = path.join(testHome, '.config', 'lightroom-agent');
      expect(fs.readdirSync(configDir)).toEqual([]);
      expect(
        fs.existsSync(
          brokerPath(Number(env.LIGHTROOM_AGENT_REQUEST_PORT), Number(env.LIGHTROOM_AGENT_RESPONSE_PORT), configDir),
        ),
      ).toBe(false);
    },
    CLI_TEST_MS,
  );

  it(
    'refuses a call, sending nothing, while the plug-in is of another version',
    async () => {
      const called: string[] = [];
      const env = await startPlugin((action) => {
        called.push(action);
        return { pong: true, version: '0.0.1' };
      });
      const result = await run(['call', 'list_collections'], env);
      expect(result.code).toBe(1);
      expect(JSON.parse(result.stdout)).toEqual({
        isError: true,
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              outcome: 'failed',
              error: LOADED_ELSEWHERE('version 0.0.1, build unknown', INSTALL_ACTION),
            }),
          },
        ],
      });
      expect(called).not.toContain('list_collections');
    },
    CLI_TEST_MS,
  );

  it(
    "refuses a stdio leader's calls with the same repair text when its own install failed",
    async () => {
      const called: string[] = [];
      const env = await startPlugin((action) => {
        called.push(action);
        return { pong: true, version: VERSION, build: '0000000000000000' };
      });
      const home = newState();
      fs.mkdirSync(path.join(modulesDir(home), 'LightroomMCP.lrplugin'), { recursive: true });
      fs.writeFileSync(path.join(modulesDir(home), 'LightroomMCP.lrplugin', 'Info.lua'), 'return {}');
      const leader = await stdio(checkout(), home, env);

      expect(await leader.call('list_collections')).toEqual({
        isError: true,
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              outcome: 'failed',
              error: LOADED_ELSEWHERE(`version ${VERSION}, build 0000000000000000`, INSTALL_ACTION),
            }),
          },
        ],
      });
      expect(leader.stderr()).toContain('binds the same ports');
      expect(called).not.toContain('list_collections');
    },
    CLI_TEST_MS,
  );

  it(
    'names the action the installed copy calls for while Lightroom has loaded another build, to a leader and its ' +
      'follower alike, and serves again once Lightroom loads the paired build',
    async () => {
      const called: string[] = [];
      let loaded = { version: VERSION, build: '0000000000000000' };
      const env = await startPlugin((action) => {
        called.push(action === 'ping' ? `ping ${loaded.build}` : action);
        return action === 'ping' ? { pong: true, ...loaded } : { collections: [] };
      });
      const home = newState();
      const leader = await stdio(checkout(), home, env);
      const refusal = (text: string) => ({
        isError: true,
        content: [{ type: 'text', text: JSON.stringify({ outcome: 'failed', error: text }) }],
      });
      const reloaded = async (build: string) => {
        const pings = () => called.filter((entry) => entry === `ping ${build}`).length;
        const before = pings();
        loaded = { version: VERSION, build };
        await plugin!.triggerRebind();
        await waitUntilTrue(() => pings() > before);
      };

      const sameBuild = refusal(LOADED_ELSEWHERE(`version ${VERSION}, build 0000000000000000`, RESTART_ACTION));
      expect(await leader.call('list_collections')).toEqual(sameBuild);
      expect(installedBuild(home)).toBe(BUILD);
      const follower = await stdio(checkout(), home, env);
      expect(await follower.call('list_collections')).toEqual(sameBuild);

      fs.writeFileSync(
        path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua'),
        renderContractLua({ version: VERSION, build: '2222222222222222' }),
      );
      await reloaded('2222222222222222');
      const unordered = refusal(
        LOADED_ELSEWHERE(
          `version ${VERSION}, build 2222222222222222`,
          `The installed plug-in is another build of version ${VERSION} (build 2222222222222222). ` +
            "To use this server's build, quit the lightroom-agent clients, run this build's install-plugin, restart Lightroom, then start the clients again.",
        ),
      );
      expect(await leader.call('list_collections')).toEqual(unordered);
      expect(await follower.call('list_collections')).toEqual(unordered);
      expect(called).not.toContain('list_collections');

      await reloaded(BUILD);
      expect(isDone(await leader.call('list_collections'))).toBe(true);
      expect(called.filter((entry) => entry === 'list_collections')).toHaveLength(1);
    },
    CLI_TEST_MS,
  );

  it(
    'waits for the plug-in again when the connection it was probing drops before answering, and sends the call once',
    async () => {
      const called: string[] = [];
      let firstPingArrived!: () => void;
      const firstPing = new Promise<void>((resolve) => {
        firstPingArrived = resolve;
      });
      const env = await startPlugin((action) => {
        called.push(action);
        if (action !== 'ping') return { collections: [] };
        if (called.filter((name) => name === 'ping').length === 1) {
          firstPingArrived();
          return new Promise(() => {});
        }
        return { pong: true, version: VERSION, build: BUILD };
      });
      const leader = await stdio(build, newState(), env);
      await firstPing;

      const call = leader.client.request({
        method: 'tools/call',
        params: { name: 'list_collections', arguments: {} },
      });
      await leader.client.request({ method: 'tools/list' });
      await plugin!.triggerRebind();

      const result = (await call) as ToolResponse;
      expect(JSON.parse(result.content[0].text)).toEqual({ outcome: 'done', data: { collections: [] } });
      expect(called.filter((name) => name === 'list_collections')).toEqual(['list_collections']);
      expect(leader.stderr()).toContain('[response] disconnected');
    },
    CLI_TEST_MS,
  );

  it(
    'returns the backend error as JSON with a failing exit status',
    async () => {
      const env = await startPlugin((action) => {
        if (action === 'ping') return { pong: true, version: VERSION, build: BUILD };
        throw new Error('Missing catalog fixture');
      });
      const result = await run(['call', 'list_collections'], env);
      expect(result.code).toBe(1);
      expect(JSON.parse(result.stdout)).toEqual({
        isError: true,
        content: [{ type: 'text', text: '{"outcome":"failed","error":"Missing catalog fixture"}' }],
      });
    },
    CLI_TEST_MS,
  );

  it.each([
    ['read-only', 'set_rating_and_flag', '{"photo_ids":["914"],"rating":5}', { LIGHTROOM_AGENT_READ_ONLY: 'true' }],
    ['toolset', 'set_develop_settings', '{"photo_ids":["914"],"settings":{"Exposure2012":1}}', {}],
  ])(
    'refuses %s writes before starting the bridge',
    async (_label, name, args, settings) => {
      const env = await startPlugin(() => {
        throw new Error('Must not reach plugin');
      });
      const result = await run(['call', name as string, args as string], {
        ...env,
        ...(settings as NodeJS.ProcessEnv),
      });
      expect(result.code).toBe(1);
      expect(JSON.parse(result.stdout)).toMatchObject({ isError: true });
      expect(plugin?.events.some((event) => event.kind === 'request_connected')).toBe(false);
      expect(fs.readdirSync(result.testHome)).toEqual([]);
    },
    CLI_TEST_MS,
  );

  it(
    'refuses background work in a one-shot CLI before enqueueing an export',
    async () => {
      const actions: string[] = [];
      const env = await startPlugin((action) => {
        actions.push(action);
        return answering(action);
      });
      const result = await run(
        ['call', 'export_photos', '{"photo_ids":[1],"destination":"/out","background":true}'],
        env,
      );
      expect(result.code).toBe(1);
      expect(result.stdout).toContain('background requires a long-lived MCP server');
      expect(actions).not.toContain('write_exports');
    },
    CLI_TEST_MS,
  );

  it(
    'refuses an unpublished tool before starting the bridge',
    async () => {
      const env = await startPlugin(() => ({ success: true }));
      const result = await run(['call', 'not_a_tool', '{}'], { ...env, LIGHTROOM_AGENT_TOOLSETS: 'all' });
      expect(result.code).toBe(1);
      expect(JSON.parse(result.stdout)).toEqual({
        isError: true,
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              outcome: 'failed',
              error: 'Unknown tool "not_a_tool". Only listed tools can be called.',
            }),
          },
        ],
      });
      expect(plugin?.events.some((event) => event.kind === 'request_connected')).toBe(false);
      expect(fs.readdirSync(result.testHome)).toEqual([]);
    },
    CLI_TEST_MS,
  );

  const signalTest = process.platform === 'win32' ? it.skip : it;
  signalTest.each([
    ['SIGINT', 130],
    ['SIGTERM', 143],
  ] as const)(
    'does not report success when %s interrupts an in-flight call',
    async (signal, expectedCode) => {
      let entered: () => void = () => {};
      const ready = new Promise<void>((resolve) => {
        entered = resolve;
      });
      let finish: () => void = () => {};
      const pending = new Promise<void>((resolve) => {
        finish = resolve;
      });
      const env = await startPlugin(async (action) => {
        if (action === 'ping') return { pong: true, version: VERSION, build: BUILD };
        entered();
        await pending;
        return { success: true };
      });
      try {
        const { code, stdout, stderr } = await run(['call', 'list_collections'], env, { ready, signal });
        const seen = { code, stdout, stderr };
        expect(seen).toEqual({ ...seen, code: expectedCode, stdout: '' });
      } finally {
        finish();
      }
    },
    CLI_TEST_MS,
  );

  it(
    'answers version and tools from a build whose plug-in folder does not match it',
    async () => {
      const dist = checkout(STALE_LUA);

      expect((await run(['--version'], {}, undefined, { dist })).stdout).toBe(`${VERSION}\n`);
      const tools = await run(['tools'], {}, undefined, { dist });
      expect(tools.code).toBe(0);
      expect(JSON.parse(tools.stdout)).toEqual(listToolsHandler(new Set(['core']), false));
    },
    CLI_TEST_MS,
  );

  it(
    'refuses install-plugin from a build whose plug-in folder does not match it, installing nothing',
    async () => {
      const result = await run(['install-plugin'], {}, undefined, { dist: checkout(STALE_LUA) });

      expect(result.code).toBe(1);
      expect(result.stderr).toContain(REBUILD);
    },
    CLI_TEST_MS,
  );

  it(
    'answers every call of a server unpaired from its plug-in folder with its reason, taking no lock, ' +
      'and a paired server started afterwards leads',
    async () => {
      const env = await startPlugin((action) =>
        action === 'ping' ? { pong: true, version: VERSION, build: BUILD } : { collections: [] },
      );
      const home = newState();
      const unpaired = await stdio(checkout(STALE_LUA), home, env);

      const refused = await unpaired.call('list_collections');

      expect(refused).toEqual({
        isError: true,
        content: [{ type: 'text', text: JSON.stringify({ outcome: 'failed', error: REBUILD }) }],
      });
      expect(plugin?.events.some((event) => event.kind === 'request_connected')).toBe(false);
      expect(fs.existsSync(path.join(home.testHome, '.config', 'lightroom-agent'))).toBe(false);
      const paired = await run(['call', 'list_collections'], env, undefined, { dist: checkout(), home });
      expect(paired.code).toBe(0);
      expect(JSON.parse(paired.stdout)).toMatchObject({
        content: [{ text: expect.stringContaining('"outcome":"done"') as unknown }],
      });
    },
    CLI_TEST_MS,
  );

  it(
    'stops electing, with its reason, a follower whose plug-in folder changed before its promotion; ' +
      'a paired server then leads',
    async () => {
      const env = await startPlugin((action) =>
        action === 'ping' ? { pong: true, version: VERSION, build: BUILD } : { collections: [] },
      );
      const home = newState();
      const leader = await stdio(checkout(), home, env);
      expect(JSON.stringify(await leader.call('list_collections'))).toContain('done');
      let followerTree: { dist: string; bundle: string } | undefined;
      const follower = await stdio(
        checkout((tree) => {
          followerTree = tree;
        }),
        home,
        env,
      );
      expect(JSON.stringify(await follower.call('list_collections'))).toContain('done');
      STALE_LUA(followerTree!);
      const connections = () => plugin!.events.filter((event) => event.kind === 'request_connected').length;
      expect(connections()).toBe(1);

      await closeClient(leader.client);
      await waitUntilTrue(() => follower.stderr().includes('[bridge] not taking the plugin connection'));

      expect(await follower.call('list_collections')).toEqual({
        isError: true,
        content: [{ type: 'text', text: JSON.stringify({ outcome: 'failed', error: REBUILD }) }],
      });
      expect(connections()).toBe(1);
      const next = await run(['call', 'list_collections'], env, undefined, { dist: checkout(), home });
      expect(next.code).toBe(0);
      expect(connections()).toBe(2);
    },
    CLI_TEST_MS,
  );

  it(
    'keeps a build paired after a compiled change outside the contract, as another server build, and refuses ' +
      'one whose compiled contract no longer matches its plug-in folder',
    async () => {
      const env = await startPlugin((action) =>
        action === 'ping' ? { pong: true, version: VERSION, build: BUILD } : { collections: [] },
      );
      const original = serverIdentity(build, BUILD);
      const touched = checkout(({ dist }) => fs.appendFileSync(path.join(dist, 'cli', 'cli.js'), '\n'));
      expect(serverIdentity(touched, BUILD).build).not.toBe(original.build);
      expect((await run(['call', 'list_collections'], env, undefined, { dist: touched })).code).toBe(0);

      const contract = checkout(({ dist }) => {
        const file = path.join(dist, 'tools', 'contracts', 'shared.js');
        fs.writeFileSync(
          file,
          fs.readFileSync(file, 'utf8').replace(/DEFAULT_PAGE_LIMIT = \d+/, 'DEFAULT_PAGE_LIMIT = 7'),
        );
      });
      const refused = await run(['call', 'list_collections'], env, undefined, { dist: contract });
      expect(refused.code).toBe(1);
      expect(JSON.parse(refused.stdout)).toEqual({
        isError: true,
        content: [{ type: 'text', text: JSON.stringify({ outcome: 'failed', error: REBUILD }) }],
      });
    },
    CLI_TEST_MS,
  );

  it(
    'installs nothing from a follower, even while the installed bundle differs from its build',
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const leader = await stdio(checkout(), home, env);
      expect(isDone(await leader.call('list_collections'))).toBe(true);
      const contract = path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua');
      fs.writeFileSync(
        contract,
        fs.readFileSync(contract, 'utf8').replace(/BUILD = "[^"]+"/, 'BUILD = "0000000000000000"'),
      );

      const follower = await stdio(checkout(), home, env);
      expect(isDone(await follower.call('list_collections'))).toBe(true);

      expect(installedBuild(home)).toBe('0000000000000000');
    },
    CLI_TEST_MS,
  );

  it(
    "leaves the leader's installed bundle and plug-in connection alone when a server of another build starts",
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const leader = await stdio(checkout(), home, env);
      expect(isDone(await leader.call('list_collections'))).toBe(true);

      const other = await stdio(checkout(rebuilt), home, env);

      expect(isDone(await other.call('list_collections'))).toBe(false);
      expect(installedBuild(home)).toBe(BUILD);
      expect(plugin!.events.filter((event) => event.kind === 'request_connected')).toHaveLength(1);
    },
    CLI_TEST_MS,
  );

  it(
    'leaves a newer installed plug-in alone and stops electing, with its reason; a server of that version then leads',
    async () => {
      const newer = pairedAt('9.0.0');
      const env = await startPlugin((action) =>
        action === 'ping' ? { pong: true, version: '9.0.0', build: newer.build } : { collections: [] },
      );
      const home = newState();
      const installed = path.join(modulesDir(home), 'LightroomAgent.lrplugin');
      fs.cpSync(newer.bundle, installed, { recursive: true });
      const contract = fs.readFileSync(path.join(installed, 'Contract.lua'), 'utf8');
      const lock = path.join(
        home.testHome,
        '.config',
        'lightroom-agent',
        `bridge-${env.LIGHTROOM_AGENT_REQUEST_PORT}-${env.LIGHTROOM_AGENT_RESPONSE_PORT}.lock`,
      );
      const connections = () => plugin!.events.filter((event) => event.kind === 'request_connected').length;
      const older = await stdio(checkout(), home, env);

      expect(await older.call('list_collections')).toEqual({
        isError: true,
        content: [{ type: 'text', text: JSON.stringify({ outcome: 'failed', error: NEWER('9.0.0') }) }],
      });
      expect(older.stderr()).toContain('[bridge] not taking the plugin connection');
      expect(fs.readFileSync(path.join(installed, 'Contract.lua'), 'utf8')).toBe(contract);
      expect(fs.existsSync(lock)).toBe(false);
      expect(connections()).toBe(0);

      const matching = await stdio(newer.dist, home, env);
      expect(isDone(await matching.call('list_collections'))).toBe(true);
      expect(connections()).toBe(1);
      expect(fs.readFileSync(path.join(installed, 'Contract.lua'), 'utf8')).toBe(contract);
    },
    CLI_TEST_MS,
  );

  it.each([
    [
      'another build of the same version',
      (home: State) => installOld(home, VERSION),
      `version ${VERSION}, build 0000000000000000`,
    ],
    [
      'an unreadable version and another build',
      (home: State) => {
        installOld(home);
        const contract = path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua');
        fs.writeFileSync(contract, fs.readFileSync(contract, 'utf8').replace(/\n *VERSION = "[^"]+",/, ''));
        return fs.readFileSync(contract, 'utf8');
      },
      'version unknown, build 0000000000000000',
    ],
  ] as const)(
    'leaves an installed plug-in of %s alone and does not lead, naming both builds',
    async (_what, install, named) => {
      const env = await startPlugin(answering);
      const home = newState();
      const contract = install(home);
      const leader = await stdio(checkout(), home, env);

      expect(await leader.call('list_collections')).toEqual({
        isError: true,
        content: [{ type: 'text', text: JSON.stringify({ outcome: 'failed', error: UNORDERED(named) }) }],
      });
      expect(fs.readFileSync(path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua'), 'utf8')).toBe(
        contract,
      );
      expect(plugin!.events.some((event) => event.kind === 'request_connected')).toBe(false);
    },
    CLI_TEST_MS,
  );

  it(
    'leads without installing when reading the plug-in folders fails',
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const old = installOld(home);
      const modules = modulesDir(home);
      const failing = preload(
        home,
        'fail-modules-read',
        `const read = fs.readdirSync;
fs.readdirSync = (dir, ...rest) => { if (String(dir) === ${JSON.stringify(modules)}) throw Object.assign(new Error('EACCES: permission denied'), { code: 'EACCES' }); return read(dir, ...rest); };`,
      );

      const leader = await stdio(checkout(), home, env, [failing]);

      expect(isDone(await leader.call('list_collections'))).toBe(true);
      expect(fs.readFileSync(path.join(modules, 'LightroomAgent.lrplugin', 'Contract.lua'), 'utf8')).toBe(old);
      expect(leader.stderr()).toContain('[install-plugin] failed: EACCES');
      expect(leader.stderr()).not.toContain('failed to start as owner');
      expect(plugin!.events.filter((event) => event.kind === 'request_connected')).toHaveLength(1);
    },
    CLI_TEST_MS,
  );

  it.each([
    ['together', undefined],
    ['with A first', 'A'],
    ['with B first', 'B'],
  ] as const)(
    "publishes the elected server's build when servers of two builds start %s",
    async (_order, first) => {
      const home = newState();
      const env = await startPlugin((action) => {
        if (action !== 'ping') return { collections: [] };
        try {
          return { pong: true, version: VERSION, build: installedBuild(home) };
        } catch {
          return { pong: true, version: VERSION };
        }
      });
      const builds = { A: BUILD, B: '' };
      const dists = {
        A: checkout(),
        B: checkout((tree) => {
          builds.B = rebuilt(tree);
        }),
      };
      const lock = path.join(
        home.testHome,
        '.config',
        'lightroom-agent',
        `bridge-${env.LIGHTROOM_AGENT_REQUEST_PORT}-${env.LIGHTROOM_AGENT_RESPONSE_PORT}.lock`,
      );
      const holderPid = () => {
        try {
          return Number(fs.readFileSync(lock, 'utf8').trim());
        } catch {
          return null;
        }
      };
      const start = async (name: 'A' | 'B') => [name, await stdio(dists[name], home, env)] as const;
      let servers: Map<'A' | 'B', Stdio>;
      if (first === undefined) {
        servers = new Map(await Promise.all([start('A'), start('B')]));
      } else {
        const leader = await start(first);
        await waitUntilTrue(() => holderPid() === leader[1].pid);
        servers = new Map([leader, await start(first === 'A' ? 'B' : 'A')]);
      }
      const done = new Map<string, boolean>();
      for (const [name, server] of servers) done.set(name, isDone(await server.call('list_collections')));

      const [winner] = [...servers].find(([, server]) => server.pid === holderPid()) ?? [];
      expect(winner).toBeDefined();
      if (first !== undefined) expect(winner).toBe(first);
      expect(installedBuild(home)).toBe(builds[winner!]);
      expect([...done].filter(([, ok]) => ok).map(([name]) => name)).toEqual([winner]);
      expect(plugin!.events.filter((event) => event.kind === 'request_connected')).toHaveLength(1);
    },
    CLI_TEST_MS,
  );

  it(
    'restores the bundle a leader killed mid-swap had moved aside, then installs its own',
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const old = installOld(home);
      const installed = path.join(modulesDir(home), 'LightroomAgent.lrplugin');
      const killer = preload(
        home,
        'kill-after-aside',
        `const rename = fs.renameSync;
fs.renameSync = (from, to) => { rename(from, to); if (String(to).includes('.replaced-')) process.reallyExit(9); };`,
      );
      const aside = () =>
        fs
          .readdirSync(modulesDir(home))
          .filter((entry) => entry.startsWith('LightroomAgent.lrplugin.replaced-'))
          .map((entry) => path.join(modulesDir(home), entry));

      await stdio(checkout(), home, env, [killer]).catch(() => undefined);
      await waitUntilTrue(() => aside().length === 1 && !fs.existsSync(installed));
      expect(fs.readFileSync(path.join(aside()[0], 'Contract.lua'), 'utf8')).toBe(old);

      const next = await stdio(checkout(), home, env);
      expect(isDone(await next.call('list_collections'))).toBe(true);
      expect(installedBuild(home)).toBe(BUILD);
      expect(fs.readdirSync(modulesDir(home))).toEqual(['LightroomAgent.lrplugin']);
    },
    CLI_TEST_MS,
  );

  it(
    'keeps the installed bundle whole and still leads when moving the copy into place fails',
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const old = installOld(home);
      const failing = preload(
        home,
        'fail-into-place',
        `const rename = fs.renameSync;
fs.renameSync = (from, to) => { if (String(from).includes('.installing-')) throw new Error('locked'); rename(from, to); };`,
      );

      const leader = await stdio(checkout(), home, env, [failing]);

      expect(isDone(await leader.call('list_collections'))).toBe(true);
      expect(fs.readFileSync(path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua'), 'utf8')).toBe(old);
      expect(fs.readdirSync(modulesDir(home))).toEqual(['LightroomAgent.lrplugin']);
      expect(leader.stderr()).not.toContain('failed to start as owner');
      expect(plugin!.events.filter((event) => event.kind === 'request_connected')).toHaveLength(1);
    },
    CLI_TEST_MS,
  );

  it(
    'refuses to publish a copy that no longer matches its build, leaving the installed bundle alone',
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const old = installOld(home);
      const corrupting = preload(
        home,
        'corrupt-stage',
        `const copy = fs.copyFileSync;
fs.copyFileSync = (from, to, mode) => { copy(from, to, mode); if (/\\.installing-.*Contract\\.lua$/.test(String(to))) fs.appendFileSync(to, '-- changed\\n'); };`,
      );

      const leader = await stdio(checkout(), home, env, [corrupting]);

      expect(isDone(await leader.call('list_collections'))).toBe(true);
      expect(fs.readFileSync(path.join(modulesDir(home), 'LightroomAgent.lrplugin', 'Contract.lua'), 'utf8')).toBe(old);
      expect(fs.readdirSync(modulesDir(home))).toEqual(['LightroomAgent.lrplugin']);
    },
    CLI_TEST_MS,
  );

  it(
    'refuses install-plugin while a running server owns the plug-in, and leaves no lock after any install',
    async () => {
      const env = await startPlugin(answering);
      const home = newState();
      const ports = [Number(env.LIGHTROOM_AGENT_REQUEST_PORT), Number(env.LIGHTROOM_AGENT_RESPONSE_PORT)] as const;
      const lock = path.join(home.testHome, '.config', 'lightroom-agent', `bridge-${ports[0]}-${ports[1]}.lock`);
      const installed = await run(['install-plugin'], env, undefined, { dist: checkout(), home });
      expect(installed.code).toBe(0);
      expect(fs.existsSync(lock)).toBe(false);
      fs.mkdirSync(path.join(modulesDir(home), 'LightroomMCP.lrplugin'));
      fs.writeFileSync(path.join(modulesDir(home), 'LightroomMCP.lrplugin', 'Info.lua'), 'return {}');
      expect((await run(['install-plugin'], env, undefined, { dist: checkout(), home })).code).toBe(1);
      expect(fs.existsSync(lock)).toBe(false);
      fs.rmSync(path.join(modulesDir(home), 'LightroomMCP.lrplugin'), { recursive: true });
      installOld(home);
      const leader = await stdio(checkout(), home, env);
      expect(isDone(await leader.call('list_collections'))).toBe(true);
      fs.rmSync(path.join(modulesDir(home), 'LightroomAgent.lrplugin'), { recursive: true });

      const refused = await run(['install-plugin'], env, undefined, { dist: checkout(), home });

      expect(refused.code).toBe(1);
      expect(refused.stderr).toMatch(
        /^A running lightroom-agent server owns the plug-in \(pid \d+\); quit its clients, then install again\n$/,
      );
      expect(fs.existsSync(path.join(modulesDir(home), 'LightroomAgent.lrplugin'))).toBe(false);
    },
    CLI_TEST_MS,
  );

  it(
    'validates arguments through the common backend without dispatching the operation',
    async () => {
      const called: string[] = [];
      const env = await startPlugin((action) => {
        called.push(action);
        return { pong: true, version: VERSION, build: BUILD };
      });
      const result = await run(['call', 'search_photos', '{"unexpected":true}'], env);
      expect(result.code).toBe(1);
      expect(JSON.parse(result.stdout)).toMatchObject({ isError: true });
      expect(result.stdout).toContain('unknown property');
      expect(called).not.toContain('search_photos');
    },
    CLI_TEST_MS,
  );
});
