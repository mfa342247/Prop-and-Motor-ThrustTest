import { downsampleSamples } from './downsample';
import type {
  LoadedGraphDocument,
  RunMetadata,
  ThrustSample,
  ThrustUnit,
  TimeUnit,
} from './types';
import {
  G0,
  GF_TO_N,
  computeNiceTicks,
  computeRunStats,
  convertThrustFromGrams,
  convertTime,
  formatImpulse,
  formatThrust,
  formatTime,
  getThrustUnitMeta,
  getTimeUnitMeta,
  thrustToGrams,
  timeToSeconds,
} from './units';

export const THRUST_JSON_SCHEMA = 'thrust-bench.run.v1';
export const THRUST_CSV_FORMAT = 'thrust-bench-csv-v1';

function buildRunMetadataFromSamples(
  samples: readonly ThrustSample[],
  partial: Partial<RunMetadata> = {},
): RunMetadata {
  const stats = computeRunStats(samples);
  const peakN = stats.peakThrustG * GF_TO_N;
  const avgN = stats.avgThrustG * GF_TO_N;
  const startedAt = partial.started_at ?? new Date().toISOString();
  return {
    id: partial.id,
    name: partial.name?.trim() || 'Imported Run',
    motor_name: partial.motor_name ?? '',
    prop_name: partial.prop_name ?? '',
    battery_info: partial.battery_info ?? '',
    notes: partial.notes ?? '',
    status: partial.status ?? 'completed',
    started_at: startedAt,
    ended_at: partial.ended_at ?? startedAt,
    t0_device_ms: partial.t0_device_ms ?? (samples[0]?.device_ms ?? null),
    t0_server_ts: partial.t0_server_ts ?? (samples[0]?.server_ts ?? null),
    sample_count: samples.length,
    duration_s: partial.duration_s ?? stats.durationS,
    peak_thrust_g: partial.peak_thrust_g ?? stats.peakThrustG,
    peak_thrust_n: partial.peak_thrust_n ?? peakN,
    peak_thrust_kgf: partial.peak_thrust_kgf ?? stats.peakThrustG / 1000.0,
    avg_thrust_g: partial.avg_thrust_g ?? stats.avgThrustG,
    avg_thrust_n: partial.avg_thrust_n ?? avgN,
    avg_thrust_kgf: partial.avg_thrust_kgf ?? stats.avgThrustG / 1000.0,
    total_impulse_ns: partial.total_impulse_ns ?? stats.totalImpulseNs,
  };
}

export function exportThrustJson(
  doc: LoadedGraphDocument,
  preferences: { timeUnit: TimeUnit; thrustUnit: ThrustUnit },
): string {
  const payload = {
    schema: THRUST_JSON_SCHEMA,
    g0_m_s2: G0,
    exported_at: new Date().toISOString(),
    preferences: {
      time_unit: preferences.timeUnit,
      thrust_unit: preferences.thrustUnit,
    },
    run: buildRunMetadataFromSamples(doc.samples, doc.run),
    samples: doc.samples.map((s) => ({
      seq: s.seq,
      device_id: s.device_id,
      device_ms: s.device_ms,
      elapsed_s: s.elapsed_s,
      server_ts: s.server_ts,
      raw: s.raw,
      thrust_g: s.thrust_g,
      thrust_n: Number((s.thrust_g * GF_TO_N).toFixed(6)),
      thrust_kgf: Number((s.thrust_g / 1000.0).toFixed(6)),
    })),
  };
  return JSON.stringify(payload, null, 2);
}

