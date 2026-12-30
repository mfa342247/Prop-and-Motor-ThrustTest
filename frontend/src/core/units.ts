import type { ThrustSample, ThrustUnit, TimeUnit } from './types';

/** Standard gravitational acceleration in m/s² (exact SI definition). */
export const G0 = 9.80665;

/** 1 gram-force in Newtons. */
export const GF_TO_N = 0.00980665;

/** 1 pound-force in grams-force (exact avoirdupois pound). */
export const LBF_IN_GF = 453.59237;

/** 1 ounce-force in grams-force (1/16 lbf). */
export const OZF_IN_GF = 28.349523125;

/** 1 pound-force in Newtons. */
export const LBF_IN_N = LBF_IN_GF * GF_TO_N;

export interface TimeUnitMeta {
  id: TimeUnit;
  symbol: string;
  label: string;
  decimals: number;
}

export interface ThrustUnitMeta {
  id: ThrustUnit;
  symbol: string;
  label: string;
  decimals: number;
}

export const TIME_UNITS: readonly TimeUnitMeta[] = [
  { id: 's', symbol: 's', label: 'Seconds', decimals: 2 },
  { id: 'ms', symbol: 'ms', label: 'Milliseconds', decimals: 0 },
];

export const THRUST_UNITS: readonly ThrustUnitMeta[] = [
  { id: 'n', symbol: 'N', label: 'Newtons', decimals: 2 },
  { id: 'kgf', symbol: 'kgf', label: 'Kilograms-force', decimals: 3 },
  { id: 'gf', symbol: 'gf', label: 'Grams-force', decimals: 1 },
  { id: 'lbf', symbol: 'lbf', label: 'Pounds-force', decimals: 2 },
  { id: 'ozf', symbol: 'ozf', label: 'Ounces-force', decimals: 1 },
  { id: 'mn', symbol: 'mN', label: 'Millinewtons', decimals: 0 },
];

export function getTimeUnitMeta(unit: TimeUnit): TimeUnitMeta {
  return TIME_UNITS.find((u) => u.id === unit) ?? TIME_UNITS[0];
}

export function getThrustUnitMeta(unit: ThrustUnit): ThrustUnitMeta {
  return THRUST_UNITS.find((u) => u.id === unit) ?? THRUST_UNITS[0];
}

export function convertTime(elapsedS: number, unit: TimeUnit): number {
  return unit === 'ms' ? elapsedS * 1000.0 : elapsedS;
}

export function timeToSeconds(value: number, unit: TimeUnit): number {
  return unit === 'ms' ? value / 1000.0 : value;
}

export function convertThrustFromGrams(thrustG: number, unit: ThrustUnit): number {
  switch (unit) {
    case 'n':
      return thrustG * GF_TO_N;
    case 'kgf':
      return thrustG / 1000.0;
    case 'gf':
      return thrustG;
    case 'lbf':
      return thrustG / LBF_IN_GF;
    case 'ozf':
      return thrustG / OZF_IN_GF;
    case 'mn':
      return thrustG * G0;
  }
}

export function thrustToGrams(value: number, unit: ThrustUnit): number {
  switch (unit) {
    case 'n':
      return value / GF_TO_N;
    case 'kgf':
      return value * 1000.0;
    case 'gf':
      return value;
    case 'lbf':
      return value * LBF_IN_GF;
    case 'ozf':
      return value * OZF_IN_GF;
    case 'mn':
      return value / G0;
  }
}

export function formatThrust(thrustG: number, unit: ThrustUnit, includeUnit = true): string {
  const meta = getThrustUnitMeta(unit);
  const val = convertThrustFromGrams(thrustG, unit);
  const formatted = Number.isFinite(val) ? val.toFixed(meta.decimals) : '0';
  return includeUnit ? `${formatted} ${meta.symbol}` : formatted;
}

export function formatTime(elapsedS: number, unit: TimeUnit, includeUnit = true): string {
  const meta = getTimeUnitMeta(unit);
  const val = convertTime(elapsedS, unit);
  const formatted = Number.isFinite(val) ? val.toFixed(meta.decimals) : '0';
  return includeUnit ? `${formatted} ${meta.symbol}` : formatted;
}

