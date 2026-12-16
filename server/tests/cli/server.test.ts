import { describe, it, expect, afterEach, vi } from 'vitest';
import { dataOf } from '../helpers/envelope.js';
import { midGreyJpeg } from '../helpers/jpeg.js';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client, InMemoryTransport, type JSONRPCMessage } from '@modelcontextprotocol/client';
import { SkillsClient } from '@modelcontextprotocol/client/ext/skills';
import { createMcpServer, serveMcp } from '../../src/cli/create-server.js';
import { servedSkills } from '../../src/cli/skill-catalog.js';
import { createToolAccess } from '../../src/tools/tool-access.js';
import { createCallToolHandler, NOT_CONNECTED_MESSAGE } from '../../src/tools/tool-handler.js';
import { parseToolsets } from '../../src/tools/toolsets.js';
import { TOOL_CONTRACTS, toolsetsOf } from '../../src/tools/tool-contracts.js';
import { publishedDescription } from '../../src/tools/list-tools-handler.js';
import { expectedIdentity, renderContractLua } from '../../src/bridge/contract-lua.js';
import type { CallOptions, PluginResponse } from '../../src/bridge/dispatcher.js';
import type { ToolCaller } from '../../src/bridge/broker.js';

const OPEN_WORLD_TOOLS = new Set(['create_spot', 'remove_distracting_people']);

const TOOL_CLASSES: Record<string, 'read-only' | 'additive' | 'destructive'> = {
  search_photos: 'read-only',
  resolve_file_names: 'additive',
  get_selected_photos: 'read-only',
  get_photo_metadata: 'read-only',
  summarize_develop_settings: 'read-only',
  get_photo_preview: 'read-only',
  get_photo_detail: 'additive',
  render_photo: 'additive',
  get_subject_box: 'additive',
  get_photo_previews: 'read-only',
  get_photo_preview_files: 'additive',
  get_photo_stats: 'read-only',
  measure_image: 'read-only',
  find_duplicate_groups: 'read-only',
  assess_focus: 'read-only',
  set_gps: 'destructive',
  set_location: 'destructive',
  set_metadata: 'destructive',
  set_ai_metadata: 'destructive',
  get_ai_metadata: 'read-only',
  get_catalog_info: 'read-only',
  list_folders: 'read-only',
  get_folder_photos: 'read-only',
  list_collections: 'read-only',
  create_collection: 'additive',
  create_smart_collection: 'additive',
  add_to_collection: 'additive',
  get_collection_photos: 'read-only',
  remove_from_collection: 'destructive',
  delete_collection: 'destructive',
  delete_collection_set: 'destructive',
  set_keywords: 'destructive',
  remove_keyword_subtree: 'destructive',
  list_keywords: 'read-only',
  rename_keyword: 'destructive',
  set_keyword_synonyms: 'destructive',
  set_rating_and_flag: 'destructive',
  undo_last_step: 'destructive',
  remove_photos_from_catalog: 'destructive',
  set_color_label: 'destructive',
  import_photos: 'additive',
  export_photos: 'destructive',
  export_photo_metadata: 'destructive',
  list_export_presets: 'read-only',
  get_job: 'read-only',
  cancel_job: 'additive',
  list_develop_presets: 'read-only',
  get_develop_preset: 'read-only',
  compare_develop_presets: 'read-only',
  create_develop_preset: 'additive',
  export_develop_preset: 'additive',
  apply_develop_preset: 'destructive',
  copy_develop_settings: 'destructive',
  match_photo_style: 'destructive',
  set_develop_settings: 'destructive',
  set_develop_settings_batch: 'destructive',
  edit_point_colors: 'destructive',
  set_crop: 'destructive',
  describe_develop_keys: 'read-only',
  get_crop: 'read-only',
  apply_guided_upright: 'destructive',
  get_lens_blur: 'read-only',
  get_develop_settings: 'read-only',
  get_develop_settings_file: 'additive',
  get_mask_write_admission: 'read-only',
  set_lens_blur: 'destructive',
  set_process_version: 'destructive',
  list_develop_snapshots: 'read-only',
  create_develop_snapshot: 'destructive',
  create_virtual_copies: 'additive',
  list_profiles: 'read-only',
  set_profile: 'destructive',
  set_treatment: 'destructive',
  rotate_photos: 'destructive',
  apply_develop_snapshot: 'destructive',
  delete_develop_snapshot: 'destructive',
  reset_develop_adjustments: 'destructive',
  apply_denoise: 'destructive',
  enhance_photo: 'destructive',
  apply_auto_adjustments: 'destructive',
  update_ai_settings: 'destructive',
  list_masks: 'read-only',
  get_mask_status: 'read-only',
  list_spots: 'read-only',
  update_spot: 'destructive',
  delete_spot: 'destructive',
  create_spot: 'additive',
  remove_distracting_people: 'destructive',
  set_reflection_removal: 'destructive',
  create_gradient_mask: 'destructive',
  update_gradient_mask: 'destructive',
  create_brush_mask: 'additive',
  add_brush_strokes: 'destructive',
  create_range_mask: 'destructive',
  delete_masks: 'destructive',
  delete_empty_masks: 'destructive',
  set_mask_adjustments: 'destructive',
  get_mask: 'read-only',
  invert_mask: 'destructive',
  create_mask: 'additive',
  create_mask_batch: 'additive',
  set_mask_curves: 'destructive',
  edit_mask_point_colors: 'destructive',
  combine_mask: 'destructive',
};