export function parseThrustJson(text: string, fileName = 'run.thrust.json'): LoadedGraphDocument {
  const parsed = JSON.parse(text) as Record<string, unknown>;
  if (!parsed || typeof parsed !== 'object') {
    throw new Error('Invalid JSON graph file');
  }
  const rawSamples = Array.isArray(parsed.samples) ? parsed.samples : null;
  if (!rawSamples || rawSamples.length === 0) {
    throw new Error('JSON file contains no sample points');
  }

  const samples: ThrustSample[] = rawSamples.map((item, idx) => {
    const row = item as Record<string, unknown>;
    const elapsedS = Number(row.elapsed_s ?? (row.elapsed_ms !== undefined ? Number(row.elapsed_ms) / 1000 : idx * 0.02));
    const thrustG =
      row.thrust_g !== undefined
        ? Number(row.thrust_g)
        : row.thrust_n !== undefined
          ? thrustToGrams(Number(row.thrust_n), 'n')
          : row.thrust_kgf !== undefined
            ? thrustToGrams(Number(row.thrust_kgf), 'kgf')
            : 0;
    if (!Number.isFinite(elapsedS) || !Number.isFinite(thrustG)) {
      throw new Error(`Invalid numeric sample at index ${idx}`);
    }
    return {
      seq: Number.isFinite(Number(row.seq)) ? Number(row.seq) : idx,
      device_id: typeof row.device_id === 'string' ? row.device_id : 'imported',
      device_ms: Number.isFinite(Number(row.device_ms)) ? Number(row.device_ms) : Math.round(elapsedS * 1000),
      elapsed_s: elapsedS,
      server_ts: Number.isFinite(Number(row.server_ts)) ? Number(row.server_ts) : elapsedS,
      raw: Number.isFinite(Number(row.raw)) ? Number(row.raw) : 0,
      thrust_g: thrustG,
    };
  });

  samples.sort((a, b) => a.elapsed_s - b.elapsed_s);
  const rawRun = (parsed.run && typeof parsed.run === 'object' ? parsed.run : {}) as Partial<RunMetadata>;
  const baseName = fileName.replace(/\.(thrust\.json|json)$/i, '');
  const run = buildRunMetadataFromSamples(samples, {
    ...rawRun,
    name: rawRun.name || baseName,
    status: 'completed',
  });

  return {
    sourceId: `file:${fileName}:${Date.now()}`,
    origin: 'file',
    fileName,
    format: typeof parsed.schema === 'string' ? parsed.schema : 'json',
    run,
    samples,
  };
}

function escapeCsvCell(value: string | number): string {
  const str = String(value);
  if (/[",\n\r]/.test(str)) {
    return `"${str.replace(/"/g, '""')}"`;
  }
  return str;
}

function parseCsvLine(line: string): string[] {
  const cells: string[] = [];
  let current = '';
  let inQuotes = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (inQuotes) {
      if (ch === '"' && line[i + 1] === '"') {
        current += '"';
        i++;
      } else if (ch === '"') {
        inQuotes = false;
      } else {
        current += ch;
      }
    } else if (ch === '"') {
      inQuotes = true;
    } else if (ch === ',') {
      cells.push(current.trim());
      current = '';
    } else {
      current += ch;
    }
  }
  cells.push(current.trim());
  return cells;
}

export function exportCsv(doc: LoadedGraphDocument): string {
  const run = buildRunMetadataFromSamples(doc.samples, doc.run);
  const lines: string[] = [
    `# format: ${THRUST_CSV_FORMAT}`,
    `# g0_m_s2: ${G0}`,
    `# name: ${run.name.replace(/\r?\n/g, ' ')}`,
    `# motor_name: ${run.motor_name.replace(/\r?\n/g, ' ')}`,
    `# prop_name: ${run.prop_name.replace(/\r?\n/g, ' ')}`,
    `# battery_info: ${run.battery_info.replace(/\r?\n/g, ' ')}`,
    `# notes: ${run.notes.replace(/\r?\n/g, ' ')}`,
    `# started_at: ${run.started_at}`,
    `# ended_at: ${run.ended_at ?? ''}`,
    'elapsed_s,elapsed_ms,thrust_n,thrust_kgf,thrust_gf,thrust_lbf,thrust_ozf,raw_adc,seq,device_ms,device_id',
  ];

  for (const s of doc.samples) {
    lines.push(
      [
        s.elapsed_s.toFixed(6),
        (s.elapsed_s * 1000).toFixed(3),
        convertThrustFromGrams(s.thrust_g, 'n').toFixed(6),
        convertThrustFromGrams(s.thrust_g, 'kgf').toFixed(6),
        s.thrust_g.toFixed(4),
        convertThrustFromGrams(s.thrust_g, 'lbf').toFixed(6),
        convertThrustFromGrams(s.thrust_g, 'ozf').toFixed(5),
        s.raw,
        s.seq,
        s.device_ms,
        escapeCsvCell(s.device_id),
      ].join(','),
    );
  }

  return `${lines.join('\n')}\n`;
}

