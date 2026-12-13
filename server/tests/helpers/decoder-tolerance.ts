import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { expect } from 'vitest';
import type { fullResolutionMeasures, measures } from '../../src/catalog/image-measures.js';
import { readJpegHeader } from '../../src/export/rendered-image.js';

type Measures = Omit<Awaited<ReturnType<typeof measures>>[number], 'colourfulness' | 'log_average_lightness'>;
type FullResolution = Omit<
  Awaited<ReturnType<typeof fullResolutionMeasures>>[number],
  'colourfulness' | 'log_average_lightness'
>;

export const F11 = { luma: 0.04, channel: 0.06, clipping: 0.001, cast: 0.1 };
export const BLOWN_SATURATED_420_CLIPPING = 0.003;

export const decodeFixture = (name: string) =>
  fileURLToPath(new URL(`../../../measure-image/fixtures/${name}`, import.meta.url));

export const LIBJPEG_TURBO = JSON.parse(readFileSync(decodeFixture('references.json'), 'utf8')) as {
  decoder: string;
  command: string;
  fixtures: Record<string, Measures & { full_resolution: FullResolution }>;
};

const l1 = (got: number[], want: number[]) => got.reduce((total, share, bin) => total + Math.abs(share - want[bin]), 0);

export function blownSaturated420(bytes: Buffer, reference: Measures): boolean {
  const sampling = readJpegHeader(bytes).frame?.sampling ?? [];
  const subsampled =
    sampling.length === 3 &&
    sampling[0].h === 2 &&
    sampling[0].v === 2 &&
    sampling.slice(1).every(({ h, v }) => h === 1 && v === 1);
  const channels = Object.values(reference.channels);
  return (
    subsampled &&
    channels.some((channel) => channel.fraction_at_255 > 0) &&
    channels.some((channel) => channel.fraction_at_0 > 0)
  );
}

export function expectWithinDecoderTolerance(actual: Measures, expected: Measures, clipping = F11.clipping) {
  expect(l1(actual.histogram, expected.histogram)).toBeLessThanOrEqual(F11.luma);
  for (const name of ['red', 'green', 'blue'] as const) {
    const [got, want] = [actual.channels[name], expected.channels[name]];
    expect(l1(got.histogram, want.histogram)).toBeLessThanOrEqual(F11.channel);
    expect(Math.abs(got.fraction_at_0 - want.fraction_at_0)).toBeLessThanOrEqual(clipping);
    expect(Math.abs(got.fraction_at_255 - want.fraction_at_255)).toBeLessThanOrEqual(clipping);
  }
  expect(actual.cast.a === null).toBe(expected.cast.a === null);
  if (actual.cast.a !== null && expected.cast.a !== null && actual.cast.b !== null && expected.cast.b !== null) {
    expect(Math.abs(actual.cast.a - expected.cast.a)).toBeLessThanOrEqual(F11.cast);
    expect(Math.abs(actual.cast.b - expected.cast.b)).toBeLessThanOrEqual(F11.cast);
  }
}

export function expectFixtureWithinDecoderTolerance(name: string, actual: Measures) {
  const reference = LIBJPEG_TURBO.fixtures[name];
  const bytes = readFileSync(decodeFixture(name));
  expectWithinDecoderTolerance(
    actual,
    reference,
    blownSaturated420(bytes, reference) ? BLOWN_SATURATED_420_CLIPPING : F11.clipping,
  );
}

export const LIGHTNESS_BIN = 0.1;
export const NATIVE_CLIPPING = 0.003;

export function expectFullResolutionWithinDecoderTolerance(name: string, actual: FullResolution) {
  const reference = LIBJPEG_TURBO.fixtures[name];
  const { lightness_percentiles: percentiles, ...fractions } = reference.full_resolution;
  for (const [key, want] of Object.entries(fractions)) {
    expect(Math.abs(actual[key as keyof typeof fractions] - want), key).toBeLessThanOrEqual(NATIVE_CLIPPING);
  }
  for (const [key, want] of Object.entries(percentiles)) {
    expect(Math.abs(actual.lightness_percentiles[key as keyof typeof percentiles] - want), key).toBeLessThanOrEqual(
      LIGHTNESS_BIN + 1e-9,
    );
  }
}
