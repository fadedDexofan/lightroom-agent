import { describe, it, expect, afterEach, vi } from 'vitest';
import { waitUntil } from '../../src/bridge/wait-until.js';

describe('waitUntil', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('returns immediately when the predicate already holds', async () => {
    vi.useFakeTimers();

    expect(await waitUntil(() => true, 3_000, 50)).toBe(true);
    expect(vi.getTimerCount()).toBe(0);
  });

  it('returns true once the predicate flips before the deadline', async () => {
    vi.useFakeTimers();
    const start = Date.now();
    const held = waitUntil(() => Date.now() - start >= 150, 3_000, 50);

    await vi.advanceTimersByTimeAsync(150);

    expect(await held).toBe(true);
  });

  it('accepts a predicate its final poll sees after the deadline, at most one poll late', async () => {
    vi.useFakeTimers();
    const start = Date.now();
    const held = waitUntil(() => Date.now() - start >= 2, 1, 50);

    await vi.advanceTimersByTimeAsync(50);

    expect(await held).toBe(true);
    expect(Date.now() - start).toBe(50);
  });

  it('gives up at the deadline instead of waiting forever', async () => {
    vi.useFakeTimers();
    const start = Date.now();
    const held = waitUntil(() => false, 200, 50);

    await vi.advanceTimersByTimeAsync(200);

    expect(await held).toBe(false);
    expect(Date.now() - start).toBe(200);
  });
});
