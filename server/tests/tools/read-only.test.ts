import { describe, expect, it } from 'vitest';
import { parseReadOnly } from '../../src/tools/read-only.js';

describe('read-only parser', () => {
  it.each([undefined, '', '   ', '\t\n', 'false', '0', ' false '])('disables for %o', (raw) => {
    expect(parseReadOnly(raw)).toBe(false);
  });
  it.each(['true', '1', ' true ', '\t1\n'])('enables for %o', (raw) => {
    expect(parseReadOnly(raw)).toBe(true);
  });
  it.each(['TRUE', 'False', 'yes', '2', 'true,false', '${user_config.read_only}'])(
    'rejects %s with accepted values',
    (raw) => {
      expect(() => parseReadOnly(raw)).toThrow('LIGHTROOM_AGENT_READ_ONLY');
      expect(() => parseReadOnly(raw)).toThrow('Accepted values: true, 1, false, 0');
    },
  );
});