export function parseCsv(text: string, fileName = 'run.csv'): LoadedGraphDocument {
  const lines = text.split(/\r?\n/);
  const meta: Record<string, string> = {};
  let headerIdx = -1;

  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (!trimmed) continue;
    if (trimmed.startsWith('#')) {
      const colonIdx = trimmed.indexOf(':');
      if (colonIdx > 1) {
        const key = trimmed.slice(1, colonIdx).trim().toLowerCase();
        const val = trimmed.slice(colonIdx + 1).trim();
        meta[key] = val;
      }
      continue;
    }
    headerIdx = i;
    break;
  }

  if (headerIdx === -1) {
    throw new Error('CSV file has no header row');
  }

  const headers = parseCsvLine(lines[headerIdx]).map((h) => h.toLowerCase());
  const col = (names: string[]): number => headers.findIndex((h) => names.includes(h));

  const idxElapsedS = col(['elapsed_s', 'time_s', 'time', 't']);
  const idxElapsedMs = col(['elapsed_ms', 'time_ms', 'ms']);
  const idxThrustG = col(['thrust_g', 'thrust_gf', 'gf', 'grams']);
  const idxThrustN = col(['thrust_n', 'n', 'newtons', 'force_n', 'thrust']);
  const idxThrustKgf = col(['thrust_kgf', 'kgf', 'kg']);
  const idxThrustLbf = col(['thrust_lbf', 'lbf', 'lbs']);
  const idxRaw = col(['raw_adc', 'raw']);
  const idxSeq = col(['seq', 'sample']);
  const idxDevMs = col(['device_ms']);
  const idxDevId = col(['device_id']);
  const idxServerTs = col(['server_ts']);

  if (idxElapsedS === -1 && idxElapsedMs === -1) {
    throw new Error('CSV requires a time column (elapsed_s or elapsed_ms)');
  }
  if (idxThrustG === -1 && idxThrustN === -1 && idxThrustKgf === -1 && idxThrustLbf === -1) {
    throw new Error('CSV requires a thrust column (thrust_g, thrust_gf, thrust_n, thrust_kgf, or thrust_lbf)');
  }

  const samples: ThrustSample[] = [];
  for (let i = headerIdx + 1; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (!trimmed || trimmed.startsWith('#')) continue;
    const cells = parseCsvLine(trimmed);
    const elapsedS =
      idxElapsedS !== -1
        ? Number(cells[idxElapsedS])
        : timeToSeconds(Number(cells[idxElapsedMs]), 'ms');

    let thrustG = NaN;
    if (idxThrustG !== -1 && cells[idxThrustG] !== '') {
      thrustG = Number(cells[idxThrustG]);
    } else if (idxThrustN !== -1 && cells[idxThrustN] !== '') {
      thrustG = thrustToGrams(Number(cells[idxThrustN]), 'n');
    } else if (idxThrustKgf !== -1 && cells[idxThrustKgf] !== '') {
      thrustG = thrustToGrams(Number(cells[idxThrustKgf]), 'kgf');
    } else if (idxThrustLbf !== -1 && cells[idxThrustLbf] !== '') {
      thrustG = thrustToGrams(Number(cells[idxThrustLbf]), 'lbf');
    }

    if (!Number.isFinite(elapsedS) || !Number.isFinite(thrustG)) {
      continue;
    }

    samples.push({
      seq: idxSeq !== -1 && Number.isFinite(Number(cells[idxSeq])) ? Number(cells[idxSeq]) : samples.length,
      device_id: idxDevId !== -1 && cells[idxDevId] ? cells[idxDevId] : 'imported-csv',
      device_ms:
        idxDevMs !== -1 && Number.isFinite(Number(cells[idxDevMs]))
          ? Number(cells[idxDevMs])
          : Math.round(elapsedS * 1000),
      elapsed_s: elapsedS,
      server_ts:
        idxServerTs !== -1 && Number.isFinite(Number(cells[idxServerTs]))
          ? Number(cells[idxServerTs])
          : elapsedS,
      raw: idxRaw !== -1 && Number.isFinite(Number(cells[idxRaw])) ? Number(cells[idxRaw]) : 0,
      thrust_g: thrustG,
    });
  }

  if (samples.length === 0) {
    throw new Error('CSV contained no valid numeric sample rows');
  }
  samples.sort((a, b) => a.elapsed_s - b.elapsed_s);

  const baseName = fileName.replace(/\.(csv|tsv)$/i, '');
  const run = buildRunMetadataFromSamples(samples, {
    name: meta.name || baseName,
    motor_name: meta.motor_name ?? '',
    prop_name: meta.prop_name ?? '',
    battery_info: meta.battery_info ?? '',
    notes: meta.notes ?? '',
    started_at: meta.started_at || undefined,
    ended_at: meta.ended_at || undefined,
    status: 'completed',
  });

  return {
    sourceId: `file:${fileName}:${Date.now()}`,
    origin: 'file',
    fileName,
    format: meta.format || 'csv',
    run,
    samples,
  };
}

