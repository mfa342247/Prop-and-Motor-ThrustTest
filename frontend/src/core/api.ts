import type {
  CalibrationProfile,
  DeviceCommandResponse,
  EspApStatusResponse,
  LiveWsEvent,
  RunMetadata,
  SerialPortInfo,
  SerialStatusResponse,
  SimulatorStatusResponse,
  SystemStatusResponse,
  ThrustSample,
} from './types';

export const DEFAULT_ESP_AP_URL = 'ws://192.168.4.1:81/ws/device';

export interface RunStartPayload {
  name?: string;
  motor_name?: string;
  prop_name?: string;
  battery_info?: string;
  notes?: string;
}

export interface SimulatorStartPayload {
  profile: 'step_sweep' | 'ramp_hold' | 'manual_throttle';
  rate_hz: number;
  peak_thrust_g: number;
  noise_g: number;
  initial_throttle?: number;
}

export function resolveBackendBaseUrl(): string {
  if (typeof window !== 'undefined') {
    const desktopUrl = (window as { thrustDesktop?: { backendUrl?: string } }).thrustDesktop?.backendUrl;
    if (desktopUrl && desktopUrl.trim()) {
      return desktopUrl.replace(/\/+$/, '');
    }
  }
  const fromEnv = (import.meta as unknown as { env?: Record<string, string> }).env?.VITE_BACKEND_URL;
  if (fromEnv && fromEnv.trim()) {
    return fromEnv.replace(/\/+$/, '');
  }
  return 'http://127.0.0.1:8000';
}

export function resolveBackendWsUrl(baseUrl = resolveBackendBaseUrl()): string {
  const wsBase = baseUrl.replace(/^http:/i, 'ws:').replace(/^https:/i, 'wss:');
  return `${wsBase}/ws/live`;
}

export class ThrustBackendClient {
  readonly baseUrl: string;

  constructor(baseUrl = resolveBackendBaseUrl()) {
    this.baseUrl = baseUrl.replace(/\/+$/, '');
  }

  private async requestJson<T>(path: string, init?: RequestInit): Promise<T> {
    const res = await fetch(`${this.baseUrl}${path}`, {
      headers: {
        'Content-Type': 'application/json',
        ...(init?.headers ?? {}),
      },
      ...init,
    });
    if (!res.ok) {
      let detail = `HTTP ${res.status}`;
      try {
        const body = (await res.json()) as { detail?: string };
        if (body.detail) detail = body.detail;
      } catch {
        // ignore JSON parse error
      }
      throw new Error(detail);
    }
    return (await res.json()) as T;
  }

  getStatus(): Promise<SystemStatusResponse> {
    return this.requestJson<SystemStatusResponse>('/api/v1/status');
  }

  getLiveRecent(
    seconds = 30,
    maxPoints = 2000,
  ): Promise<{ unit: string; seconds: number; total_buffered: number; returned_points: number; downsampled: boolean; points: Array<Record<string, unknown>> }> {
    return this.requestJson(`/api/v1/live/recent?seconds=${seconds}&max_points=${maxPoints}&unit=g`);
  }

  listRuns(limit = 200): Promise<RunMetadata[]> {
    return this.requestJson<RunMetadata[]>(`/api/v1/runs?limit=${limit}`);
  }

  getRunExportJson(runId: number): Promise<{ run: RunMetadata; samples: ThrustSample[] }> {
    return this.requestJson<{ run: RunMetadata; samples: ThrustSample[] }>(`/api/v1/runs/${runId}/export.json`);
  }

  startRun(payload: RunStartPayload): Promise<RunMetadata> {
    return this.requestJson<RunMetadata>('/api/v1/runs/start', {
      method: 'POST',
      body: JSON.stringify(payload),
    });
  }

  stopRun(): Promise<RunMetadata> {
    return this.requestJson<RunMetadata>('/api/v1/runs/stop', {
      method: 'POST',
    });
  }

  deleteRun(runId: number): Promise<{ deleted: boolean; id: number }> {
    return this.requestJson<{ deleted: boolean; id: number }>(`/api/v1/runs/${runId}`, {
      method: 'DELETE',
    });
  }

  tareDevice(samples = 20): Promise<DeviceCommandResponse> {
    return this.requestJson<DeviceCommandResponse>('/api/v1/device/tare', {
      method: 'POST',
      body: JSON.stringify({ samples, wait_ack: true, timeout_s: 6.0 }),
    });
  }