interface ToolResult {
  content: Array<{ type: string; text: string }>;
  isError?: boolean;
}

function asToolResult(r: unknown): ToolResult {
  return r as ToolResult;
}

type CallFn = (action: string, params: unknown, timeout?: number, options?: CallOptions) => Promise<PluginResponse>;

interface Pair {
  server: ReturnType<typeof createMcpServer>;
  client: Client;
}

describe('read-only mode', () => {
  let pair: Pair | undefined;
  afterEach(async () => {
    await pair?.client.close();
    await pair?.server.close();
    pair = undefined;
  });

  it.each([undefined, 'core', 'develop', 'masks', 'all'])(
    'lists exactly enabled read tools for %o',
    async (toolsets) => {
      pair = await connect({ toolsets, readOnly: true });
      const listed = await pair.client.listTools();
      const enabled = new Set(parseToolsets(toolsets));
      expect(listed.tools.map((tool) => tool.name)).toEqual(
        TOOL_CONTRACTS.filter(
          (tool) => toolsetsOf(tool).some((toolset) => enabled.has(toolset)) && TOOL_CLASSES[tool.name] === 'read-only',
        ).map((tool) => tool.name),
      );
    },
  );

  it('rejects every write, hidden read, unknown and test-only call before dispatch', async () => {
    const call = vi.fn<CallFn>();
    pair = await connect({ readOnly: true, call });
    const names = TOOL_CONTRACTS.filter((tool) => !tool.annotations.readOnlyHint || tool.toolset !== 'core').map(
      (tool) => tool.name,
    );
    for (const name of [...names, 'set_rating', 'set_selection', 'not_a_tool']) {
      const result = asToolResult(await pair.client.callTool({ name, arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toContain('LIGHTROOM_AGENT_READ_ONLY');
    }
    expect(call).not.toHaveBeenCalled();
  });

  it('offers render_photo only outside read-only mode and no preview tool an argument for the photo open in Develop', async () => {
    const previewTools = ['get_photo_preview', 'get_photo_previews', 'get_photo_stats', 'find_duplicate_groups'];
    for (const readOnly of [true, false]) {
      const listing = await connect({ readOnly });
      try {
        const tools = (await listing.client.listTools()).tools;
        expect(tools.some((tool) => tool.name === 'render_photo')).toBe(!readOnly);
        const previews = tools.filter((tool) => previewTools.includes(tool.name));
        expect(previews.map((tool) => tool.name).sort()).toEqual([...previewTools].sort());
        for (const tool of previews) {
          expect(Object.keys((tool.inputSchema as { properties: object }).properties)).not.toContain('open_in_develop');
          expect(tool.description).toContain('naming render_photo');
        }
      } finally {
        await listing.client.close();
        await listing.server.close();
      }
    }
  });

  it('refuses open_in_develop as an unknown property before dispatch', async () => {
    const call = vi.fn<CallFn>();
    pair = await connect({ readOnly: true, call });
    const refused = asToolResult(
      await pair.client.callTool({
        name: 'get_photo_preview',
        arguments: { photo_id: 914, open_in_develop: 'fail' },
      }),
    );
    expect(refused.isError).toBe(true);
    expect(refused.content[0].text).toContain('unknown property \\"open_in_develop\\"');
    expect(call).not.toHaveBeenCalled();
  });

  it('enforces before the broker follower call and fixes the list at startup', async () => {
    const callTool = vi.fn<ToolCaller>().mockResolvedValue({ content: [{ type: 'text', text: 'forwarded' }] });
    const options = { readOnly: true, toolsets: parseToolsets('all') };
    const server = createMcpServer(callTool, createToolAccess(options));
    const client = new Client({ name: 'follower-test', version: '1.0.0' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    pair = { server, client };
    await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
    const before = await client.listTools();
    options.readOnly = false;
    const blocked = asToolResult(
      await client.callTool({
        name: 'set_rating_and_flag',
        arguments: { photo_ids: [914], rating: 3 },
      }),
    );
    expect(blocked.isError).toBe(true);
    expect(callTool).not.toHaveBeenCalled();
    const read = asToolResult(await client.callTool({ name: 'list_collections', arguments: {} }));
    expect(read.content[0].text).toBe('forwarded');
    expect(callTool).toHaveBeenCalledTimes(1);
    expect(await client.listTools()).toEqual(before);
  });

  it.each([undefined, 'all'])('preserves listing bytes and write dispatch when off for %o', async (toolsets) => {
    const call = vi.fn<CallFn>().mockResolvedValue({ id: 'x', result: { data: { success: true } } });
    pair = await connect({ toolsets, readOnly: false, call });
    const listed = await pair.client.listTools();
    const enabled = new Set(parseToolsets(toolsets));
    const { listToolsHandler } = await import('../../src/tools/list-tools-handler.js');
    expect(listed).toEqual(listToolsHandler(enabled, false));
    await pair.client.callTool({
      name: 'set_rating_and_flag',
      arguments: { photo_ids: [914], rating: 3 },
    });
    expect(call).toHaveBeenCalledTimes(1);
    await pair.client.close();
    await pair.server.close();
    pair = await connect({ toolsets });
    expect(JSON.stringify(await pair.client.listTools())).toBe(JSON.stringify(listed));
  });
});

async function connect(
  opts: {
    ready?: boolean;
    call?: CallFn;
    toolsets?: string;
    readOnly?: boolean;
  } = {},
): Promise<Pair> {
  const server = createMcpServer(
    createCallToolHandler({
      admitted: () => ((opts.ready ?? true) ? 0 : { generation: 0, reason: NOT_CONNECTED_MESSAGE }),
      dispatcher: {
        call: opts.call ?? (async () => ({ id: 'x', result: {} })),
      },
    }),
    createToolAccess({
      toolsets: parseToolsets(opts.toolsets),
      readOnly: opts.readOnly ?? false,
    }),
  );
  const client = new Client({ name: 'test-client', version: '1.0.0' });
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
  return { server, client };
}

type Era = 'legacy' | 'modern';

interface Served {
  client: Client;
  close: () => Promise<void>;
  connected: ReturnType<typeof vi.fn>;
}

async function serve(
  era: Era,
  opts: { call?: CallFn; serveSkill?: string; sent?: JSONRPCMessage[] } = {},
): Promise<Served> {
  const connected = vi.fn();
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  const send = clientTransport.send.bind(clientTransport);
  clientTransport.send = (message, options) => {
    opts.sent?.push(message);
    return send(message, options);
  };
  const handle = serveMcp({
    callTool: createCallToolHandler({
      admitted: () => 0,
      dispatcher: {
        call: opts.call ?? (async () => ({ id: 'x', result: {} })),
      },
    }),
    access: createToolAccess({
      toolsets: parseToolsets(undefined),
      readOnly: false,
    }),
    skills: await servedSkills(opts.serveSkill),
    onConnect: connected,
    transport: serverTransport,
  });
  const client = new Client(
    { name: 'test-client', version: '1.0.0' },
    era === 'modern' ? { versionNegotiation: { mode: { pin: '2026-07-28' } } } : {},
  );
  await client.connect(clientTransport);
  return {
    client,
    connected,
    close: async () => {
      await client.close();
      await handle.close();
    },
  };
}

function skillSource(file: string): string {
  return fs
    .readFileSync(new URL(`../../../skills/lightroom-agent/${file}`, import.meta.url), 'utf8')
    .replace(/\r\n/g, '\n');
}

function referenceFiles(): string[] {
  const root = fileURLToPath(new URL('../../../skills/lightroom-agent/references/', import.meta.url));
  return fs
    .readdirSync(root, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map(
      (entry) => `references/${path.relative(root, path.join(entry.parentPath, entry.name)).split(path.sep).join('/')}`,
    );
}

function pluginLaunchEnv(): Record<string, string> {
  const config = JSON.parse(fs.readFileSync(new URL('../../../mcp.json', import.meta.url), 'utf8')) as {
    mcpServers: Record<string, { env: Record<string, string> }>;
  };
  return config.mcpServers.lightroom.env;
}

describe('serveMcp', () => {
  let served: Served | null = null;
  afterEach(async () => {
    await served?.close();
    served = null;
  });

  it.each<Era>(['legacy', 'modern'])('starts the backend once when a %s client connects', async (era) => {
    served = await serve(era);
    await served.client.listTools();
    expect(served.connected).toHaveBeenCalledTimes(1);
  });

  it('starts the backend once on the first request after a discover probe and its cancellation', async () => {
    const sent: JSONRPCMessage[] = [];
    served = await serve('modern', { sent });
    await served.close();
    const discover = sent.find(
      (
        message,
      ): message is JSONRPCMessage & {
        id: number;
        params: { _meta: Record<string, unknown> };
      } => 'method' in message && message.method === 'server/discover',
    );
    expect(discover).toBeDefined();
    const meta = discover!.params._meta;

    const connected = vi.fn();
    const [probe, serverTransport] = InMemoryTransport.createLinkedPair();
    const handle = serveMcp({
      callTool: createCallToolHandler({
        admitted: () => 0,
        dispatcher: { call: async () => ({ id: 'x', result: {} }) },
      }),
      access: createToolAccess({
        toolsets: parseToolsets(undefined),
        readOnly: false,
      }),
      skills: null,
      onConnect: connected,
      transport: serverTransport,
    });
    const answers: JSONRPCMessage[] = [];
    probe.onmessage = (message) => answers.push(message);
    await probe.start();
    await probe.send(discover!);
    await vi.waitFor(() => expect(answers).toHaveLength(1));
    expect(answers[0]).toMatchObject({
      result: {
        supportedVersions: expect.arrayContaining(['2026-07-28']) as unknown,
      },
    });
    await probe.send({
      jsonrpc: '2.0',
      method: 'notifications/cancelled',
      params: { requestId: discover!.id, _meta: meta },
    });
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(connected).not.toHaveBeenCalled();

    await probe.send({
      jsonrpc: '2.0',
      id: discover!.id + 1,
      method: 'tools/list',
      params: { _meta: meta },
    });
    await vi.waitFor(() => expect(answers).toHaveLength(2));
    expect(answers[1]).toMatchObject({
      result: { tools: expect.any(Array) as unknown },
    });
    expect(connected).toHaveBeenCalledTimes(1);
    await probe.close();
    await handle.close();
  });

  it.each<Era>(['legacy', 'modern'])(
    'lists and serves the bundled skill and its references to a %s client',
    async (era) => {
      served = await serve(era);
      const skills = new SkillsClient(served.client);
      expect(skills.supported).toBe(true);
      const listing = await skills.list();
      expect(listing.skills.map((skill) => skill.frontmatter.name)).toEqual(['lightroom-agent']);
      const [skill] = listing.skills;
      expect(skill.resources === 'dynamic' ? [] : skill.resources.map((resource) => resource.uri).sort()).toEqual(
        ['SKILL.md', ...referenceFiles()].map((file) => `skill://lightroom-agent/${file}`).sort(),
      );
      expect((await skills.read(skill)).text).toBe(skillSource('SKILL.md'));
      expect((await skills.read(skill, 'references/workflow/cull.md')).text).toBe(
        skillSource('references/workflow/cull.md'),
      );
      await expect(skills.read(skill, 'agents/openai.yaml')).rejects.toThrow();
    },
  );

  it.each<Era>(['legacy', 'modern'])('serves no skill to a %s client under the plugin launch value', async (era) => {
    served = await serve(era, {
      serveSkill: pluginLaunchEnv().LIGHTROOM_AGENT_SERVE_SKILL,
    });
    expect(new SkillsClient(served.client).supported).toBe(false);
    expect((await served.client.listTools()).tools.length).toBeGreaterThan(0);
  });

  it.each<Era>(['legacy', 'modern'])('sends progress of a long call to a %s client', async (era) => {
    served = await serve(era, {
      call: async (_action, _params, _timeout, options) => {
        options?.onProgress?.({ progress: 1, total: 2, message: 'a.jpg' });
        options?.onProgress?.({ progress: 2, total: 2, message: 'b.jpg' });
        return { id: '1', result: { data: { exported: 2 } } };
      },
    });
    const progress: unknown[] = [];
    const result = asToolResult(
      await served.client.callTool(
        {
          name: 'export_photos',
          arguments: { photo_ids: ['1', '2'], destination: '/out' },
        },
        { onprogress: (value) => progress.push(value) },
      ),
    );
    expect(progress).toEqual([
      { progress: 1, total: 2, message: 'a.jpg' },
      { progress: 2, total: 2, message: 'b.jpg' },
    ]);
    expect(dataOf(result)).toEqual({ exported: 2 });
  });

  it.each<Era>(['legacy', 'modern'])('asks the plug-in to stop when a %s client cancels a long call', async (era) => {
    let entered: () => void = () => {};
    const started = new Promise<void>((resolve) => {
      entered = resolve;
    });
    let cancelled: () => void = () => {};
    const stopped = new Promise<void>((resolve) => {
      cancelled = resolve;
    });
    served = await serve(era, {
      call: async (_action, _params, _timeout, options) => {
        entered();
        await new Promise<void>((resolve) =>
          options?.signal?.addEventListener(
            'abort',
            () => {
              cancelled();
              resolve();
            },
            { once: true },
          ),
        );
        return { id: '1', result: { data: { complete: false } } };
      },
    });
    const controller = new AbortController();
    const pending = served.client.callTool(
      {
        name: 'export_photos',
        arguments: { photo_ids: ['1', '2'], destination: '/out' },
      },
      { signal: controller.signal },
    );
    const rejection = expect(pending).rejects.toThrow();
    await started;
    controller.abort();
    await stopped;
    await rejection;
  });
});

describe('createMcpServer', () => {
  let pair: Pair | null = null;

  it.each(['set_selection', 'cancel', 'ping', 'not_a_tool'])(
    'refuses unpublished tool %s before forwarding to a broker',
    async (name) => {
      const callTool = vi.fn<ToolCaller>().mockResolvedValue({ content: [{ type: 'text', text: 'forwarded' }] });
      const server = createMcpServer(callTool, createToolAccess({ toolsets: parseToolsets('all'), readOnly: false }));
      const client = new Client({
        name: 'unpublished-tool-test',
        version: '1.0.0',
      });
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      pair = { server, client };
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      const result = asToolResult(await client.callTool({ name, arguments: {} }));
      expect(result).toEqual({
        isError: true,
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              outcome: 'failed',
              error: `Unknown tool "${name}". Only listed tools can be called.`,
            }),
          },
        ],
      });
      expect(callTool).not.toHaveBeenCalled();
    },
  );

  it('returns static shared instructions to the client on initialize', async () => {
    pair = await connect();
    const instructions = pair.client.getInstructions();
    for (const phrase of [
      'run one at a time in arrival order',
      'fails without effect if its turn does not come',
      'certification run',
      'process version',
      'read back',
      'roll back',
      'normalized 0 to 1',
      'top-left',
      'y increasing down',
      'rendered preview',
      'after the develop crop, straighten and displayed orientation',
      'about 0.05 of the frame',
      'Photo ids the catalog resolved are strings',
      'get_develop_settings is the one develop read',
      'listed in adjusted',
      'set_crop',
      'set_treatment',
      'get_photo_detail',
      'collapsed stack',
      "describe_develop_keys with mask_id reports where Lightroom's live range differs",
      'Every catalog write waits up to 10 s',
      'a call that had written nothing is failed',
      'keeps the turn until Lightroom has finished it or 60 s have passed since the timeout',
      'a call still running after that can overlap the next one, and its outcome stays unknown',
    ])
      expect(instructions).toContain(phrase);
    const second = await connect();
    try {
      expect(second.client.getInstructions()).toBe(instructions);
    } finally {
      await second.client.close();
      await second.server.close();
    }
  });

  it('publishes the crop refusal for depth ranges and includes the action in the plug-in crop check', async () => {
    pair = await connect({ toolsets: 'masks' });
    const { tools } = await pair.client.listTools();
    const range = tools.find((tool) => tool.name === 'create_range_mask');
    expect.soft(range?.description).toContain('While Develop shows the crop tool');
    expect.soft(range?.description).toContain('finish or cancel the crop in Lightroom');
    const contract = renderContractLua(expectedIdentity(path.resolve('..', 'plugin', 'LightroomAgent.lrplugin')));
    expect(contract).toMatch(/REFUSED_WHILE_CROPPING = \{[^}]*"create_range_mask"/);
  });

  it('keeps load-bearing tool guidance reachable alongside instructions', async () => {
    pair = await connect();
    const instructions = pair.client.getInstructions() ?? '';
    const required: Record<string, string[]> = {
      create_range_mask: [
        'sRGB',
        'copy_sample_from',
        'second sample point',
        'Lightroom crashes',
        '0.01',
        'different colors',
      ],
      create_mask: [
        'ErrorReason',
        'no alert to dismiss',
        'omitted sliders are neutral',
        'AI process is running',
        'single-person',
        'writes nothing more',
        'does not prove',
      ],
      create_mask_batch: [
        'saved settings',
        'does not prove',
        'reports finding nothing',
        'compare previews',
        'remaining',
        'would not fit its time budget',
      ],
      invert_mask: ['as a whole', 'Duplicate and Invert', 'mask-write admission', 'a depth range included'],
      combine_mask: ['intersect', 'inverted true', 'ErrorReason', 'saved settings'],
      get_photo_detail: [
        'render {width, height, jpeg_quality, color_space, output_sharpening, source, left_on_photo}',
        'source is the route, "private" or "temporary_copy"',
        'left_on_photo is empty',
        'never adds an Export history step or the exported mark to the photo',
      ],
      export_photos: [
        'that render_photo, get_photo_detail or get_subject_box exports',
        'refused, not queued',
        'separator between names (/ on macOS',
      ],
      render_photo: [
        'AI settings Lightroom reports as out of date is failed',
        'run update_ai_settings on it, then call again',
        'Updating may visibly change the photos.',
        'A timeout while the dialog is open is unknown',
        'adds no Export history step or exported mark to the requested photo',
        'not re-encoded',
        'one look before editing and one after',
        'lapses 300 s',
      ],
      create_brush_mask: ['more than 2,000 dabs'],
      get_subject_box: [
        'The box comes from the computed Subject components',
        'A pending or failed Subject beside a computed one is left out, and a reply with a box names each one in a warning',
        "a pending one as not computed yet and a failed one with Lightroom's ErrorReason",
      ],
      match_photo_style: [
        'Each target keeps its own exposure (Exposure2012), sharpening (Sharpness and the Sharpen keys) and noise reduction',
        'tone apart from exposure',
        'HDR editing: HDREditMode, HDRMaxValue and the SDR sliders',
        'The point curves carry their extended companions',
      ],
      add_brush_strokes: ['more than 2,000 dabs'],
      summarize_develop_settings: ['bytes of UTF-8 JSON as the plug-in encodes it', '(1e-05 for 0.00001)'],
      create_spot: ['more than 2,000 dabs'],
      apply_develop_preset: [
        'at most 5 targets within a 12,000-byte detail budget',
        'a 4,000-byte budget',
        'within 20,000 bytes',
        'its rows take a 6,000-byte listing budget',
        'is counted nowhere (not in targets, changed_targets or setting_totals)',
        'a string over 128 characters by its length in characters',
        "the detail and missing budgets sum their entries, without the list's brackets and commas",
        'Budgets count bytes of UTF-8 JSON as the plug-in encodes it',
        '(1e-05 for 0.00001)',
      ],
      copy_develop_settings: [
        'at most 5 targets within a 12,000-byte detail budget',
        'a 4,000-byte budget',
        'within 20,000 bytes',
        'its rows take a 6,000-byte listing budget',
        'is counted nowhere (not in targets, changed_targets or setting_totals)',
        'a string over 128 characters by its length in characters',
        "the detail and missing budgets sum their entries, without the list's brackets and commas",
        'Budgets count bytes of UTF-8 JSON as the plug-in encodes it',
        '(1e-05 for 0.00001)',
        'profiles_left and white_balance take the same listing budget as unavailable',
      ],
      set_mask_adjustments: [
        'saved settings by mask_id',
        'six decimal places',
        'pending in Develop are committed before a mask tool reads or writes',
        'one history step',
        'naming what Lightroom stored',
      ],
      set_mask_curves: [
        'saved settings by mask_id',
        'at most 16 points',
        'pending in Develop are committed before a mask tool reads or writes',
        'naming what Lightroom stored',
      ],
      edit_mask_point_colors: [
        'stores the source rounded to 2 decimals',
        'centred on the rounded source',
        'already holds',
        'six decimals',
        'saved settings by mask_id',
      ],
      get_photo_preview: ['enlargement of a smaller cached preview', 'cropped photo', 'get_photo_detail'],
      get_photo_previews: ['enlargement of a smaller cached preview', 'cropped photo', 'get_photo_detail'],
      list_masks: [
        'saved settings, without opening Develop',
        'newest first',
        'subtype subject, sky, background, people or landscape',
        'add part',
        'stored kind as type and no subtype',
        'empty list means',
      ],
    };
    for (const [name, phrases] of Object.entries(required)) {
      const tool = TOOL_CONTRACTS.find((entry) => entry.name === name);
      expect(tool).toBeDefined();
      const reachable = `${tool ? publishedDescription(tool) : ''} ${JSON.stringify(tool?.inputSchema)} ${instructions}`;
      for (const phrase of phrases) expect(reachable).toContain(phrase);
    }
    for (const name of [
      'create_gradient_mask',
      'update_gradient_mask',
      'create_brush_mask',
      'add_brush_strokes',
      'create_range_mask',
    ]) {
      const tool = TOOL_CONTRACTS.find((entry) => entry.name === name);
      expect(tool?.description).toContain('coordinate rules');
      expect(instructions).toContain('Positions for gradient, brush and range masks');
    }
  });

  afterEach(async () => {
    if (pair) {
      await pair.client.close();
      await pair.server.close();
      pair = null;
    }
  });

  describe('toolset selection', () => {
    it.each([
      {
        toolsets: undefined,
        readOnly: false,
        line: 'Toolsets: core; read-only mode: off',
      },
      {
        toolsets: 'all',
        readOnly: false,
        line: 'Toolsets: core, develop, masks; read-only mode: off',
      },
      {
        toolsets: 'develop',
        readOnly: true,
        line: 'Toolsets: core, develop; read-only mode: on',
      },
    ])('start_up_line_names_the_access_settings: logs "$line"', ({ toolsets, readOnly, line }) => {
      expect(createToolAccess({ toolsets: parseToolsets(toolsets), readOnly }).summary).toBe(line);
    });

    const coreNames = [
      'search_photos',
      'resolve_file_names',
      'get_selected_photos',
      'get_photo_metadata',
      'get_photo_preview',
      'get_photo_detail',
      'render_photo',
      'get_subject_box',
      'get_photo_previews',
      'get_photo_preview_files',
      'find_duplicate_groups',
      'assess_focus',
      'get_photo_stats',
      'measure_image',
      'set_gps',
      'set_location',
      'set_metadata',
      'set_ai_metadata',
      'get_ai_metadata',
      'get_catalog_info',
      'list_folders',
      'get_folder_photos',
      'list_collections',
      'create_collection',
      'create_smart_collection',
      'add_to_collection',
      'get_collection_photos',
      'remove_from_collection',
      'delete_collection',
      'delete_collection_set',
      'set_keywords',
      'remove_keyword_subtree',
      'list_keywords',
      'rename_keyword',
      'set_keyword_synonyms',
      'undo_last_step',
      'set_rating_and_flag',
      'set_color_label',
      'remove_photos_from_catalog',
      'import_photos',
      'export_photos',
      'export_photo_metadata',
      'list_export_presets',
      'get_job',
      'cancel_job',
    ];

    it.each([undefined, '', '   ', 'core'])('toolset %o lists only approved core tools', async (toolsets) => {
      pair = await connect({ toolsets });
      expect((await pair.client.listTools()).tools.map((tool) => tool.name).sort()).toEqual([...coreNames].sort());
    });

    it.each([
      ['develop', ['core', 'develop']],
      ['masks', ['core', 'masks']],
      ['develop,masks', ['core', 'develop', 'masks']],
      ['all', ['core', 'develop', 'masks']],
    ] as const)('toolset %s preserves contract order and definitions', async (toolsets, groups) => {
      const privateContracts = JSON.stringify(TOOL_CONTRACTS);
      pair = await connect({ toolsets });
      const first = await pair.client.listTools();
      const contracts = TOOL_CONTRACTS.filter((tool) =>
        toolsetsOf(tool).some((toolset) => groups.some((group) => group === toolset)),
      );
      expect(first.tools.map((tool) => tool.name)).toEqual(contracts.map((tool) => tool.name));
      first.tools.forEach((tool, index) => {
        expect(tool.description).toBe(publishedDescription(contracts[index]));
        expect(tool.inputSchema).toEqual(contracts[index].inputSchema);
      });
      expect(JSON.stringify(TOOL_CONTRACTS)).toBe(privateContracts);
      expect(JSON.stringify(await pair.client.listTools())).toBe(JSON.stringify(first));
      expect(pair.client.getServerCapabilities()?.tools).not.toHaveProperty('listChanged');
    });

    it.each([
      ['set_develop_settings', 'develop'],
      ['create_virtual_copies', 'develop'],
      ['summarize_develop_settings', 'develop'],
      ['list_masks', 'masks'],
    ])('toolset default refuses hidden %s before dispatcher', async (name, group) => {
      let called = false;
      pair = await connect({
        call: async () => {
          called = true;
          return { id: '1', result: {} };
        },
      });
      const result = asToolResult(await pair.client.callTool({ name, arguments: {} }));
      expect(result.isError).toBe(true);
      expect(result.content[0].text).toContain('LIGHTROOM_AGENT_TOOLSETS');
      expect(result.content[0].text).toContain(group);
      expect(called).toBe(false);
    });

    it('toolset default names every toolset that lists a hidden preflight', async () => {
      pair = await connect();
      const result = asToolResult(
        await pair.client.callTool({
          name: 'get_mask_write_admission',
          arguments: {},
        }),
      );
      expect(result.isError).toBe(true);
      expect(JSON.parse(result.content[0].text).error).toContain(
        'Enable "masks" or "develop" in LIGHTROOM_AGENT_TOOLSETS',
      );
    });

    it('toolset selection copies options at startup and ignores later env changes', async () => {
      const toolsets: Array<'core' | 'develop' | 'masks'> = ['core'];
      const server = createMcpServer(
        async () => ({ content: [{ type: 'text', text: '{}' }] }),
        createToolAccess({ toolsets, readOnly: false }),
      );
      const client = new Client({ name: 'fixed-toolsets', version: '1.0.0' });
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      const original = process.env.LIGHTROOM_AGENT_TOOLSETS;
      try {
        const first = JSON.stringify(await client.listTools());
        toolsets.push('develop', 'masks');
        process.env.LIGHTROOM_AGENT_TOOLSETS = 'all';
        expect(JSON.stringify(await client.listTools())).toBe(first);
        expect((await client.callTool({ name: 'list_masks' })).isError).toBe(true);
      } finally {
        if (original === undefined) delete process.env.LIGHTROOM_AGENT_TOOLSETS;
        else process.env.LIGHTROOM_AGENT_TOOLSETS = original;
        await client.close();
        await server.close();
      }
    });

    it('toolset gate refuses hidden tools before a forwarding caller', async () => {
      let called = false;
      const server = createMcpServer(
        async () => {
          called = true;
          return { content: [{ type: 'text', text: '{}' }] };
        },
        createToolAccess({ toolsets: ['core'], readOnly: false }),
      );
      const client = new Client({
        name: 'forwarding-toolsets',
        version: '1.0.0',
      });
      const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);
      try {
        expect((await client.callTool({ name: 'set_develop_settings' })).isError).toBe(true);
        expect(called).toBe(false);
      } finally {
        await client.close();
        await server.close();
      }
    });
  });

  it('loads only three hot catalog tools upfront over the wire', async () => {
    pair = await connect();
    const { tools } = await pair.client.listTools();
    const hotNames = ['search_photos', 'get_photo_preview', 'set_rating_and_flag'];
    expect(tools.filter((tool) => tool._meta?.['anthropic/alwaysLoad'] === true).map((tool) => tool.name)).toEqual(
      hotNames,
    );
    for (const tool of tools) {
      if (hotNames.includes(tool.name)) expect(tool._meta).toEqual({ 'anthropic/alwaysLoad': true });
      else expect(tool).not.toHaveProperty('_meta');
    }
  });

  it('keeps tool lists byte-identical across fresh servers', async () => {
    pair = await connect({ toolsets: 'all' });
    const first = await pair.client.listTools();
    const second = await connect({ toolsets: 'all' });
    try {
      expect(JSON.stringify(await second.client.listTools())).toBe(JSON.stringify(first));
    } finally {
      await second.client.close();
      await second.server.close();
    }
  });

  it('no progressToken leaves the result unchanged and requests no progress', async () => {
    let reporting = true;
    pair = await connect({
      call: async (_action, _params, _timeout, options) => {
        reporting = options?.onProgress !== undefined;
        return { id: '1', result: { data: { exported: 2 } } };
      },
    });

    const result = asToolResult(
      await pair.client.callTool({
        name: 'export_photos',
        arguments: {
          photo_ids: ['1', '2'],
          destination: '/out',
        },
      }),
    );

    expect(reporting).toBe(false);
    expect(dataOf(result)).toEqual({ exported: 2 });
  });

  describe('ListTools', () => {
    it('exposes tool annotations and titles for every classified tool', async () => {
      pair = await connect({ toolsets: 'all' });
      const { tools } = await pair.client.listTools();
      expect(tools.map((tool) => tool.name).sort()).toEqual(Object.keys(TOOL_CLASSES).sort());
      for (const tool of tools) {
        const classification = TOOL_CLASSES[tool.name];
        expect({ name: tool.name, title: tool.title }).toEqual({
          name: tool.name,
          title: expect.stringMatching(/\S/) as unknown,
        });
        expect({ name: tool.name, annotations: tool.annotations }).toEqual({
          name: tool.name,
          annotations:
            classification === 'read-only'
              ? { readOnlyHint: true, openWorldHint: false }
              : {
                  readOnlyHint: false,
                  destructiveHint: classification === 'destructive',
                  openWorldHint: OPEN_WORLD_TOOLS.has(tool.name),
                },
        });
      }
    });

    it('each tool has a non-empty description and object inputSchema', async () => {
      pair = await connect();
      const { tools } = await pair.client.listTools();
      for (const tool of tools) {
        expect(tool.description!.length).toBeGreaterThan(0);
        expect(tool.inputSchema.type).toBe('object');
      }
    });
  });

  it('preserves preview image blocks over MCP', async () => {
    const image = midGreyJpeg(2, 1).toString('base64');
    pair = await connect({
      call: async () => ({
        id: '1',
        result: {
          data: {
            photo_id: 914,
            image: { mime_type: 'image/jpeg', data: image },
          },
        },
      }),
    });

    const result = await pair.client.callTool({
      name: 'get_photo_preview',
      arguments: { photo_ids: [914] },
    });

    expect(result.isError).toBeUndefined();
    expect(result.content).toEqual([
      {
        type: 'text',
        text: JSON.stringify({
          outcome: 'done',
          data: {
            photo_id: '914',
            requested_size: 864,
            width: 2,
            height: 1,
            bytes: Buffer.from(image, 'base64').length,
            scaled_by_server: false,
          },
        }),
      },
      { type: 'image', data: image, mimeType: 'image/jpeg' },
    ]);
  });

  it('preserves all batch preview image blocks over MCP', async () => {
    const image = midGreyJpeg(2, 1).toString('base64');
    pair = await connect({
      call: async (_action, params) => ({
        id: '1',
        result: {
          data: {
            photo_id: (params as { photo_ids: number[] }).photo_ids[0],
            image: { mime_type: 'image/jpeg', data: image },
          },
        },
      }),
    });
    const result = await pair.client.callTool({
      name: 'get_photo_previews',
      arguments: { photo_ids: [1, 2, 3] },
    });
    expect(result.isError).toBeUndefined();
    expect(result.content).toEqual([
      {
        type: 'text',
        text: JSON.stringify({
          outcome: 'done',
          data: {
            previews: [1, 2, 3].map((id) => ({
              photo_id: String(id),
              requested_size: 256,
              width: 2,
              height: 1,
              bytes: Buffer.from(image, 'base64').length,
              scaled_by_server: false,
              image_index: id,
            })),
          },
        }),
      },
      ...[1, 2, 3].map(() => ({
        type: 'image',
        data: image,
        mimeType: 'image/jpeg',
      })),
    ]);
  });

  it('serves the bundled skill prompt with its references and links between their sections', async () => {
    pair = await connect({ ready: false });
    expect(pair.client.getServerCapabilities()).toMatchObject({
      prompts: {},
      tools: {},
    });
    const { prompts } = await pair.client.listPrompts();
    expect(prompts).toHaveLength(1);
    expect(prompts[0]).toMatchObject({
      name: 'guide',
      title: 'Lightroom agent',
    });
    const result = await pair.client.getPrompt({ name: prompts[0].name });
    expect(result.messages).toEqual([
      {
        role: 'user',
        content: {
          type: 'text',
          text: expect.stringContaining('# SKILL.md\n\n---\nname: lightroom-agent\n') as unknown,
        },
      },
    ]);
    const text = (result.messages[0].content as { text: string }).text;
    expect(text).toContain('\n# references/tools/tools.md\n\n# Tools: how they fit together');
    expect([...text.matchAll(/^# (references\/.+\.md)$/gm)].map((m) => m[1])).toEqual([
      'references/tools/develop.md',
      'references/tools/masks.md',
      'references/tools/tools.md',
      'references/workflow/cull.md',
      'references/workflow/development.md',
      'references/workflow/foundations.md',
      'references/workflow/looks.md',
      'references/workflow/publishing.md',
      'references/genres/architecture-landscape.md',
      'references/genres/portrait-product.md',
      'references/genres/wildlife.md',
    ]);
    expect(text).toContain('](SKILL.md#read-every-replys-outcome)');
    expect(text).toContain('](references/workflow/cull.md#the-procedure)');
    expect(text).toContain('](references/tools/masks.md#mask-writes-re-render-a-raw)');
    expect(text).not.toMatch(/\]\((?!https?:|SKILL\.md|references\/)/);
    expect(text).toContain('only the server that owns the plug-in connection installs it');
    expect(text).toContain('resend exactly `remaining`, never the whole list');
    expect(text).toContain('items confirmed by their own read-back');
  });

  it('rejects an unknown skill prompt', async () => {
    pair = await connect();
    await expect(pair.client.getPrompt({ name: 'unknown' })).rejects.toThrow('Unknown prompt: unknown');
  });

  describe('CallTool — wire arguments', () => {
    it('passes undefined args as empty object to dispatcher', async () => {
      let capturedParams: unknown = 'not-set';
      pair = await connect({
        toolsets: 'all',
        call: async (_action, params) => {
          capturedParams = params;
          return { id: '1', result: {} };
        },
      });
      await pair.client.callTool({ name: 'list_develop_presets' });
      expect(capturedParams).toEqual({});
    });
  });
});
