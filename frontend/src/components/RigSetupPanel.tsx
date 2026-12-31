import React, { useEffect, useState } from 'react';
import { Check, Copy, Play, Square, Usb, Wifi, X } from 'lucide-react';
import { DEFAULT_ESP_AP_URL } from '../core/api';
import { getDesktopBridge } from '../utils/exportIo';
import type {
  CalibrationProfile,
  DeviceState,
  SerialPortInfo,
  SourcesStatusResponse,
} from '../core/types';

interface RigSetupPanelProps {
  open: boolean;
  onClose: () => void;
  backendConnected: boolean;
  devices: DeviceState[];
  sources: SourcesStatusResponse | null;
  profiles: CalibrationProfile[];
  onRefreshPorts: () => Promise<SerialPortInfo[]>;
  onConnectSerial: (port: string, baud: number) => Promise<void>;
  onDisconnectSerial: () => Promise<void>;
  onConnectEspAp: (url: string) => Promise<void>;
  onDisconnectEspAp: () => Promise<void>;
  onTare: (samples: number) => Promise<void>;
  onCalibrate: (knownWeightG: number, samples: number) => Promise<void>;
  onSaveProfile: (name: string, offset: number, scaleFactor: number) => Promise<void>;
  onActivateProfile: (id: number) => Promise<void>;
  onStartSimulator: (opts: {
    profile: 'step_sweep' | 'ramp_hold' | 'manual_throttle';
    rate_hz: number;
    peak_thrust_g: number;
    noise_g: number;
  }) => Promise<void>;
  onStopSimulator: () => Promise<void>;
  onSimulatorThrottle: (throttle: number) => Promise<void>;
}