/**
 * Exports industry-standard RASP (.eng) propulsion thrust curve format.
 */
export function exportRaspEng(doc: LoadedGraphDocument): string {
  const run = buildRunMetadataFromSamples(doc.samples, doc.run);
  const safeToken = (run.motor_name || run.name || 'ThrustMotor')
    .trim()
    .replace(/\s+/g, '_')
    .replace(/[^a-zA-Z0-9._-]/g, '')
    .slice(0, 32) || 'ThrustMotor';

  const lines: string[] = [
    `; Thrust Bench RASP (.eng) Export`,
    `; Name: ${run.name}`,
    `; Motor: ${run.motor_name || 'N/A'} | Prop: ${run.prop_name || 'N/A'} | Battery: ${run.battery_info || 'N/A'}`,
    `; G0 = ${G0} m/s^2 | Peak = ${run.peak_thrust_n.toFixed(3)} N | Impulse = ${run.total_impulse_ns.toFixed(3)} N*s`,
    `${safeToken} 30 30 0 0.050 0.100 ThrustBench`,
  ];

  let prevT = -1;
  for (const s of doc.samples) {
    const t = Math.max(0.0001, s.elapsed_s);
    const monoT = t <= prevT ? prevT + 0.0001 : t;
    prevT = monoT;
    const forceN = Math.max(0, convertThrustFromGrams(s.thrust_g, 'n'));
    lines.push(`${monoT.toFixed(4)} ${forceN.toFixed(4)}`);
  }

  return `${lines.join('\n')}\n;\n`;
}