export function formatImpulse(impulseNs: number, unit: ThrustUnit): string {
  if (unit === 'lbf' || unit === 'ozf') {
    return `${(impulseNs / LBF_IN_N).toFixed(2)} lbf·s`;
  }
  return `${impulseNs.toFixed(2)} N·s`;
}

export interface ComputedRunStats {
  sampleCount: number;
  durationS: number;
  peakThrustG: number;
  peakElapsedS: number;
  minThrustG: number;
  avgThrustG: number;
  totalImpulseNs: number;
  stabilityRippleG: number;
}

export function computeRunStats(samples: readonly ThrustSample[]): ComputedRunStats {
  const n = samples.length;
  if (n === 0) {
    return {
      sampleCount: 0,
      durationS: 0,
      peakThrustG: 0,
      peakElapsedS: 0,
      minThrustG: 0,
      avgThrustG: 0,
      totalImpulseNs: 0,
      stabilityRippleG: 0,
    };
  }

  let peakThrustG = samples[0].thrust_g;
  let peakElapsedS = samples[0].elapsed_s;
  let minThrustG = samples[0].thrust_g;
  let sumG = samples[0].thrust_g;
  let impulseNs = 0;

  for (let i = 1; i < n; i++) {
    const prev = samples[i - 1];
    const curr = samples[i];
    sumG += curr.thrust_g;
    if (curr.thrust_g > peakThrustG) {
      peakThrustG = curr.thrust_g;
      peakElapsedS = curr.elapsed_s;
    }
    if (curr.thrust_g < minThrustG) {
      minThrustG = curr.thrust_g;
    }
    const dt = Math.max(0, curr.elapsed_s - prev.elapsed_s);
    const fPrevN = prev.thrust_g * GF_TO_N;
    const fCurrN = curr.thrust_g * GF_TO_N;
    impulseNs += 0.5 * (fPrevN + fCurrN) * dt;
  }

  const durationS = Math.max(0, samples[n - 1].elapsed_s - samples[0].elapsed_s);
  const windowSize = Math.min(25, n);
  const tailStart = n - windowSize;
  let tailMean = 0;
  for (let i = tailStart; i < n; i++) {
    tailMean += samples[i].thrust_g;
  }
  tailMean /= windowSize;
  let variance = 0;
  for (let i = tailStart; i < n; i++) {
    const d = samples[i].thrust_g - tailMean;
    variance += d * d;
  }
  const stabilityRippleG = Math.sqrt(variance / windowSize);

  return {
    sampleCount: n,
    durationS,
    peakThrustG,
    peakElapsedS,
    minThrustG,
    avgThrustG: sumG / n,
    totalImpulseNs: impulseNs,
    stabilityRippleG,
  };
}

/**
 * Generates familiar human-readable axis tick values (1, 2, 2.5, 5 × 10^k)
 * matching Apple HIG `charts.md` guidance.
 */
export function computeNiceTicks(min: number, max: number, targetCount = 6): number[] {
  if (!Number.isFinite(min) || !Number.isFinite(max)) {
    return [0];
  }
  if (min === max) {
    return [min];
  }
  const lo = Math.min(min, max);
  const hi = Math.max(min, max);
  const span = hi - lo;
  const rawStep = span / Math.max(2, targetCount - 1);
  const mag = Math.pow(10, Math.floor(Math.log10(rawStep)));
  const residual = rawStep / mag;

  let niceFactor = 1;
  if (residual > 5) niceFactor = 10;
  else if (residual > 2.5) niceFactor = 5;
  else if (residual > 2) niceFactor = 2.5;
  else if (residual > 1) niceFactor = 2;

  const step = niceFactor * mag;
  const start = Math.ceil(lo / step - 1e-9) * step;
  const ticks: number[] = [];
  for (let val = start; val <= hi + step * 1e-6; val += step) {
    const rounded = Math.abs(val) < step * 1e-9 ? 0 : Number(val.toPrecision(10));
    ticks.push(rounded);
  }
  return ticks;
}
