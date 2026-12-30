import React, { useEffect, useMemo, useRef, useState } from 'react';
import { RotateCcw } from 'lucide-react';
import { downsampleSamples } from '../core/downsample';
import { projectMomentum, rubberband, stepSpring, type SpringState } from '../core/spring';
import type { LoadedGraphDocument, ThrustSample, ThrustUnit, TimeUnit } from '../core/types';
import {
  computeNiceTicks,
  convertThrustFromGrams,
  convertTime,
  formatThrust,
  formatTime,
  getThrustUnitMeta,
  getTimeUnitMeta,
} from '../core/units';

interface ThrustChartProps {
  mode: 'live' | 'recording' | 'review';
  samples: readonly ThrustSample[];
  comparisonDoc: LoadedGraphDocument | null;
  timeUnit: TimeUnit;
  thrustUnit: ThrustUnit;
  liveWindowSec: number;
  onChangeLiveWindowSec: (sec: number) => void;
  onHoverSample: (sample: ThrustSample | null) => void;
  domainS: [number, number] | null;
  onChangeDomainS: (domain: [number, number] | null) => void;
  onOpenFile: () => void;
  onOpenRigSetup: () => void;
}

const PAD = { top: 24, right: 24, bottom: 48, left: 72 };

function findNearestByElapsed(samples: readonly ThrustSample[], targetS: number): ThrustSample | null {
  const n = samples.length;
  if (n === 0) return null;
  let lo = 0;
  let hi = n - 1;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (samples[mid].elapsed_s < targetS) lo = mid + 1;
    else hi = mid;
  }
  if (lo > 0 && Math.abs(samples[lo - 1].elapsed_s - targetS) < Math.abs(samples[lo].elapsed_s - targetS)) {
    return samples[lo - 1];
  }
  return samples[lo];
}

