import { describe, it, expect, vi } from 'vitest';
import { dataOf, envelopeOf } from '../helpers/envelope.js';
import { createCallToolHandler } from '../../src/tools/tool-handler.js';
import type { PluginResponse } from '../../src/bridge/dispatcher.js';
import { jpegOfPixels, midGreyJpeg } from '../helpers/jpeg.js';
import { png } from '../helpers/reference-files.js';

function image(reverse = false) {
  return png(90, 80, (x) => {
    const level = reverse ? 250 - x * 2 : x * 2;
    return [level, level, level];
  }).toString('base64');
}
const forward = image(),
  reversed = image(true);
function preview(id: number, time: number = id, data = forward): PluginResponse {
  return {
    id: 'test',
    result: {
      data: {
        photo_id: String(id),
        capture_seconds: time,
        capture_time: new Date(Date.UTC(2016, 2, 13, 15, 0, time)).toISOString().slice(0, 19),
        image: { mime_type: 'image/jpeg', data },
      },
    },
  };
}
function failed(id: number, reason: string): PluginResponse {
  return { id: 'test', result: { failed: [{ photo_id: String(id), reason }] } };
}
function handler(call: (action: string, args: unknown, timeoutMs?: number) => Promise<PluginResponse>) {
  return createCallToolHandler({ admitted: () => 0, dispatcher: { call } });
}
interface Result {
  groups: { photo_ids: string[] }[];
  photos: { photo_id: string; capture_time: string }[];
}

function quarterLevelCells(quarter: boolean) {
  const [width, height] = [144, 128];
  const data = new Uint8Array(width * height * 4);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const darker = quarter && Math.floor(x / 16) % 2 === 1 && x % 16 < 8 && y % 16 < 8;
      data.set([darker ? 127 : 128, darker ? 127 : 128, darker ? 127 : 128, 255], (y * width + x) * 4);
    }
  }
  return jpegOfPixels({ width, height, data });
}