export const RigSetupPanel: React.FC<RigSetupPanelProps> = ({
  open,
  onClose,
  backendConnected,
  devices,
  sources,
  profiles,
  onRefreshPorts,
  onConnectSerial,
  onDisconnectSerial,
  onConnectEspAp,
  onDisconnectEspAp,
  onTare,
  onCalibrate,
  onSaveProfile,
  onActivateProfile,
  onStartSimulator,
  onStopSimulator,
  onSimulatorThrottle,
}) => {
  const [ports, setPorts] = useState<SerialPortInfo[]>([]);
  const [selectedPort, setSelectedPort] = useState('');
  const [espApUrl, setEspApUrl] = useState(DEFAULT_ESP_AP_URL);
  const [espApError, setEspApError] = useState<string | null>(null);
  const [knownWeightG, setKnownWeightG] = useState('500');
  const [profileName, setProfileName] = useState('');
  const [simProfile, setSimProfile] = useState<'step_sweep' | 'ramp_hold' | 'manual_throttle'>('step_sweep');
  const [simPeakG, setSimPeakG] = useState('1400');
  const [busy, setBusy] = useState(false);
  const [lanInfo, setLanInfo] = useState<{ port: number; lanUrls: string[] } | null>(null);
  const [copiedUrl, setCopiedUrl] = useState<string | null>(null);

  useEffect(() => {
    if (!open || !backendConnected) return;
    getDesktopBridge()
      ?.getLanInfo?.()
      .then((info) => setLanInfo(info))
      .catch(() => {});
    onRefreshPorts()
      .then((list) => {
        setPorts(list);
        if (list.length > 0 && !selectedPort) {
          setSelectedPort(list[0].device);
        }
      })
      .catch(() => {});
  }, [open, backendConnected]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const activeDevice = devices.find((d) => d.connected) ?? devices[0] ?? null;
  const simRunning = Boolean(sources?.simulator.running);
  const serialConnected = Boolean(sources?.serial.connected);
  const espApConnected = Boolean(sources?.esp_ap?.connected);
  const espApStatusError = espApError ?? sources?.esp_ap?.last_error ?? null;

  const runBusy = async (fn: () => Promise<void>) => {
    setBusy(true);
    try {
      await fn();
    } finally {
      setBusy(false);
    }
  };

  return (
    <div
      className="sheet-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="Rig and calibration setup"
      onClick={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div className="sheet-dialog">
        <div className="sheet-header">
          <span className="sheet-title">Rig & calibration setup</span>
          <button type="button" className="btn btn-icon" onClick={onClose} aria-label="Close">
            <X size={16} strokeWidth={1.5} />
          </button>
        </div>

        <div className="sheet-body">
          {!backendConnected ? (
            <div className="sheet-section">
              <div className="sheet-section-title">Backend offline</div>
              <div className="sidebar-row-sub">
                Start the FastAPI backend on port 8000 (or launch via the desktop app) to connect ESP8266 hardware,
                tare, or run the simulator. Saved graph files can still be opened and exported offline.
              </div>
            </div>
          ) : (
            <>
              <div className="sheet-section">
                <div className="sheet-row">
                  <span className="sheet-section-title">ESP8266 hardware</span>
                  <span className="mono" style={{ fontSize: 12, color: 'var(--text-secondary)' }}>
                    {activeDevice ? `${activeDevice.device_id} (${activeDevice.transport})` : 'No device connected'}
                  </span>
                </div>
                {activeDevice ? (
                  <div className="sheet-row mono" style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                    <span>Offset: {activeDevice.offset ?? '—'}</span>
                    <span>Scale: {activeDevice.scale_factor?.toFixed(2) ?? '—'}</span>
                    <span>
                      {activeDevice.rssi !== null ? (
                        <>
                          <Wifi size={12} style={{ verticalAlign: -2 }} /> {activeDevice.rssi} dBm
                        </>
                      ) : (
                        'USB / Sim'
                      )}
                    </span>
                  </div>
                ) : null}

                <div className="sheet-row">
                  <select
                    className="bench-input grow"
                    value={selectedPort}
                    onChange={(e) => setSelectedPort(e.target.value)}
                    disabled={serialConnected}
                    aria-label="USB serial port"
                  >
                    {ports.length === 0 ? (
                      <option value="">No USB serial ports detected</option>
                    ) : (
                      ports.map((p) => (
                        <option key={p.device} value={p.device}>
                          {p.device} — {p.description}
                        </option>
                      ))
                    )}
                  </select>
                  <button
                    type="button"
                    className="btn"
                    disabled={busy || serialConnected}
                    onClick={() => runBusy(async () => setPorts(await onRefreshPorts()))}
                  >
                    Refresh
                  </button>
                  {serialConnected ? (
                    <button
                      type="button"
                      className="btn"
                      disabled={busy}
                      onClick={() => runBusy(onDisconnectSerial)}
                    >
                      <Usb size={14} strokeWidth={1.5} />
                      <span>Disconnect</span>
                    </button>
                  ) : (
                    <button
                      type="button"
                      className="btn btn-primary"
                      disabled={busy || !selectedPort}
                      onClick={() => runBusy(() => onConnectSerial(selectedPort, 115200))}
                    >
                      <Usb size={14} strokeWidth={1.5} />
                      <span>Connect</span>
                    </button>
                  )}
                </div>

                <div style={{ borderTop: '1px solid var(--border-subtle)', paddingTop: 10, marginTop: 6, display: 'flex', flexDirection: 'column', gap: 6 }}>
                  <div className="sheet-row">
                    <span className="sheet-section-title" style={{ fontSize: 13 }}>
                      Board&apos;s own Wi-Fi (ThrustBench-Rig)
                    </span>
                    <span className="mono" style={{ fontSize: 12, color: espApConnected ? 'var(--accent-green, #22c55e)' : 'var(--text-muted)' }}>
                      {espApConnected
                        ? `Connected${sources?.esp_ap?.device_id ? ` (${sources.esp_ap.device_id})` : ''}`
                        : 'Not connected'}
                    </span>
                  </div>
                  <div className="sidebar-row-sub">
                    1. Connect this computer&apos;s Wi-Fi to ThrustBench-Rig. 2. Click Connect to Board Wi-Fi.
                  </div>
                  <div className="sheet-row">
                    <input
                      type="text"
                      className="bench-input grow mono"
                      value={espApUrl}
                      onChange={(e) => setEspApUrl(e.target.value)}
                      disabled={espApConnected || busy}
                      placeholder={DEFAULT_ESP_AP_URL}
                      aria-label="Board Wi-Fi WebSocket URL"
                    />
                    {espApConnected ? (
                      <button
                        type="button"
                        className="btn"
                        disabled={busy}
                        onClick={() =>
                          runBusy(async () => {
                            setEspApError(null);
                            await onDisconnectEspAp();
                          })
                        }
                      >
                        <Wifi size={14} strokeWidth={1.5} />
                        <span>Disconnect</span>
                      </button>
                    ) : (
                      <button
                        type="button"
                        className="btn btn-primary"
                        disabled={busy || !espApUrl.trim()}
                        onClick={() =>
                          runBusy(async () => {
                            setEspApError(null);
                            try {
                              await onConnectEspAp(espApUrl.trim());
                            } catch (err) {
                              setEspApError(err instanceof Error ? err.message : String(err));
                            }
                          })
                        }
                      >
                        <Wifi size={14} strokeWidth={1.5} />
                        <span>Connect to Board Wi-Fi</span>
                      </button>
                    )}
                  </div>
                  {espApStatusError ? (
                    <div className="sidebar-row-sub" style={{ color: 'var(--accent-red, #ef4444)' }}>
                      {espApStatusError}
                    </div>
                  ) : null}
                </div>
              </div>

              <div className="sheet-section">
                <div className="sheet-section-title">Load-cell calibration</div>
                <div className="sheet-row">
                  <button
                    type="button"
                    className="btn"
                    disabled={busy || !activeDevice?.connected}
                    onClick={() => runBusy(() => onTare(20))}
                  >
                    1. Tare unloaded (20 samples)
                  </button>

                  <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                    <input
                      type="number"
                      className="bench-input"
                      style={{ width: 96 }}
                      value={knownWeightG}
                      onChange={(e) => setKnownWeightG(e.target.value)}
                      min={1}
                      step={10}
                      aria-label="Known calibration weight in grams"
                    />
                    <span className="mono" style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                      g
                    </span>
                    <button
                      type="button"
                      className="btn"
                      disabled={busy || !activeDevice?.connected || Number(knownWeightG) <= 0}
                      onClick={() => runBusy(() => onCalibrate(Number(knownWeightG), 20))}
                    >
                      2. Calibrate
                    </button>
                  </div>
                </div>

                {activeDevice?.offset !== null && activeDevice?.scale_factor ? (
                  <div className="sheet-row" style={{ marginTop: 4 }}>
                    <input
                      type="text"
                      className="bench-input grow"
                      placeholder="Profile name (e.g. 5kg-loadcell-rig)"
                      value={profileName}
                      onChange={(e) => setProfileName(e.target.value)}
                    />
                    <button
                      type="button"
                      className="btn"
                      disabled={busy || !profileName.trim()}
                      onClick={() =>
                        runBusy(async () => {
                          await onSaveProfile(
                            profileName.trim(),
                            activeDevice.offset!,
                            activeDevice.scale_factor!,
                          );
                          setProfileName('');
                        })
                      }
                    >
                      Save profile
                    </button>
                  </div>
                ) : null}

                {profiles.length > 0 ? (
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 4, marginTop: 4 }}>
                    {profiles.map((p) => (
                      <div key={p.id} className="sheet-row">
                        <span className="mono" style={{ fontSize: 12 }}>
                          {p.name} ({p.scale_factor.toFixed(1)} cnt/g)
                        </span>
                        <button
                          type="button"
                          className={`btn${p.is_active ? ' btn-primary' : ''}`}
                          disabled={busy || p.is_active}
                          onClick={() => runBusy(() => onActivateProfile(p.id))}
                        >
                          {p.is_active ? 'Active' : 'Activate'}
                        </button>
                      </div>
                    ))}
                  </div>
                ) : null}
              </div>

              <div className="sheet-section">
                <div className="sheet-row">
                  <span className="sheet-section-title">Bench simulator</span>
                  <span className="mono" style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                    {simRunning ? `Running (${sources?.simulator.profile})` : 'Stopped'}
                  </span>
                </div>

                <div className="sheet-row">
                  <select
                    className="bench-input"
                    value={simProfile}
                    onChange={(e) => setSimProfile(e.target.value as typeof simProfile)}
                    disabled={simRunning}
                    aria-label="Simulator profile"
                  >
                    <option value="step_sweep">Step sweep</option>
                    <option value="ramp_hold">Ramp & hold</option>
                    <option value="manual_throttle">Manual RC throttle</option>
                  </select>

                  <input
                    type="number"
                    className="bench-input"
                    style={{ width: 96 }}
                    value={simPeakG}
                    onChange={(e) => setSimPeakG(e.target.value)}
                    disabled={simRunning}
                    min={100}
                    step={100}
                    aria-label="Simulator peak thrust in grams"
                  />

                  {simRunning ? (
                    <button type="button" className="btn" disabled={busy} onClick={() => runBusy(onStopSimulator)}>
                      <Square size={14} strokeWidth={1.5} />
                      <span>Stop simulator</span>
                    </button>
                  ) : (
                    <button
                      type="button"
                      className="btn btn-primary"
                      disabled={busy}
                      onClick={() =>
                        runBusy(() =>
                          onStartSimulator({
                            profile: simProfile,
                            rate_hz: 50,
                            peak_thrust_g: Math.max(100, Number(simPeakG) || 1400),
                            noise_g: 1.5,
                          }),
                        )
                      }
                    >
                      <Play size={14} strokeWidth={1.5} />
                      <span>Start simulator</span>
                    </button>
                  )}
                </div>

                {simRunning && sources?.simulator.profile === 'manual_throttle' ? (
                  <div className="sheet-row" style={{ marginTop: 4 }}>
                    <span style={{ fontSize: 12, color: 'var(--text-secondary)' }}>RC throttle</span>
                    <input
                      type="range"
                      min={0}
                      max={1}
                      step={0.01}
                      value={sources.simulator.target_throttle}
                      onChange={(e) => onSimulatorThrottle(Number(e.target.value))}
                      style={{ flex: 1 }}
                    />
                    <span className="mono" style={{ width: 42, textAlign: 'right' }}>
                      {Math.round(sources.simulator.target_throttle * 100)}%
                    </span>
                  </div>
                ) : null}
              </div>

              <div className="sheet-section">
                <div className="sheet-row">
                  <span className="sheet-section-title">Mobile app & Wi-Fi server</span>
                  <span className="mono" style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                    Port {lanInfo?.port ?? 8000}
                  </span>
                </div>
                <div className="sidebar-row-sub">
                  Enter one of these addresses in the iPhone or Android app under Rig → Via Computer
                  while on the same Wi-Fi network.
                </div>
                {lanInfo && lanInfo.lanUrls.length > 0 ? (
                  <div style={{ display: 'flex', flexDirection: 'column', gap: 6, marginTop: 4 }}>
                    {lanInfo.lanUrls.map((url) => (
                      <div key={url} className="sheet-row">
                        <span className="mono" style={{ fontSize: 12, color: 'var(--text-primary)' }}>
                          {url}
                        </span>
                        <button
                          type="button"
                          className="btn"
                          onClick={() => {
                            navigator.clipboard?.writeText(url).catch(() => {});
                            setCopiedUrl(url);
                            setTimeout(() => setCopiedUrl((prev) => (prev === url ? null : prev)), 1800);
                          }}
                        >
                          {copiedUrl === url ? <Check size={13} strokeWidth={1.5} /> : <Copy size={13} strokeWidth={1.5} />}
                          <span>{copiedUrl === url ? 'Copied' : 'Copy'}</span>
                        </button>
                      </div>
                    ))}
                  </div>
                ) : (
                  <div className="mono" style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                    {typeof window !== 'undefined' ? window.location.origin : 'http://127.0.0.1:8000'}
                  </div>
                )}
              </div>
            </>
          )}
        </div>
      </div>
    </div>
  );
};
