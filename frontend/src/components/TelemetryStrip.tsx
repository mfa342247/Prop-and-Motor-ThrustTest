import React from 'react';
import type { ThrustSample, ThrustUnit, TimeUnit } from '../core/types';
import {
  formatImpulse,
  formatThrust,
  formatTime,
  type ComputedRunStats,
} from '../core/units';

interface TelemetryStripProps {
  mode: 'live' | 'recording' | 'review';
  stats: ComputedRunStats;
  currentSample: ThrustSample | null;
  hoveredSample: ThrustSample | null;
  timeUnit: TimeUnit;
  thrustUnit: ThrustUnit;
}

export const TelemetryStrip: React.FC<TelemetryStripProps> = ({
  mode,
  stats,
  currentSample,
  hoveredSample,
  timeUnit,
  thrustUnit,
}) => {
  const primarySample = hoveredSample ?? currentSample;
  const primaryLabel =
    hoveredSample !== null
      ? `Cursor @ ${formatTime(hoveredSample.elapsed_s, timeUnit)}`
      : mode === 'review'
        ? 'Final sample'
        : 'Live thrust';

  const primaryThrust = primarySample
    ? formatThrust(primarySample.thrust_g, thrustUnit)
    : formatThrust(0, thrustUnit);

  const primarySub = primarySample
    ? `Raw ADC ${primarySample.raw.toLocaleString()}`
    : 'No signal';

  return (
    <section className="telemetry-strip" aria-label="Thrust telemetry summary">
      <div className="stat-card">
        <div className="stat-label">
          <span>{primaryLabel}</span>
        </div>
        <div className="stat-value primary">{primaryThrust}</div>
        <div className="stat-sub">{primarySub}</div>
      </div>

      <div className="stat-card">
        <div className="stat-label">
          <span>Peak thrust</span>
        </div>
        <div className="stat-value">{formatThrust(stats.peakThrustG, thrustUnit)}</div>
        <div className="stat-sub">
          {stats.sampleCount > 0 ? `@ ${formatTime(stats.peakElapsedS, timeUnit)}` : 'Waiting for samples'}
        </div>
      </div>

      <div className="stat-card">
        <div className="stat-label">
          <span>Mean thrust</span>
        </div>
        <div className="stat-value">{formatThrust(stats.avgThrustG, thrustUnit)}</div>
        <div className="stat-sub">
          {stats.sampleCount > 0 ? `Min ${formatThrust(stats.minThrustG, thrustUnit)}` : '—'}
        </div>
      </div>

      <div className="stat-card">
        <div className="stat-label">
          <span>Total impulse</span>
        </div>
        <div className="stat-value">{formatImpulse(stats.totalImpulseNs, thrustUnit)}</div>
        <div className="stat-sub">
          {formatTime(stats.durationS, timeUnit)} · {stats.sampleCount.toLocaleString()} samples
        </div>
      </div>
    </section>
  );
};
