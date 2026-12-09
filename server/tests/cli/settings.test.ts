import { describe, expect, it } from 'vitest';
import { parseBooleanSetting } from '../../src/cli/settings.js';

describe.each([
  ['LIGHTROOM_AGENT_READ_ONLY', false],
  ['LIGHTROOM_AGENT_SERVE_SKILL', true],
])('boolean setting %s', (name, fallback) => {
  it.each([undefined, '', '   ', '\t\n'])('takes its default for %o', (raw) => {
    expect(parseBooleanSetting(name, raw, fallback)).toBe(fallback);
  });
  it.each(['false', '0', ' false '])('is off for %o', (raw) => {
    expect(parseBooleanSetting(name, raw, fallback)).toBe(false);
  });
  it.each(['true', '1', ' true ', '\t1\n'])('is on for %o', (raw) => {
    expect(parseBooleanSetting(name, raw, fallback)).toBe(true);
  });
  it.each(['TRUE', 'False', 'yes', '2', 'true,false', '${user_config.read_only}'])(
    'rejects %s with accepted values',
    (raw) => {
      expect(() => parseBooleanSetting(name, raw, fallback)).toThrow(
        `${name} has invalid value "${raw.trim()}". Accepted values: true, 1, false, 0; unset or empty means ${fallback}.`,
      );
    },
  );
});