export function parseRaspEng(text: string, fileName = 'curve.eng'): LoadedGraphDocument {
  const lines = text.split(/\r?\n/);
  const commentMeta: Record<string, string> = {};
  let headerLine: string | null = null;
  const samples: ThrustSample[] = [];

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    if (line.startsWith(';')) {
      const m = line.match(/^;\s*Name:\s*(.+)$/i);
      if (m) commentMeta.name = m[1].trim();
      const details = line.match(/^;\s*Motor:\s*([^|]+)\|\s*Prop:\s*([^|]+)\|\s*Battery:\s*(.+)$/i);
      if (details) {
        commentMeta.motor_name = details[1].trim() === 'N/A' ? '' : details[1].trim();
        commentMeta.prop_name = details[2].trim() === 'N/A' ? '' : details[2].trim();
        commentMeta.battery_info = details[3].trim() === 'N/A' ? '' : details[3].trim();
      }
      continue;
    }
    if (!headerLine) {
      headerLine = line;
      continue;
    }
    const parts = line.split(/\s+/);
    if (parts.length >= 2) {
      const t = Number(parts[0]);
      const forceN = Number(parts[1]);
      if (Number.isFinite(t) && Number.isFinite(forceN)) {
        samples.push({
          seq: samples.length,
          device_id: 'imported-eng',
          device_ms: Math.round(t * 1000),
          elapsed_s: t,
          server_ts: t,
          raw: 0,
          thrust_g: thrustToGrams(forceN, 'n'),
        });
      }
    }
  }

  if (samples.length === 0) {
    throw new Error('RASP .eng file contained no valid thrust curve points');
  }
  samples.sort((a, b) => a.elapsed_s - b.elapsed_s);

  const headerName = headerLine ? headerLine.split(/\s+/)[0] : '';
  const baseName = fileName.replace(/\.eng$/i, '');
  const run = buildRunMetadataFromSamples(samples, {
    name: commentMeta.name || headerName || baseName,
    motor_name: commentMeta.motor_name ?? headerName,
    prop_name: commentMeta.prop_name ?? '',
    battery_info: commentMeta.battery_info ?? '',
    status: 'completed',
  });

  return {
    sourceId: `file:${fileName}:${Date.now()}`,
    origin: 'file',
    fileName,
    format: 'rasp-eng',
    run,
    samples,
  };
}

export function parseAnyGraphFile(fileName: string, content: string): LoadedGraphDocument {
  const lower = fileName.toLowerCase();
  if (lower.endsWith('.json')) {
    return parseThrustJson(content, fileName);
  }
  if (lower.endsWith('.eng')) {
    return parseRaspEng(content, fileName);
  }
  if (lower.endsWith('.csv') || lower.endsWith('.tsv')) {
    return parseCsv(content, fileName);
  }

  // Fallback content sniffing
  const trimmed = content.trimStart();
  if (trimmed.startsWith('{')) {
    return parseThrustJson(content, fileName);
  }
  if (trimmed.startsWith(';')) {
    return parseRaspEng(content, fileName);
  }
  return parseCsv(content, fileName);
}

function escapeXml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

export interface ChartSvgOptions {
  timeUnit: TimeUnit;
  thrustUnit: ThrustUnit;
  comparisonDoc?: LoadedGraphDocument | null;
  theme: 'light' | 'dark';
  domainS?: [number, number] | null;
}

