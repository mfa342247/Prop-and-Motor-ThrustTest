import { describe, expect, it } from 'vitest';
import {
  G0,
  GF_TO_N,
  LBF_IN_GF,
  computeNiceTicks,
  computeRunStats,
  convertThrustFromGrams,
  convertTime,
  thrustToGrams,
} from '../core/units';
import { downsampleSamples } from '../core/downsample';
import type { ThrustSample } from '../core/types';

describe('units and physics conversions', () => {
  it('uses exact G0 = 9.80665 m/s^2 for force conversions', () => {
    expect(G0).toBe(9.80665);
    expect(convertThrustFromGrams(1000, 'n')).toBeCloseTo(9.80665, 8);
    expect(convertThrustFromGrams(1000, 'kgf')).toBeCloseTo(1, 8);
    expect(convertThrustFromGrams(1000, 'gf')).toBeCloseTo(1000, 8);
    expect(convertThrustFromGrams(LBF_IN_GF, 'lbf')).toBeCloseTo(1, 8);
    expect(convertThrustFromGrams(LBF_IN_GF, 'ozf')).toBeCloseTo(16, 8);
    expect(convertThrustFromGrams(100, 'mn')).toBeCloseTo(980.665, 8);

    // Round-trip
    for (const unit of ['n', 'kgf', 'gf', 'lbf', 'ozf', 'mn'] as const) {
      const converted = convertThrustFromGrams(750, unit);
      expect(thrustToGrams(converted, unit)).toBeCloseTo(750, 6);
    }
  });

  it('converts time units between seconds and milliseconds', () => {
    expect(convertTime(1.25, 's')).toBe(1.25);
    expect(convertTime(1.25, 'ms')).toBe(1250);
  });

  it('computes trapezoidal impulse and peak/mean stats accurately', () => {
    const samples: ThrustSample[] = [
      { seq: 0, device_id: 'sim', device_ms: 0, elapsed_s: 0, server_ts: 0, raw: 0, thrust_g: 0 },
      { seq: 1, device_id: 'sim', device_ms: 2000, elapsed_s: 2, server_ts: 2, raw: 0, thrust_g: 4 / GF_TO_N },
      { seq: 2, device_id: 'sim', device_ms: 4000, elapsed_s: 4, server_ts: 4, raw: 0, thrust_g: 0 },
    ];
    const stats = computeRunStats(samples);
    expect(stats.durationS).toBe(4);
    expect(stats.totalImpulseNs).toBeCloseTo(8.0, 6);
    expect(stats.peakElapsedS).toBe(2);
    expect(stats.peakThrustG).toBeCloseTo(4 / GF_TO_N, 6);
  });

  it('produces clean human-readable axis ticks', () => {
    const ticks = computeNiceTicks(0, 12.4, 6);
    expect(ticks.length).toBeGreaterThanOrEqual(4);
    expect(ticks[0]).toBe(0);
    expect(ticks[ticks.length - 1]).toBeGreaterThanOrEqual(10);
    expect(ticks[ticks.length - 1]).toBeLessThanOrEqual(12.4);
  });

  it('preserves global peak and endpoints when downsampling', () => {
    const series: ThrustSample[] = Array.from({ length: 500 }, (_, i) => ({
      seq: i,
      device_id: 'sim',
      device_ms: i * 20,
      elapsed_s: i * 0.02,
      server_ts: i * 0.02,
      raw: i,
      thrust_g: 200 + Math.sin(i / 10) * 50,
    }));
    series[187].thrust_g = 2450.5;
    const reduced = downsampleSamples(series, 40);
    expect(reduced.length).toBeLessThanOrEqual(40);
    expect(reduced[0]).toBe(series[0]);
    expect(reduced[reduced.length - 1]).toBe(series[series.length - 1]);
    expect(Math.max(...reduced.map((s) => s.thrust_g))).toBe(2450.5);
  });
});
