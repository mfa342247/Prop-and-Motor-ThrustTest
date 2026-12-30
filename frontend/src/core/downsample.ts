import type { ThrustSample } from './types';

/**
 * Peak-preserving min-max bucket downsampling keeping chronological order.
 * Mirrors backend `downsample_series` so short 80 Hz thrust transients are never lost.
 */
export function downsampleSamples(samples: readonly ThrustSample[], maxPoints: number): ThrustSample[] {
  if (maxPoints < 1) {
    throw new Error('maxPoints must be >= 1');
  }
  const n = samples.length;
  if (n <= maxPoints) {
    return samples.slice();
  }

  let globalMinIdx = 0;
  let globalMaxIdx = 0;
  let globalMinVal = samples[0].thrust_g;
  let globalMaxVal = samples[0].thrust_g;

  for (let i = 1; i < n; i++) {
    const v = samples[i].thrust_g;
    if (v < globalMinVal) {
      globalMinVal = v;
      globalMinIdx = i;
    }
    if (v > globalMaxVal) {
      globalMaxVal = v;
      globalMaxIdx = i;
    }
  }

  if (maxPoints === 1) {
    return [samples[globalMaxIdx]];
  }
  if (maxPoints === 2) {
    const second = globalMaxIdx === 0 ? n - 1 : 0;
    return [globalMaxIdx, second].sort((a, b) => a - b).map((i) => samples[i]);
  }
  if (maxPoints === 3) {
    const set = new Set<number>([0, n - 1, globalMaxIdx]);
    if (set.size < 3) set.add(globalMinIdx);
    return Array.from(set).sort((a, b) => a - b).map((i) => samples[i]);
  }

  const selected = new Set<number>([0, n - 1]);
  const interiorCount = n - 2;
  const bucketCount = Math.floor((maxPoints - 2) / 2);

  for (let b = 0; b < bucketCount; b++) {
    const start = 1 + Math.floor((b * interiorCount) / bucketCount);
    const end = 1 + Math.floor(((b + 1) * interiorCount) / bucketCount);
    if (start >= end) continue;
    let minIdx = start;
    let maxIdx = start;
    let minVal = samples[start].thrust_g;
    let maxVal = samples[start].thrust_g;
    for (let i = start + 1; i < end; i++) {
      const v = samples[i].thrust_g;
      if (v < minVal) {
        minVal = v;
        minIdx = i;
      }
      if (v > maxVal) {
        maxVal = v;
        maxIdx = i;
      }
    }
    selected.add(minIdx);
    selected.add(maxIdx);
  }

  selected.add(globalMinIdx);
  selected.add(globalMaxIdx);

  return Array.from(selected)
    .sort((a, b) => a - b)
    .map((i) => samples[i]);
}