describe('duplicate groups', () => {
  it.each([
    { distance: 31, grouped: false },
    { distance: 32, grouped: true },
  ])(
    'hashes cells a quarter level apart as different: two JPEGs 32 bits apart group at max_hamming_distance $distance: $grouped',
    async ({ distance, grouped }) => {
      const [alternating, flat] = (await Promise.all([quarterLevelCells(true), quarterLevelCells(false)])).map((jpeg) =>
        jpeg.toString('base64'),
      );
      const response = await handler(async (_action, args) => {
        const id = Number((args as { photo_ids: unknown[] }).photo_ids[0]);
        return preview(id, 1, id === 1 ? alternating : flat);
      })('find_duplicate_groups', { photo_ids: [1, 2], max_hamming_distance: distance });

      expect((dataOf(response) as Result).groups).toEqual(grouped ? [{ photo_ids: ['1', '2'] }] : []);
    },
  );

  it('hashes a preview far larger than its 9 by 8 cells', async () => {
    const full = midGreyJpeg(2400, 1600).toString('base64');
    const call = handler(async (_action, args) => preview((args as { photo_ids: number[] }).photo_ids[0], 1, full));
    const response = await call('find_duplicate_groups', { photo_ids: [1] });
    expect(envelopeOf(response).failed).toBeUndefined();
    expect((dataOf(response) as Result).photos).toEqual([{ photo_id: '1', capture_time: '2016-03-13T15:00:01' }]);
  });

  it('signals require both nearby capture time and similar content', async () => {
    const call = handler(async (action, args) => {
      expect(action).toBe('render_duplicate_preview');
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      return preview(id, id === 3 ? 600 : id, id === 4 ? reversed : forward);
    });
    const response = await call('find_duplicate_groups', { photo_ids: [1, 2, 3, 4] });
    const result = dataOf(response) as Result;
    expect(envelopeOf(response).outcome).toBe('done');
    expect(result.groups).toEqual([{ photo_ids: ['1', '2'] }]);
    expect(result.photos[0]).toEqual({ photo_id: '1', capture_time: '2016-03-13T15:00:01' });
    expect(response.content).toHaveLength(1);
  });

  it('lists failed previews and invalid JPEGs as failed and unknown photos as not_found', async () => {
    const call = handler(async (_action, args) => {
      const id = (args as { photo_ids: (number | string)[] }).photo_ids[0];
      if (id === 2) return failed(2, 'Preview failed');
      if (id === '/missing.jpg') return { id: 'test', result: { not_found: [id] } };
      return preview(Number(id), 1, id === 4 ? 'broken' : forward);
    });
    const response = await call('find_duplicate_groups', { photo_ids: [1, 2, 4, 5, '/missing.jpg'] });
    const envelope = envelopeOf(response);
    expect(envelope.outcome).toBe('partial');
    expect((envelope.data as Result).groups).toEqual([{ photo_ids: ['1', '5'] }]);
    expect(envelope.failed).toEqual([
      { photo_id: '2', reason: 'Preview failed' },
      { photo_id: '4', reason: expect.any(String) as unknown },
    ]);
    expect(envelope.not_found).toEqual(['/missing.jpg']);
    expect(envelope.remaining).toBeUndefined();
  });

  it('limits reject more than 100 ids before dispatch', async () => {
    const dispatch = vi.fn(async () => preview(1));
    const response = await handler(dispatch)('find_duplicate_groups', { photo_ids: Array<number>(101).fill(1) });
    expect(response.isError).toBe(true);
    expect(response.content[0].text).toMatch(/100/);
    expect(dispatch).not.toHaveBeenCalled();
  });

  it('keeps the groups found when the plug-in call itself fails, leaving that frame and the rest remaining', async () => {
    const call = handler(async (_action, args) => {
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      if (id === 3) throw new Error('Plugin request timed out');
      return preview(id);
    });
    const envelope = envelopeOf(await call('find_duplicate_groups', { photo_ids: [1, 2, 3, 4] }));
    expect((envelope.data as Result).groups).toEqual([{ photo_ids: ['1', '2'] }]);
    expect(envelope.remaining).toEqual([3, 4]);
    expect(envelope.error).toContain('Plugin request timed out');
    expect(envelope.warnings).toBeUndefined();
  });

  it('lists remaining inputs as given, repeats included, and renders a photo once after its path', async () => {
    const sent: unknown[] = [];
    const call = handler(async (_action, args) => {
      const input = (args as { photo_ids: (number | string)[] }).photo_ids[0];
      sent.push(input);
      if (input === 3) throw new Error('Plugin request timed out');
      return preview(input === '/a.jpg' ? 1 : Number(input));
    });
    const envelope = envelopeOf(await call('find_duplicate_groups', { photo_ids: ['/a.jpg', 1, 2, 3, 3, 2] }));
    expect(sent).toEqual(['/a.jpg', 2, 3]);
    expect(envelope.remaining).toEqual([3, 3, 2]);
  });

  it('duplicate_groups_report_capture_time_as_iso_text: photos carry capture_time as get_photo_metadata reads it, groups and remaining unchanged', async () => {
    const times: Record<number, { seconds: number; iso: string }> = {
      1: { seconds: 100, iso: '2016-03-13T15:03:39' },
      2: { seconds: 102, iso: '2016-03-13T15:03:41.25+01:00' },
      3: { seconds: 900, iso: '2016-03-13T15:16:59' },
    };
    const call = handler(async (action, args) => {
      const ids = (args as { photo_ids: number[] }).photo_ids;
      if (action === 'read_photo_metadata') {
        const photos = ids.map((id) => ({ photo_id: String(id), capture_time: times[id].iso }));
        return { id: 'test', result: { data: { photos } } };
      }
      const id = ids[0];
      if (id === 4) throw new Error('Plugin request timed out');
      const { seconds, iso } = times[id];
      const image = { mime_type: 'image/jpeg', data: forward };
      return {
        id: 'test',
        result: { data: { photo_id: String(id), capture_seconds: seconds, capture_time: iso, image } },
      };
    });
    const grouped = envelopeOf(await call('find_duplicate_groups', { photo_ids: [1, 2, 3, 4] }));
    const metadata = dataOf(await call('get_photo_metadata', { photo_ids: [1, 2, 3] })) as Pick<Result, 'photos'>;
    expect((grouped.data as Result).photos).toEqual(metadata.photos);
    expect((grouped.data as Result).groups).toEqual([{ photo_ids: ['1', '2'] }]);
    expect(grouped.remaining).toEqual([4]);
  });

  it('deduplicates ids and applies inclusive caller thresholds to every pair', async () => {
    const call = handler(async (_action, args) => {
      const id = (args as { photo_ids: number[] }).photo_ids[0];
      return preview(id, (id - 1) * 5);
    });
    const response = await call('find_duplicate_groups', {
      photo_ids: [1, 1, 2, 3],
      time_window_seconds: 5,
      max_hamming_distance: 0,
    });
    const result = dataOf(response) as Result;
    expect(result.groups).toEqual([{ photo_ids: ['1', '2'] }]);
    expect(result.photos.map((photo) => photo.photo_id)).toEqual(['1', '2', '3']);
  });
});