  calibrateDevice(knownWeightG: number, samples = 20): Promise<DeviceCommandResponse> {
    return this.requestJson<DeviceCommandResponse>('/api/v1/device/calibrate', {
      method: 'POST',
      body: JSON.stringify({ known_weight_g: knownWeightG, samples, wait_ack: true, timeout_s: 6.0 }),
    });
  }

  pingDevice(): Promise<DeviceCommandResponse> {
    return this.requestJson<DeviceCommandResponse>('/api/v1/device/ping', {
      method: 'POST',
      body: JSON.stringify({ wait_ack: true, timeout_s: 4.0 }),
    });
  }

  listCalibrationProfiles(): Promise<CalibrationProfile[]> {
    return this.requestJson<CalibrationProfile[]>('/api/v1/calibration/profiles');
  }

  createCalibrationProfile(payload: {
    name: string;
    offset: number;
    scale_factor: number;
    activate: boolean;
  }): Promise<CalibrationProfile> {
    return this.requestJson<CalibrationProfile>('/api/v1/calibration/profiles', {
      method: 'POST',
      body: JSON.stringify(payload),
    });
  }

  activateCalibrationProfile(profileId: number): Promise<{ profile: CalibrationProfile }> {
    return this.requestJson<{ profile: CalibrationProfile }>(`/api/v1/calibration/profiles/${profileId}/activate`, {
      method: 'POST',
      body: JSON.stringify({ push_to_device: true, save: true }),
    });
  }

  listSerialPorts(): Promise<SerialPortInfo[]> {
    return this.requestJson<SerialPortInfo[]>('/api/v1/sources/serial/ports');
  }

  connectSerial(port: string, baud = 115200): Promise<SerialStatusResponse> {
    return this.requestJson<SerialStatusResponse>('/api/v1/sources/serial/connect', {
      method: 'POST',
      body: JSON.stringify({ port, baud }),
    });
  }

  disconnectSerial(): Promise<SerialStatusResponse> {
    return this.requestJson<SerialStatusResponse>('/api/v1/sources/serial/disconnect', {
      method: 'POST',
    });
  }

  connectEspAp(url = DEFAULT_ESP_AP_URL): Promise<EspApStatusResponse> {
    return this.requestJson<EspApStatusResponse>('/api/v1/sources/esp-ap/connect', {
      method: 'POST',
      body: JSON.stringify({ url }),
    });
  }

  disconnectEspAp(): Promise<EspApStatusResponse> {
    return this.requestJson<EspApStatusResponse>('/api/v1/sources/esp-ap/disconnect', {
      method: 'POST',
    });
  }

  startSimulator(payload: SimulatorStartPayload): Promise<SimulatorStatusResponse> {
    return this.requestJson<SimulatorStatusResponse>('/api/v1/sources/simulator/start', {
      method: 'POST',
      body: JSON.stringify(payload),
    });
  }

  stopSimulator(): Promise<SimulatorStatusResponse> {
    return this.requestJson<SimulatorStatusResponse>('/api/v1/sources/simulator/stop', {
      method: 'POST',
    });
  }

  setSimulatorThrottle(throttle: number): Promise<SimulatorStatusResponse> {
    return this.requestJson<SimulatorStatusResponse>('/api/v1/sources/simulator/throttle', {
      method: 'POST',
      body: JSON.stringify({ throttle }),
    });
  }

  connectLiveWebSocket(handlers: {
    onEvent: (event: LiveWsEvent) => void;
    onOpen?: () => void;
    onClose?: () => void;
  }): () => void {
    let closedByClient = false;
    let socket: WebSocket | null = null;
    let reconnectTimer: ReturnType<typeof setTimeout> | null = null;

    const connect = () => {
      if (closedByClient) return;
      socket = new WebSocket(resolveBackendWsUrl(this.baseUrl));
      socket.onopen = () => {
        handlers.onOpen?.();
      };
      socket.onmessage = (evt) => {
        try {
          const parsed = JSON.parse(String(evt.data)) as LiveWsEvent;
          handlers.onEvent(parsed);
        } catch {
          // ignore malformed frames
        }
      };
      socket.onclose = () => {
        handlers.onClose?.();
        if (!closedByClient) {
          reconnectTimer = setTimeout(connect, 1800);
        }
      };
      socket.onerror = () => {
        socket?.close();
      };
    };

    connect();

    return () => {
      closedByClient = true;
      if (reconnectTimer !== null) clearTimeout(reconnectTimer);
      socket?.close();
    };
  }
}
