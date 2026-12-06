import { describe, expect, it, vi } from 'vitest';
import { envelopeOf } from '../helpers/envelope.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';

const records = {
  id: 'm',
  result: {
    data: {
      photos: [
        { photo_id: '7', rating: 3 },
        { photo_id: '9', rating: 0 },
      ],
    },
    not_found: ['/missing.arw'],
  },
};
const lens = {
  id: 'l',
  result: {
    data: {
      photos: [
        {
          photo_id: '7',
          lens_profile: {
            enabled: true,
            setup: 'LensDefaults',
            name: 'Adobe (Sony FE 16-35mm F2.8 GM)',
            distortion_scale: 100,
          },
        },
        { photo_id: '9', lens_profile: { enabled: false } },
      ],
    },
  },
};

function handlerWith(answer: (action: string) => PluginResponse) {
  const call = vi.fn(async (action: string, _params: unknown, _timeout?: number, _options?: unknown) => answer(action));
  return { handler: createCallToolHandler({ admitted: () => 0, dispatcher: { call } }), call };
}

describe('get_photo_metadata', () => {
  it.each([
    {
      asked: 'not asked',
      args: { photo_ids: [7, 9, '/missing.arw'] },
      actions: [['read_photo_metadata', { photo_ids: [7, 9, '/missing.arw'] }]],
      photos: records.result.data.photos,
    },
    {
      asked: 'asked, read for the found photos only, in request order',
      args: { photo_ids: [7, 9, '/missing.arw'], lens_profile: true },
      actions: [
        ['read_photo_metadata', { photo_ids: [7, 9, '/missing.arw'] }],
        ['read_lens_profiles', { photo_ids: ['7', '9'] }],
      ],
      photos: [
        { photo_id: '7', rating: 3, lens_profile: lens.result.data.photos[0].lens_profile },
        { photo_id: '9', rating: 0, lens_profile: { enabled: false } },
      ],
    },
  ])('the_lens_profile_is_added_to_the_default_row_only_on_request: $asked', async ({ args, actions, photos }) => {
    const { handler, call } = handlerWith(
      (action) => (action === 'read_photo_metadata' ? records : lens) as PluginResponse,
    );
    const envelope = envelopeOf(await handler('get_photo_metadata', args));
    expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual(actions);
    expect(envelope.data).toEqual({ photos });
    expect(envelope.not_found).toEqual(['/missing.arw']);
  });

  it('the_lens_profile_is_added_to_the_default_row_only_on_request: never to the metadata file', async () => {
    const { handler, call } = handlerWith(() => ({ id: 'e', result: { data: {} } }) as PluginResponse);
    const args = { photo_ids: [7], destination: '/tmp/m.json' };
    expect(envelopeOf(await handler('export_photo_metadata', { ...args, lens_profile: true })).outcome).toBe('failed');
    expect(call).not.toHaveBeenCalled();
    await handler('export_photo_metadata', args);
    expect(call.mock.calls.map(([action, params]) => [action, params])).toEqual([['export_photo_metadata', args]]);
  });

  it('fails each found photo, keeping its metadata, when the lens profile read fails as a whole', async () => {
    const { handler } = handlerWith((action) => {
      if (action === 'read_photo_metadata') return records as PluginResponse;
      throw new Error('Lightroom is busy with apply_denoise; nothing was done');
    });
    const envelope = envelopeOf(await handler('get_photo_metadata', { photo_ids: [7, 9], lens_profile: true }));
    expect(envelope.outcome).toBe('partial');
    expect(envelope.data).toEqual(records.result.data);
    expect(envelope.failed).toEqual([
      {
        photo_id: '7',
        reason: 'the lens profile was not read: Lightroom is busy with apply_denoise; nothing was done',
      },
      {
        photo_id: '9',
        reason: 'the lens profile was not read: Lightroom is busy with apply_denoise; nothing was done',
      },
    ]);
    expect(envelope.warnings).toBeUndefined();
  });

  it("fails a photo the lens read no longer finds and passes on the lens read's own failures", async () => {
    const { handler } = handlerWith(
      (action) =>
        (action === 'read_photo_metadata'
          ? records
          : {
              id: 'l',
              result: { data: { photos: [lens.result.data.photos[0]] }, not_found: ['9'] },
            }) as PluginResponse,
    );
    const envelope = envelopeOf(
      await handler('get_photo_metadata', { photo_ids: [7, 9, '/missing.arw'], lens_profile: true }),
    );
    expect(envelope.failed).toEqual([{ photo_id: '9', reason: 'not found when its lens profile was read' }]);
    expect(envelope.not_found).toEqual(['/missing.arw']);
    expect(envelope.data).toEqual({
      photos: [
        { photo_id: '7', rating: 3, lens_profile: lens.result.data.photos[0].lens_profile },
        { photo_id: '9', rating: 0 },
      ],
    });
  });

  it('answers an empty lens group as an object', async () => {
    const { handler } = handlerWith(
      (action) =>
        (action === 'read_photo_metadata'
          ? records
          : {
              id: 'l',
              result: {
                data: {
                  photos: [
                    { photo_id: '7', lens_profile: [] },
                    { photo_id: '9', lens_profile: { enabled: false } },
                  ],
                },
              },
            }) as PluginResponse,
    );
    const envelope = envelopeOf(await handler('get_photo_metadata', { photo_ids: [7, 9], lens_profile: true }));
    expect((envelope.data as { photos: { lens_profile: unknown }[] }).photos[0].lens_profile).toEqual({});
  });
});
