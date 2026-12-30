import { describe, expect, it } from 'vitest';
import {
  buildChartSvg,
  exportCsv,
  exportRaspEng,
  exportThrustJson,
  parseAnyGraphFile,
  parseCsv,
  parseRaspEng,
  parseThrustJson,
} from '../core/formats';
import type { LoadedGraphDocument } from '../core/types';

function makeSampleDoc(): LoadedGraphDocument {
  return {
    sourceId: 'test-1',
    origin: 'database',
    run: {
      id: 7,
      name: '2207 1800KV · 5x4.3x3',
      motor_name: '2207 1800KV',
      prop_name: '5x4.3x3',
      battery_info: '6S 1300mAh',
      notes: 'Bench sweep behind observation window',
      status: 'completed',
      started_at: '2026-12-30T16:00:00Z',
      ended_at: '2026-12-30T16:00:04Z',
      sample_count: 5,
      duration_s: 4.0,
      peak_thrust_g: 1450.0,
      peak_thrust_n: 14.2196425,
      peak_thrust_kgf: 1.45,
      avg_thrust_g: 725.0,
      avg_thrust_n: 7.10982125,
      avg_thrust_kgf: 0.725,
      total_impulse_ns: 28.4,
    },
    samples: [
      { seq: 1, device_id: 'esp8266-thrust-01', device_ms: 1000, elapsed_s: 0.0, server_ts: 100.0, raw: 838860, thrust_g: 0.0 },
      { seq: 2, device_id: 'esp8266-thrust-01', device_ms: 2000, elapsed_s: 1.0, server_ts: 101.0, raw: 950000, thrust_g: 600.0 },
      { seq: 3, device_id: 'esp8266-thrust-01', device_ms: 3000, elapsed_s: 2.0, server_ts: 102.0, raw: 1200000, thrust_g: 1450.0 },
      { seq: 4, device_id: 'esp8266-thrust-01', device_ms: 4000, elapsed_s: 3.0, server_ts: 103.0, raw: 1050000, thrust_g: 1100.0 },
      { seq: 5, device_id: 'esp8266-thrust-01', device_ms: 5000, elapsed_s: 4.0, server_ts: 104.0, raw: 839000, thrust_g: 25.0 },
    ],
  };
}

describe('graph export and import formats', () => {
  it('round-trips .thrust.json losslessly', () => {
    const doc = makeSampleDoc();
    const text = exportThrustJson(doc, { timeUnit: 'ms', thrustUnit: 'lbf' });
    const reopened = parseThrustJson(text, 'motor_test.thrust.json');

    expect(reopened.samples).toHaveLength(5);
    expect(reopened.run.name).toBe(doc.run.name);
    expect(reopened.run.motor_name).toBe('2207 1800KV');
    expect(reopened.samples[2].thrust_g).toBeCloseTo(1450.0, 5);
    expect(reopened.samples[2].elapsed_s).toBeCloseTo(2.0, 6);
  });

  it('round-trips .csv with metadata comments and parses backend CSVs', () => {
    const doc = makeSampleDoc();
    const csv = exportCsv(doc);
    const reopened = parseCsv(csv, 'sweep.csv');

    expect(reopened.samples).toHaveLength(5);
    expect(reopened.run.motor_name).toBe('2207 1800KV');
    expect(reopened.run.prop_name).toBe('5x4.3x3');
    expect(reopened.samples[2].thrust_g).toBeCloseTo(1450.0, 3);

    // Backend export.csv format
    const backendCsv = 'elapsed_s,device_ms,seq,device_id,server_ts,raw,thrust_g,thrust_n,thrust_kgf\n0.0,100,1,esp,1.0,100,0.0,0.0,0.0\n0.5,600,2,esp,1.5,500,450.5,4.4179,0.4505\n';
    const parsedBackend = parseAnyGraphFile('thrust_run_1.csv', backendCsv);
    expect(parsedBackend.samples).toHaveLength(2);
    expect(parsedBackend.samples[1].thrust_g).toBeCloseTo(450.5, 4);
  });

  it('round-trips industry-standard RASP .eng thrust curve', () => {
    const doc = makeSampleDoc();
    const eng = exportRaspEng(doc);
    const reopened = parseRaspEng(eng, '2207.eng');

    expect(reopened.samples).toHaveLength(5);
    expect(reopened.run.motor_name).toBe('2207 1800KV');
    expect(reopened.samples[2].thrust_g).toBeCloseTo(1450.0, 1);
  });

  it('renders valid SVG figure in selected units and theme', () => {
    const doc = makeSampleDoc();
    const svg = buildChartSvg(doc, {
      timeUnit: 'ms',
      thrustUnit: 'lbf',
      theme: 'dark',
    });
    expect(svg).toContain('<svg');
    expect(svg).toContain('Time since start (ms)');
    expect(svg).toContain('Thrust (lbf)');
    expect(svg).toContain('G0 = 9.80665');
  });
});