export function buildChartSvg(doc: LoadedGraphDocument, options: ChartSvgOptions): string {
  const W = 1200;
  const H = 720;
  const pad = { top: 96, right: 44, bottom: 88, left: 92 };
  const plotW = W - pad.left - pad.right;
  const plotH = H - pad.top - pad.bottom;

  const isDark = options.theme === 'dark';
  const palette = isDark
    ? {
        bg: '#141415',
        card: '#19191b',
        text: '#ededed',
        secondary: '#a1a1a6',
        muted: '#8c8c94',
        grid: 'rgba(237,237,237,0.09)',
        axis: 'rgba(237,237,237,0.22)',
        accent: '#f26b3a',
        accentFill: 'rgba(242,107,58,0.12)',
        compare: '#9898a0',
      }
    : {
        bg: '#fafafa',
        card: '#ffffff',
        text: '#171717',
        secondary: '#525252',
        muted: '#6b6b70',
        grid: 'rgba(23,23,23,0.08)',
        axis: 'rgba(23,23,23,0.22)',
        accent: '#c84317',
        accentFill: 'rgba(200,67,23,0.10)',
        compare: '#6b6b70',
      };

  const primarySeries = downsampleSamples(doc.samples, 1800);
  const compSeries = options.comparisonDoc ? downsampleSamples(options.comparisonDoc.samples, 1800) : [];

  const minS = options.domainS ? options.domainS[0] : (primarySeries[0]?.elapsed_s ?? 0);
  const maxS = options.domainS
    ? options.domainS[1]
    : Math.max(
        minS + 0.1,
        primarySeries[primarySeries.length - 1]?.elapsed_s ?? 1,
        compSeries[compSeries.length - 1]?.elapsed_s ?? 0,
      );

  const visiblePrimary = primarySeries.filter((s) => s.elapsed_s >= minS && s.elapsed_s <= maxS);
  const visibleComp = compSeries.filter((s) => s.elapsed_s >= minS && s.elapsed_s <= maxS);

  const allThrusts = [...visiblePrimary, ...visibleComp].map((s) =>
    convertThrustFromGrams(s.thrust_g, options.thrustUnit),
  );
  const rawMinY = allThrusts.length ? Math.min(0, ...allThrusts) : 0;
  const rawMaxY = allThrusts.length ? Math.max(1, ...allThrusts) : 10;
  const ySpan = Math.max(1e-6, rawMaxY - rawMinY);
  const yMin = rawMinY < 0 ? rawMinY - ySpan * 0.08 : 0;
  const yMax = rawMaxY + ySpan * 0.12;

  const xMinUnit = convertTime(minS, options.timeUnit);
  const xMaxUnit = convertTime(maxS, options.timeUnit);
  const xTicks = computeNiceTicks(xMinUnit, xMaxUnit, 7);
  const yTicks = computeNiceTicks(yMin, yMax, 6);

  const mapX = (s: number) => {
    const t = convertTime(s, options.timeUnit);
    return pad.left + ((t - xMinUnit) / Math.max(1e-9, xMaxUnit - xMinUnit)) * plotW;
  };
  const mapY = (g: number) => {
    const v = convertThrustFromGrams(g, options.thrustUnit);
    return pad.top + plotH - ((v - yMin) / Math.max(1e-9, yMax - yMin)) * plotH;
  };

  const toPolyline = (pts: readonly ThrustSample[]) =>
    pts.map((s) => `${mapX(s.elapsed_s).toFixed(2)},${mapY(s.thrust_g).toFixed(2)}`).join(' ');

  const primaryPoints = toPolyline(visiblePrimary);
  const baselineY = mapY(0);
  const areaPath =
    visiblePrimary.length > 1
      ? `M ${mapX(visiblePrimary[0].elapsed_s).toFixed(2)},${baselineY.toFixed(2)} L ${visiblePrimary
          .map((s) => `${mapX(s.elapsed_s).toFixed(2)},${mapY(s.thrust_g).toFixed(2)}`)
          .join(' L ')} L ${mapX(visiblePrimary[visiblePrimary.length - 1].elapsed_s).toFixed(2)},${baselineY.toFixed(2)} Z`
      : '';

  const stats = computeRunStats(doc.samples);
  const peakX = mapX(stats.peakElapsedS);
  const peakY = mapY(stats.peakThrustG);
  const tMeta = getTimeUnitMeta(options.timeUnit);
  const yMeta = getThrustUnitMeta(options.thrustUnit);

  const subtitleParts = [
    doc.run.motor_name,
    doc.run.prop_name,
    doc.run.battery_info,
  ].filter(Boolean);

  const gridLinesSvg = [
    ...yTicks.map((tick) => {
      const y = pad.top + plotH - ((tick - yMin) / Math.max(1e-9, yMax - yMin)) * plotH;
      return `<line x1="${pad.left}" y1="${y.toFixed(2)}" x2="${W - pad.right}" y2="${y.toFixed(2)}" stroke="${palette.grid}" stroke-width="1"/>
      <text x="${pad.left - 12}" y="${(y + 4).toFixed(2)}" text-anchor="end" fill="${palette.muted}" font-size="12" font-family="ui-monospace, SFMono-Regular, Menlo, monospace">${tick.toFixed(yMeta.decimals)}</text>`;
    }),
    ...xTicks.map((tick) => {
      const x = pad.left + ((tick - xMinUnit) / Math.max(1e-9, xMaxUnit - xMinUnit)) * plotW;
      return `<line x1="${x.toFixed(2)}" y1="${pad.top}" x2="${x.toFixed(2)}" y2="${pad.top + plotH}" stroke="${palette.grid}" stroke-width="1"/>
      <text x="${x.toFixed(2)}" y="${pad.top + plotH + 22}" text-anchor="middle" fill="${palette.muted}" font-size="12" font-family="ui-monospace, SFMono-Regular, Menlo, monospace">${tick.toFixed(tMeta.decimals)}</text>`;
    }),
  ].join('\n');

  const compSvg =
    visibleComp.length > 1
      ? `<polyline fill="none" stroke="${palette.compare}" stroke-width="2" stroke-dasharray="6 4" points="${toPolyline(visibleComp)}" />`
      : '';

  const summaryText = `Peak ${formatThrust(stats.peakThrustG, options.thrustUnit)} at ${formatTime(stats.peakElapsedS, options.timeUnit)}  |  Mean ${formatThrust(stats.avgThrustG, options.thrustUnit)}  |  Impulse ${formatImpulse(stats.totalImpulseNs, options.thrustUnit)}  |  Duration ${formatTime(stats.durationS, options.timeUnit)}  |  G0 = ${G0} m/s²`;

  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
  <rect width="${W}" height="${H}" fill="${palette.bg}" />
  <rect x="20" y="20" width="${W - 40}" height="${H - 40}" rx="12" fill="${palette.card}" stroke="${palette.grid}" />
  <text x="${pad.left}" y="52" fill="${palette.text}" font-size="20" font-weight="600" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">${escapeXml(doc.run.name)}</text>
  <text x="${pad.left}" y="74" fill="${palette.secondary}" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">${escapeXml(subtitleParts.join(' · ') || 'Thrust Test Bench Run')}</text>
  ${gridLinesSvg}
  <rect x="${pad.left}" y="${pad.top}" width="${plotW}" height="${plotH}" fill="none" stroke="${palette.axis}" stroke-width="1" />
  ${areaPath ? `<path d="${areaPath}" fill="${palette.accentFill}" />` : ''}
  ${compSvg}
  ${primaryPoints ? `<polyline fill="none" stroke="${palette.accent}" stroke-width="2.5" stroke-linejoin="round" stroke-linecap="round" points="${primaryPoints}" />` : ''}
  ${
    visiblePrimary.length > 0
      ? `<circle cx="${peakX.toFixed(2)}" cy="${peakY.toFixed(2)}" r="4.5" fill="${palette.accent}" stroke="${palette.card}" stroke-width="2" />
         <text x="${Math.min(W - pad.right - 8, peakX + 10).toFixed(2)}" y="${Math.max(pad.top + 16, peakY - 8).toFixed(2)}" fill="${palette.text}" font-size="12" font-weight="500" font-family="ui-monospace, SFMono-Regular, Menlo, monospace">Peak ${escapeXml(formatThrust(stats.peakThrustG, options.thrustUnit))}</text>`
      : ''
  }
  <text x="${pad.left + plotW / 2}" y="${pad.top + plotH + 46}" text-anchor="middle" fill="${palette.secondary}" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">Time since start (${escapeXml(tMeta.symbol)})</text>
  <text x="28" y="${pad.top + plotH / 2}" text-anchor="middle" transform="rotate(-90 28 ${pad.top + plotH / 2})" fill="${palette.secondary}" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">Thrust (${escapeXml(yMeta.symbol)})</text>
  <text x="${pad.left}" y="${H - 34}" fill="${palette.muted}" font-size="12" font-family="ui-monospace, SFMono-Regular, Menlo, monospace">${escapeXml(summaryText)}</text>
</svg>`;
}