export const ThrustChart: React.FC<ThrustChartProps> = ({
  mode,
  samples,
  comparisonDoc,
  timeUnit,
  thrustUnit,
  liveWindowSec,
  onChangeLiveWindowSec,
  onHoverSample,
  domainS,
  onChangeDomainS,
  onOpenFile,
  onOpenRigSetup,
}) => {
  const stageRef = useRef<HTMLDivElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const [size, setSize] = useState<{ width: number; height: number }>({ width: 800, height: 420 });
  const [hoverIdx, setHoverIdx] = useState<number | null>(null);
  const [hoverClient, setHoverClient] = useState<{ x: number; y: number } | null>(null);

  const springX0 = useRef<SpringState>({ value: 0, velocity: 0 });
  const springX1 = useRef<SpringState>({ value: 10, velocity: 0 });
  const springYMin = useRef<SpringState>({ value: 0, velocity: 0 });
  const springYMax = useRef<SpringState>({ value: 10, velocity: 0 });
  const yInitialized = useRef(false);
  const xInitialized = useRef(false);

  const dragRef = useRef<{
    pointerId: number;
    startX: number;
    startDomain: [number, number];
    history: Array<{ x: number; t: number }>;
  } | null>(null);

  // Compute full data bounds in seconds
  const fullDomainS = useMemo<[number, number]>(() => {
    if (samples.length === 0) return [0, mode === 'live' ? liveWindowSec : 10];
    const first = samples[0].elapsed_s;
    const last = samples[samples.length - 1].elapsed_s;
    if (mode === 'live') {
      const end = Math.max(first + 1, last);
      const start = Math.max(first, end - liveWindowSec);
      return [start, Math.max(start + liveWindowSec, end)];
    }
    if (mode === 'recording') {
      return [0, Math.max(5, last * 1.05)];
    }
    const compLast = comparisonDoc?.samples.length
      ? comparisonDoc.samples[comparisonDoc.samples.length - 1].elapsed_s
      : 0;
    const end = Math.max(first + 0.1, last, compLast);
    return [first, end];
  }, [samples, comparisonDoc, mode, liveWindowSec]);

  const activeDomainS = domainS ?? fullDomainS;

  // Observe container size
  useEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    const ro = new ResizeObserver((entries) => {
      const rect = entries[0]?.contentRect;
      if (rect && rect.width > 0 && rect.height > 0) {
        setSize({ width: rect.width, height: rect.height });
      }
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // Downsample for crisp 60fps canvas rendering
  const visiblePrimary = useMemo(() => {
    const [d0, d1] = activeDomainS;
    const filtered = samples.filter((s) => s.elapsed_s >= d0 - 0.5 && s.elapsed_s <= d1 + 0.5);
    return downsampleSamples(filtered.length > 0 ? filtered : samples, 2400);
  }, [samples, activeDomainS]);

  const visibleCompare = useMemo(() => {
    if (!comparisonDoc) return [];
    const [d0, d1] = activeDomainS;
    const filtered = comparisonDoc.samples.filter((s) => s.elapsed_s >= d0 - 0.5 && s.elapsed_s <= d1 + 0.5);
    return downsampleSamples(filtered.length > 0 ? filtered : comparisonDoc.samples, 2400);
  }, [comparisonDoc, activeDomainS]);

  // Target Y range in active thrust unit
  const targetYRange = useMemo<[number, number]>(() => {
    const all = [...visiblePrimary, ...visibleCompare];
    if (all.length === 0) {
      return [0, convertThrustFromGrams(1000, thrustUnit)];
    }
    let minV = 0;
    let maxV = convertThrustFromGrams(100, thrustUnit);
    for (const s of all) {
      const v = convertThrustFromGrams(s.thrust_g, thrustUnit);
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }
    const span = Math.max(1e-6, maxV - minV);
    const yLo = minV < 0 ? minV - span * 0.08 : 0;
    const yHi = maxV + span * 0.12;
    return [yLo, yHi];
  }, [visiblePrimary, visibleCompare, thrustUnit]);

  // Main render + spring animation loop
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (!xInitialized.current || mode !== 'review' || reducedMotion) {
      springX0.current = { value: activeDomainS[0], velocity: 0 };
      springX1.current = { value: activeDomainS[1], velocity: 0 };
      xInitialized.current = true;
    }
    if (!yInitialized.current || reducedMotion) {
      springYMin.current = { value: targetYRange[0], velocity: 0 };
      springYMax.current = { value: targetYRange[1], velocity: 0 };
      yInitialized.current = true;
    }

    let rafId = 0;
    let lastTs = performance.now();

    const drawFrame = (now: number) => {
      const dt = Math.min(0.05, (now - lastTs) / 1000);
      lastTs = now;

      if (!reducedMotion && !dragRef.current) {
        springX0.current = stepSpring(springX0.current, activeDomainS[0], dt, { damping: 1.0, response: 0.25 });
        springX1.current = stepSpring(springX1.current, activeDomainS[1], dt, { damping: 1.0, response: 0.25 });
        springYMin.current = stepSpring(springYMin.current, targetYRange[0], dt, { damping: 1.0, response: 0.28 });
        springYMax.current = stepSpring(springYMax.current, targetYRange[1], dt, { damping: 1.0, response: 0.28 });
      } else {
        springX0.current.value = activeDomainS[0];
        springX1.current.value = activeDomainS[1];
        springYMin.current.value = targetYRange[0];
        springYMax.current.value = targetYRange[1];
      }

      const x0 = springX0.current.value;
      const x1 = Math.max(x0 + 1e-4, springX1.current.value);
      const yMin = springYMin.current.value;
      const yMax = Math.max(yMin + 1e-6, springYMax.current.value);

      const dpr = window.devicePixelRatio || 1;
      const w = size.width;
      const h = size.height;
      if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
        canvas.width = Math.round(w * dpr);
        canvas.height = Math.round(h * dpr);
      }
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, w, h);

      const plotW = Math.max(40, w - PAD.left - PAD.right);
      const plotH = Math.max(40, h - PAD.top - PAD.bottom);

      const styles = getComputedStyle(document.documentElement);
      const cGrid = styles.getPropertyValue('--border-hairline').trim() || 'rgba(0,0,0,0.08)';
      const cAxis = styles.getPropertyValue('--border-strong').trim() || 'rgba(0,0,0,0.18)';
      const cMuted = styles.getPropertyValue('--text-muted').trim() || '#6b6b70';
      const cSecondary = styles.getPropertyValue('--text-secondary').trim() || '#525252';
      const cAccent = styles.getPropertyValue('--accent').trim() || '#c84317';
      const cAccentSoft = styles.getPropertyValue('--accent-soft').trim() || 'rgba(200,67,23,0.12)';
      const cCompare = styles.getPropertyValue('--compare-trace').trim() || '#6b6b70';
      const cCard = styles.getPropertyValue('--bg-card').trim() || '#ffffff';

      const xMinUnit = convertTime(x0, timeUnit);
      const xMaxUnit = convertTime(x1, timeUnit);
      const xTicks = computeNiceTicks(xMinUnit, xMaxUnit, Math.max(4, Math.floor(plotW / 120)));
      const yTicks = computeNiceTicks(yMin, yMax, Math.max(4, Math.floor(plotH / 70)));

      const mapX = (s: number) => PAD.left + ((s - x0) / (x1 - x0)) * plotW;
      const mapY = (g: number) => {
        const val = convertThrustFromGrams(g, thrustUnit);
        return PAD.top + plotH - ((val - yMin) / (yMax - yMin)) * plotH;
      };

      const tMeta = getTimeUnitMeta(timeUnit);
      const yMeta = getThrustUnitMeta(thrustUnit);

      // Grid & Labels
      ctx.font = '11px ui-monospace, SFMono-Regular, Menlo, monospace';
      ctx.lineWidth = 1;

      for (const tick of yTicks) {
        const py = PAD.top + plotH - ((tick - yMin) / (yMax - yMin)) * plotH;
        if (py < PAD.top - 1 || py > PAD.top + plotH + 1) continue;
        ctx.strokeStyle = tick === 0 ? cAxis : cGrid;
        ctx.beginPath();
        ctx.moveTo(PAD.left, Math.round(py) + 0.5);
        ctx.lineTo(PAD.left + plotW, Math.round(py) + 0.5);
        ctx.stroke();

        ctx.fillStyle = cMuted;
        ctx.textAlign = 'right';
        ctx.textBaseline = 'middle';
        ctx.fillText(tick.toFixed(yMeta.decimals), PAD.left - 10, py);
      }

      for (const tick of xTicks) {
        const px = PAD.left + ((tick - xMinUnit) / (xMaxUnit - xMinUnit)) * plotW;
        if (px < PAD.left - 1 || px > PAD.left + plotW + 1) continue;
        ctx.strokeStyle = cGrid;
        ctx.beginPath();
        ctx.moveTo(Math.round(px) + 0.5, PAD.top);
        ctx.lineTo(Math.round(px) + 0.5, PAD.top + plotH);
        ctx.stroke();

        ctx.fillStyle = cMuted;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'top';
        ctx.fillText(tick.toFixed(tMeta.decimals), px, PAD.top + plotH + 8);
      }

      // Axis titles
      ctx.font = '11px -apple-system, BlinkMacSystemFont, sans-serif';
      ctx.fillStyle = cSecondary;
      ctx.textAlign = 'center';
      ctx.textBaseline = 'bottom';
      ctx.fillText(`Time since start (${tMeta.symbol})`, PAD.left + plotW / 2, h - 6);

      ctx.save();
      ctx.translate(16, PAD.top + plotH / 2);
      ctx.rotate(-Math.PI / 2);
      ctx.textAlign = 'center';
      ctx.textBaseline = 'top';
      ctx.fillText(`Thrust (${yMeta.symbol})`, 0, 0);
      ctx.restore();

      // Clip plot area
      ctx.save();
      ctx.beginPath();
      ctx.rect(PAD.left, PAD.top, plotW, plotH);
      ctx.clip();

      // Comparison trace (dashed neutral line)
      if (visibleCompare.length > 1) {
        ctx.save();
        ctx.strokeStyle = cCompare;
        ctx.lineWidth = 1.75;
        ctx.setLineDash([6, 4]);
        ctx.beginPath();
        visibleCompare.forEach((pt, idx) => {
          const px = mapX(pt.elapsed_s);
          const py = mapY(pt.thrust_g);
          if (idx === 0) ctx.moveTo(px, py);
          else ctx.lineTo(px, py);
        });
        ctx.stroke();
        ctx.restore();
      }

      // Primary trace + subtle single-hue fill
      if (visiblePrimary.length > 1) {
        const basePy = Math.min(PAD.top + plotH, Math.max(PAD.top, mapY(0)));
        ctx.fillStyle = cAccentSoft;
        ctx.beginPath();
        ctx.moveTo(mapX(visiblePrimary[0].elapsed_s), basePy);
        for (const pt of visiblePrimary) {
          ctx.lineTo(mapX(pt.elapsed_s), mapY(pt.thrust_g));
        }
        ctx.lineTo(mapX(visiblePrimary[visiblePrimary.length - 1].elapsed_s), basePy);
        ctx.closePath();
        ctx.fill();

        ctx.strokeStyle = cAccent;
        ctx.lineWidth = 2;
        ctx.lineJoin = 'round';
        ctx.lineCap = 'round';
        ctx.beginPath();
        visiblePrimary.forEach((pt, idx) => {
          const px = mapX(pt.elapsed_s);
          const py = mapY(pt.thrust_g);
          if (idx === 0) ctx.moveTo(px, py);
          else ctx.lineTo(px, py);
        });
        ctx.stroke();
      }

      // Crosshair & active sample dot
      if (hoverIdx !== null && samples[hoverIdx]) {
        const pt = samples[hoverIdx];
        const px = mapX(pt.elapsed_s);
        const py = mapY(pt.thrust_g);
        ctx.strokeStyle = cAxis;
        ctx.lineWidth = 1;
        ctx.setLineDash([3, 3]);
        ctx.beginPath();
        ctx.moveTo(px, PAD.top);
        ctx.lineTo(px, PAD.top + plotH);
        ctx.stroke();
        ctx.setLineDash([]);

        ctx.fillStyle = cAccent;
        ctx.strokeStyle = cCard;
        ctx.lineWidth = 2;
        ctx.beginPath();
        ctx.arc(px, py, 4.5, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }

      ctx.restore();

      // Plot frame border
      ctx.strokeStyle = cAxis;
      ctx.lineWidth = 1;
      ctx.strokeRect(PAD.left + 0.5, PAD.top + 0.5, plotW - 1, plotH - 1);

      const settling =
        !reducedMotion &&
        (Math.abs(springX0.current.value - activeDomainS[0]) > 1e-4 ||
          Math.abs(springX1.current.value - activeDomainS[1]) > 1e-4 ||
          Math.abs(springYMin.current.value - targetYRange[0]) > 1e-4 ||
          Math.abs(springYMax.current.value - targetYRange[1]) > 1e-4);

      if (settling) {
        rafId = requestAnimationFrame(drawFrame);
      }
    };

    rafId = requestAnimationFrame(drawFrame);
    return () => cancelAnimationFrame(rafId);
  }, [size, visiblePrimary, visibleCompare, activeDomainS, targetYRange, timeUnit, thrustUnit, hoverIdx, samples, mode]);

  const updateHoverFromClientX = (clientX: number, clientY: number) => {
    const el = stageRef.current;
    if (!el || samples.length === 0) return;
    const rect = el.getBoundingClientRect();
    const relX = clientX - rect.left;
    const plotW = Math.max(40, rect.width - PAD.left - PAD.right);
    if (relX < PAD.left || relX > PAD.left + plotW) {
      setHoverIdx(null);
      setHoverClient(null);
      onHoverSample(null);
      return;
    }
    const frac = (relX - PAD.left) / plotW;
    const targetS = activeDomainS[0] + frac * (activeDomainS[1] - activeDomainS[0]);
    const nearest = findNearestByElapsed(samples, targetS);
    if (nearest) {
      const idx = samples.indexOf(nearest);
      setHoverIdx(idx >= 0 ? idx : null);
      setHoverClient({ x: relX, y: clientY - rect.top });
      onHoverSample(nearest);
    }
  };

  const handleWheel = (e: React.WheelEvent<HTMLDivElement>) => {
    if (mode !== 'review' || samples.length < 2) return;
    e.preventDefault();
    const rect = e.currentTarget.getBoundingClientRect();
    const plotW = Math.max(40, rect.width - PAD.left - PAD.right);
    const frac = Math.min(1, Math.max(0, (e.clientX - rect.left - PAD.left) / plotW));
    const [d0, d1] = activeDomainS;
    const span = d1 - d0;
    const fullSpan = Math.max(0.05, fullDomainS[1] - fullDomainS[0]);
    const zoomFactor = Math.exp(e.deltaY * 0.002);
    const nextSpan = Math.min(fullSpan, Math.max(0.02, span * zoomFactor));
    const anchor = d0 + frac * span;
    let next0 = anchor - frac * nextSpan;
    let next1 = next0 + nextSpan;
    if (next0 < fullDomainS[0]) {
      next0 = fullDomainS[0];
      next1 = next0 + nextSpan;
    }
    if (next1 > fullDomainS[1]) {
      next1 = fullDomainS[1];
      next0 = Math.max(fullDomainS[0], next1 - nextSpan);
    }
    if (Math.abs(nextSpan - fullSpan) < 1e-4) {
      onChangeDomainS(null);
    } else {
      onChangeDomainS([next0, next1]);
    }
  };

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (mode !== 'review' || !domainS || e.button !== 0) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    dragRef.current = {
      pointerId: e.pointerId,
      startX: e.clientX,
      startDomain: domainS,
      history: [{ x: e.clientX, t: performance.now() }],
    };
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (dragRef.current && dragRef.current.pointerId === e.pointerId) {
      const rect = e.currentTarget.getBoundingClientRect();
      const plotW = Math.max(40, rect.width - PAD.left - PAD.right);
      const [s0, s1] = dragRef.current.startDomain;
      const span = s1 - s0;
      const dxPx = e.clientX - dragRef.current.startX;
      const dtS = (-dxPx / plotW) * span;
      let next0 = s0 + dtS;
      let next1 = s1 + dtS;
      if (next0 < fullDomainS[0]) {
        const over = fullDomainS[0] - next0;
        const damped = rubberband(over, span * 0.4);
        next0 = fullDomainS[0] - damped;
        next1 = next0 + span;
      } else if (next1 > fullDomainS[1]) {
        const over = next1 - fullDomainS[1];
        const damped = rubberband(over, span * 0.4);
        next1 = fullDomainS[1] + damped;
        next0 = next1 - span;
      }
      dragRef.current.history.push({ x: e.clientX, t: performance.now() });
      if (dragRef.current.history.length > 6) dragRef.current.history.shift();
      onChangeDomainS([next0, next1]);
      return;
    }
    updateHoverFromClientX(e.clientX, e.clientY);
  };

  const handlePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    const drag = dragRef.current;
    if (!drag || drag.pointerId !== e.pointerId) return;
    e.currentTarget.releasePointerCapture(e.pointerId);
    dragRef.current = null;

    const hist = drag.history;
    if (hist.length >= 2 && domainS) {
      const first = hist[0];
      const last = hist[hist.length - 1];
      const dtMs = Math.max(16, last.t - first.t);
      const vxPxPerSec = ((last.x - first.x) / dtMs) * 1000;
      const rect = e.currentTarget.getBoundingClientRect();
      const plotW = Math.max(40, rect.width - PAD.left - PAD.right);
      const span = domainS[1] - domainS[0];
      const projPx = projectMomentum(vxPxPerSec, 0.996);
      const shiftS = (-projPx / plotW) * span;
      let next0 = Math.max(fullDomainS[0], domainS[0] + shiftS);
      let next1 = next0 + span;
      if (next1 > fullDomainS[1]) {
        next1 = fullDomainS[1];
        next0 = Math.max(fullDomainS[0], next1 - span);
      }
      onChangeDomainS([next0, next1]);
    }
  };

  const handleKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (samples.length === 0) return;
    if (e.key === '0' && domainS) {
      onChangeDomainS(null);
      return;
    }
    if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
      e.preventDefault();
      const step = Math.max(1, Math.floor(samples.length / 80));
      const base = hoverIdx ?? (e.key === 'ArrowRight' ? 0 : samples.length - 1);
      const next = Math.min(samples.length - 1, Math.max(0, base + (e.key === 'ArrowRight' ? step : -step)));
      setHoverIdx(next);
      onHoverSample(samples[next]);
    } else if (e.key === 'Home') {
      e.preventDefault();
      setHoverIdx(0);
      onHoverSample(samples[0]);
    } else if (e.key === 'End') {
      e.preventDefault();
      setHoverIdx(samples.length - 1);
      onHoverSample(samples[samples.length - 1]);
    }
  };

  const hoveredSample = hoverIdx !== null ? samples[hoverIdx] ?? null : null;
  const compareAtCursor =
    hoveredSample && comparisonDoc ? findNearestByElapsed(comparisonDoc.samples, hoveredSample.elapsed_s) : null;

  return (
    <section className="chart-card" aria-label="Thrust versus time graph">
      <div className="chart-header">
        <div className="chart-header-left">
          <span className="chart-header-title">Thrust curve</span>
          <div className="chart-legend">
            <span className="legend-item">
              <span className="legend-swatch" />
              <span>Primary</span>
            </span>
            {comparisonDoc ? (
              <span className="legend-item">
                <span className="legend-swatch dashed" />
                <span>{comparisonDoc.run.name}</span>
              </span>
            ) : null}
          </div>
        </div>

        <div className="toolbar-group">
          {mode === 'live' ? (
            <div className="segmented" role="group" aria-label="Live time window">
              {[15, 30, 60].map((sec) => (
                <button
                  key={sec}
                  type="button"
                  className={`segmented-btn${liveWindowSec === sec ? ' active' : ''}`}
                  onClick={() => onChangeLiveWindowSec(sec)}
                >
                  {sec} s
                </button>
              ))}
            </div>
          ) : null}

          {domainS ? (
            <button
              type="button"
              className="btn"
              onClick={() => onChangeDomainS(null)}
              title="Reset zoom (0)"
            >
              <RotateCcw size={13} strokeWidth={1.5} />
              <span>Reset zoom</span>
            </button>
          ) : null}
        </div>
      </div>

      <div
        ref={stageRef}
        className="chart-stage"
        tabIndex={0}
        onWheel={handleWheel}
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerLeave={() => {
          if (!dragRef.current) {
            setHoverIdx(null);
            setHoverClient(null);
            onHoverSample(null);
          }
        }}
        onKeyDown={handleKeyDown}
      >
        <canvas ref={canvasRef} className="chart-canvas" />

        {samples.length === 0 ? (
          <div className="chart-empty">
            <div className="chart-empty-title">
              {mode === 'recording' ? 'Recording started — waiting for samples' : 'No thrust signal yet'}
            </div>
            <div className="chart-empty-desc">
              Connect your ESP8266 over USB or Wi-Fi, start the bench simulator to test without hardware, or open a
              saved .csv, .thrust.json, or .eng file.
            </div>
            {mode !== 'recording' ? (
              <div className="chart-empty-actions">
                <button type="button" className="btn btn-primary" onClick={onOpenRigSetup}>
                  Configure rig or simulator
                </button>
                <button type="button" className="btn" onClick={onOpenFile}>
                  Open saved graph
                </button>
              </div>
            ) : null}
          </div>
        ) : null}

        {hoveredSample && hoverClient ? (
          <div
            style={{
              position: 'absolute',
              left: Math.min(size.width - 210, Math.max(PAD.left + 8, hoverClient.x + 12)),
              top: 12,
              padding: '6px 10px',
              borderRadius: '8px',
              background: 'var(--bg-card)',
              border: '1px solid var(--border-hairline)',
              boxShadow: 'var(--shadow-popover)',
              pointerEvents: 'none',
              fontSize: 12,
            }}
          >
            <div className="mono" style={{ fontWeight: 500 }}>
              {formatThrust(hoveredSample.thrust_g, thrustUnit)}
            </div>
            <div className="mono" style={{ fontSize: 11, color: 'var(--text-muted)' }}>
              t = {formatTime(hoveredSample.elapsed_s, timeUnit)}
            </div>
            {compareAtCursor ? (
              <div className="mono" style={{ fontSize: 11, color: 'var(--text-secondary)' }}>
                vs {formatThrust(compareAtCursor.thrust_g, thrustUnit)}
              </div>
            ) : null}
          </div>
        ) : null}
      </div>
    </section>
  );
};
