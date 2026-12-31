export type TimeUnit = 's' | 'ms';

export type ThrustUnit = 'n' | 'kgf' | 'gf' | 'lbf' | 'ozf' | 'mn';

export type ExportDataFormat = 'csv' | 'thrust-json' | 'eng';
export type ExportVisualFormat = 'svg' | 'png';
export type ExportFormat = ExportDataFormat | ExportVisualFormat;

export interface ThrustSample {
  seq: number;
  device_id: string;
  device_ms: number;
  elapsed_s: number;
  server_ts: number;
  raw: number;
  thrust_g: number;
  rate_hz?: number;
  tared?: boolean;
}

export interface RunMetadata {
  id?: number;
  name: string;
  motor_name: string;
  prop_name: string;
  battery_info: string;
  notes: string;
  status: 'recording' | 'completed';
  started_at: string;
  ended_at: string | null;
  t0_device_ms?: number | null;
  t0_server_ts?: number | null;
  sample_count: number;
  duration_s: number;
  peak_thrust_g: number;
  peak_thrust_n: number;
  peak_thrust_kgf: number;
  avg_thrust_g: number;
  avg_thrust_n: number;
  avg_thrust_kgf: number;
  total_impulse_ns: number;
}

export interface LoadedGraphDocument {
  sourceId: string;
  origin: 'live' | 'database' | 'file';
  fileName?: string;
  format?: string;
  run: RunMetadata;
  samples: ThrustSample[];
}

export interface DeviceState {
  device_id: string;
  transport: string;
  connected: boolean;
  fw_version: string | null;
  offset: number | null;
  scale_factor: number | null;
  tared: boolean | NoneOrBool;
  hx711_ready: boolean | null;
  rssi: number | null;
  last_seen_ts: number;
  last_seq: number | null;
  last_rate_hz: number | null;
  last_thrust_g: number | null;
  last_thrust_n: number | null;
}

type NoneOrBool = boolean | null;

export interface SerialPortInfo {
  device: string;
  description: string;
  hwid: string;
}

export interface SerialStatusResponse {
  connected: boolean;
  port: string | null;
  baud: number | null;
  lines_received: number;
  lines_sent: number;
  parse_errors: number;
  last_error: string | null;
}

export interface SimulatorStatusResponse {
  running: boolean;
  device_id: string;
  profile: 'step_sweep' | 'ramp_hold' | 'manual_throttle' | string;
  rate_hz: number;
  peak_thrust_g: number;
  noise_g: number;
  target_throttle: number;
  actual_throttle: number;
  offset: number;
  scale_factor: number;
  tared: boolean;
}

export interface EspApStatusResponse {
  connected: boolean;
  url: string;
  device_id: string | null;
  last_error: string | null;
}

export interface SourcesStatusResponse {
  ws_devices: string[];
  serial: SerialStatusResponse;
  simulator: SimulatorStatusResponse;
  esp_ap?: EspApStatusResponse;
}

export interface CalibrationProfile {
  id: number;
  name: string;
  offset: number;
  scale_factor: number;
  is_active: boolean;
  created_at: string;
}

export interface SystemStatusResponse {
  active_run: RunMetadata | null;
  devices: DeviceState[];
  sources: SourcesStatusResponse;
  active_calibration: CalibrationProfile | null;
  live_buffer_count: number;
  live_clients: number;
}

export interface DeviceAckMsg {
  type: 'ack';
  device_id: string;
  cmd: string;
  ok: boolean;
  offset: number | null;
  scale_factor: number | null;
  device_ms: number | null;
  message: string;
}

export interface DeviceCommandResponse {
  ok: boolean;
  cmd: string;
  sent_to: string[];
  acks: DeviceAckMsg[];
  message: string;
}

export interface LiveSamplePayload {
  device_id: string;
  seq: number;
  device_ms: number;
  live_elapsed_s: number;
  elapsed_s: number | null;
  server_ts: number;
  raw: number;
  thrust_g: number;
  thrust_n: number;
  thrust_kgf: number;
  rate_hz: number;
  tared: boolean;
  transport: string;
}

export type LiveWsEvent =
  | {
      type: 'snapshot';
      active_run: RunMetadata | null;
      devices: DeviceState[];
      sources: SourcesStatusResponse;
      active_calibration: CalibrationProfile | null;
      recent_samples: LiveSamplePayload[];
    }
  | {
      type: 'sample';
      run_id: number | null;
      sample: LiveSamplePayload;
    }
  | {
      type: 'run_event';
      event: 'started' | 'stopped' | 'deleted';
      run: RunMetadata;
    }
  | {
      type: 'device_event';
      event: 'connected' | 'disconnected' | 'status' | 'ack' | 'source_changed';
      device_id: string | null;
      payload: Record<string, unknown>;
    };
