import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { ThrustBackendClient } from './core/api';
import { parseAnyGraphFile } from './core/formats';
import type {
  CalibrationProfile,
  DeviceState,
  ExportFormat,
  LiveSamplePayload,
  LoadedGraphDocument,
  RunMetadata,
  SourcesStatusResponse,
  ThrustSample,
  ThrustUnit,
  TimeUnit,
} from './core/types';
import { computeRunStats, formatThrust } from './core/units';
import { RigSetupPanel } from './components/RigSetupPanel';
import { Sidebar } from './components/Sidebar';
import { TelemetryStrip } from './components/TelemetryStrip';
import { ThrustChart } from './components/ThrustChart';
import { Toolbar } from './components/Toolbar';
import { exportGraphDocument, getDesktopBridge } from './utils/exportIo';

const MAX_LIVE_BUFFER = 5000;

function livePayloadToSample(p: LiveSamplePayload, fallbackBaseTs: number): ThrustSample {
  return {
    seq: p.seq,
    device_id: p.device_id,
    device_ms: p.device_ms,
    elapsed_s: p.elapsed_s !== null ? p.elapsed_s : Math.max(0, p.server_ts - fallbackBaseTs),
    server_ts: p.server_ts,
    raw: p.raw,
    thrust_g: p.thrust_g,
    rate_hz: p.rate_hz,
    tared: p.tared,
  };
}

export const App: React.FC = () => {
  const client = useMemo(() => new ThrustBackendClient(), []);
  const desktop = getDesktopBridge();
  const fileInputRef = useRef<HTMLInputElement | null>(null);

  const [sidebarOpen, setSidebarOpen] = useState(true);
  const [rigOpen, setRigOpen] = useState(false);
  const [dragActive, setDragActive] = useState(false);

  const [timeUnit, setTimeUnit] = useState<TimeUnit>('s');
  const [thrustUnit, setThrustUnit] = useState<ThrustUnit>('n');
  const [liveWindowSec, setLiveWindowSec] = useState(30);
  const [domainS, setDomainS] = useState<[number, number] | null>(null);

  const [backendConnected, setBackendConnected] = useState(false);
  const [devices, setDevices] = useState<DeviceState[]>([]);
  const [sources, setSources] = useState<SourcesStatusResponse | null>(null);
  const [profiles, setProfiles] = useState<CalibrationProfile[]>([]);
  const [runs, setRuns] = useState<RunMetadata[]>([]);
  const [activeRun, setActiveRun] = useState<RunMetadata | null>(null);

  const [liveSamples, setLiveSamples] = useState<ThrustSample[]>([]);
  const [recordingSamples, setRecordingSamples] = useState<ThrustSample[]>([]);
  const liveBaseTsRef = useRef<number | null>(null);

  const [dbCache, setDbCache] = useState<Record<number, LoadedGraphDocument>>({});
  const [openedFiles, setOpenedFiles] = useState<LoadedGraphDocument[]>([]);
  const [activeViewKey, setActiveViewKey] = useState<string>('live');
  const [compareSourceId, setCompareSourceId] = useState<string | null>(null);
  const [hoveredSample, setHoveredSample] = useState<ThrustSample | null>(null);

  // Pre-test metadata inputs
  const [runName, setRunName] = useState('');
  const [motorName, setMotorName] = useState('');
  const [propName, setPropName] = useState('');
  const [batteryInfo, setBatteryInfo] = useState('');

  const [toast, setToast] = useState<{ text: string; isError?: boolean } | null>(null);
  const toastTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  const showToast = useCallback((text: string, isError = false) => {
    setToast({ text, isError });
    if (toastTimerRef.current) clearTimeout(toastTimerRef.current);
    toastTimerRef.current = setTimeout(() => setToast(null), 3500);
  }, []);

  const refreshRunsAndProfiles = useCallback(async () => {
    try {
      const [runList, profList] = await Promise.all([
        client.listRuns(200),
        client.listCalibrationProfiles(),
      ]);
      setRuns(runList);
      setProfiles(profList);
    } catch {
      // backend may be offline
    }
  }, [client]);

  // Connect live WebSocket + initial sync
  useEffect(() => {
    let active = true;
    const disconnect = client.connectLiveWebSocket({
      onOpen: () => {
        if (!active) return;
        setBackendConnected(true);
        refreshRunsAndProfiles();
      },
      onClose: () => {
        if (!active) return;
        setBackendConnected(false);
      },
      onEvent: (evt) => {
        if (!active) return;
        if (evt.type === 'snapshot') {
          setDevices(evt.devices);
          setSources(evt.sources);
          setActiveRun(evt.active_run);
          if (evt.recent_samples.length > 0) {
            const base = evt.recent_samples[0].server_ts;
            liveBaseTsRef.current = base;
            setLiveSamples(evt.recent_samples.map((s) => livePayloadToSample(s, base)));
          }
          if (evt.active_run?.id) {
            client
              .getRunExportJson(evt.active_run.id)
              .then((res) => {
                if (active) setRecordingSamples(res.samples);
              })
              .catch(() => {});
          }
        } else if (evt.type === 'sample') {
          const s = evt.sample;
          if (liveBaseTsRef.current === null) {
            liveBaseTsRef.current = s.server_ts;
          }
          const converted = livePayloadToSample(s, liveBaseTsRef.current);
          setLiveSamples((prev) => {
            const next = prev.length >= MAX_LIVE_BUFFER ? prev.slice(prev.length - MAX_LIVE_BUFFER + 1) : prev.slice();
            next.push(converted);
            return next;
          });
          if (evt.run_id !== null) {
            setRecordingSamples((prev) => [...prev, converted]);
          }
          setDevices((prev) =>
            prev.map((d) =>
              d.device_id === s.device_id
                ? { ...d, last_rate_hz: s.rate_hz, last_thrust_g: s.thrust_g, tared: s.tared }
                : d,
            ),
          );
        } else if (evt.type === 'run_event') {
          if (evt.event === 'started') {
            setActiveRun(evt.run);
            setRecordingSamples([]);
            setActiveViewKey('live');
            setDomainS(null);
            refreshRunsAndProfiles();
          } else if (evt.event === 'stopped') {
            setActiveRun(null);
            refreshRunsAndProfiles();
            if (evt.run.id) {
              const stoppedId = evt.run.id;
              client
                .getRunExportJson(stoppedId)
                .then((res) => {
                  const doc: LoadedGraphDocument = {
                    sourceId: `run:${stoppedId}`,
                    origin: 'database',
                    run: res.run,
                    samples: res.samples,
                  };
                  setDbCache((prev) => ({ ...prev, [stoppedId]: doc }));
                  setActiveViewKey(`run:${stoppedId}`);
                  setDomainS(null);
                })
                .catch(() => {});
            }
          } else if (evt.event === 'deleted') {
            refreshRunsAndProfiles();
          }
        } else if (evt.type === 'device_event') {
          client
            .getStatus()
            .then((st) => {
              if (!active) return;
              setDevices(st.devices);
              setSources(st.sources);
            })
            .catch(() => {});
        }
      },
    });

    return () => {
      active = false;
      disconnect();
    };
  }, [client, refreshRunsAndProfiles]);

  const loadRunById = useCallback(
    async (runId: number): Promise<LoadedGraphDocument | null> => {
      if (dbCache[runId]) return dbCache[runId];
      try {
        const res = await client.getRunExportJson(runId);
        const doc: LoadedGraphDocument = {
          sourceId: `run:${runId}`,
          origin: 'database',
          run: res.run,
          samples: res.samples,
        };
        setDbCache((prev) => ({ ...prev, [runId]: doc }));
        return doc;
      } catch (err) {
        showToast(err instanceof Error ? err.message : 'Failed to load run', true);
        return null;
      }
    },
    [client, dbCache, showToast],
  );

  const handleSelectRun = useCallback(
    async (runId: number) => {
      await loadRunById(runId);
      setActiveViewKey(`run:${runId}`);
      setDomainS(null);
      setHoveredSample(null);
    },
    [loadRunById],
  );

  const handleToggleCompareRun = useCallback(
    async (runId: number) => {
      const key = `run:${runId}`;
      if (compareSourceId === key) {
        setCompareSourceId(null);
        return;
      }
      const doc = await loadRunById(runId);
      if (doc) setCompareSourceId(key);
    },
    [compareSourceId, loadRunById],
  );

  const handleDeleteRun = useCallback(
    async (runId: number) => {
      try {
        await client.deleteRun(runId);
        setDbCache((prev) => {
          const next = { ...prev };
          delete next[runId];
          return next;
        });
        if (activeViewKey === `run:${runId}`) setActiveViewKey('live');
        if (compareSourceId === `run:${runId}`) setCompareSourceId(null);
        refreshRunsAndProfiles();
        showToast('Run deleted');
      } catch (err) {
        showToast(err instanceof Error ? err.message : 'Delete failed', true);
      }
    },
    [client, activeViewKey, compareSourceId, refreshRunsAndProfiles, showToast],
  );

  const openParsedFile = useCallback(
    (fileName: string, content: string) => {
      try {
        const doc = parseAnyGraphFile(fileName, content);
        setOpenedFiles((prev) => [doc, ...prev]);
        setActiveViewKey(doc.sourceId);
        setDomainS(null);
        setHoveredSample(null);
        showToast(`Opened ${fileName} (${doc.samples.length.toLocaleString()} samples)`);
      } catch (err) {
        showToast(err instanceof Error ? err.message : `Could not parse ${fileName}`, true);
      }
    },
    [showToast],
  );

  const handleOpenFile = useCallback(async () => {
    if (desktop) {
      const result = await desktop.openGraphDialog();
      if (result) {
        openParsedFile(result.fileName, result.content);
      }
      return;
    }
    fileInputRef.current?.click();
  }, [desktop, openParsedFile]);

  const activeDevice = devices.find((d) => d.connected) ?? devices[0] ?? null;
  const isRecording = activeRun !== null && activeRun.status === 'recording';
  const mode: 'live' | 'recording' | 'review' =
    activeViewKey === 'live' ? (isRecording ? 'recording' : 'live') : 'review';

  const activeDocument: LoadedGraphDocument | null = useMemo(() => {
    if (activeViewKey.startsWith('run:')) {
      const id = Number(activeViewKey.slice(4));
      return dbCache[id] ?? null;
    }
    if (activeViewKey.startsWith('file:')) {
      return openedFiles.find((f) => f.sourceId === activeViewKey) ?? null;
    }
    if (isRecording && activeRun) {
      return {
        sourceId: 'live-recording',
        origin: 'live',
        run: activeRun,
        samples: recordingSamples,
      };
    }
    if (liveSamples.length > 0) {
      return {
        sourceId: 'live-buffer',
        origin: 'live',
        run: {
          name: 'Live bench capture',
          motor_name: motorName,
          prop_name: propName,
          battery_info: batteryInfo,
          notes: '',
          status: 'completed',
          started_at: new Date().toISOString(),
          ended_at: null,
          sample_count: liveSamples.length,
          duration_s: 0,
          peak_thrust_g: 0,
          peak_thrust_n: 0,
          peak_thrust_kgf: 0,
          avg_thrust_g: 0,
          avg_thrust_n: 0,
          avg_thrust_kgf: 0,
          total_impulse_ns: 0,
        },
        samples: liveSamples,
      };
    }
    return null;
  }, [activeViewKey, dbCache, openedFiles, isRecording, activeRun, recordingSamples, liveSamples, motorName, propName, batteryInfo]);

  const displayedSamples = useMemo(() => {
    if (mode === 'review') {
      return activeDocument?.samples ?? [];
    }
    if (mode === 'recording') {
      return recordingSamples;
    }
    if (liveSamples.length === 0) return [];
    const last = liveSamples[liveSamples.length - 1].elapsed_s;
    const cutoff = last - liveWindowSec;
    return liveSamples.filter((s) => s.elapsed_s >= cutoff);
  }, [mode, activeDocument, recordingSamples, liveSamples, liveWindowSec]);

  const comparisonDoc: LoadedGraphDocument | null = useMemo(() => {
    if (!compareSourceId || compareSourceId === activeViewKey) return null;
    if (compareSourceId.startsWith('run:')) {
      const id = Number(compareSourceId.slice(4));
      return dbCache[id] ?? null;
    }
    return openedFiles.find((f) => f.sourceId === compareSourceId) ?? null;
  }, [compareSourceId, activeViewKey, dbCache, openedFiles]);

  const stats = useMemo(() => computeRunStats(displayedSamples), [displayedSamples]);
  const currentSample = displayedSamples.length > 0 ? displayedSamples[displayedSamples.length - 1] : null;

  const handleToggleRecord = useCallback(async () => {
    if (!backendConnected) {
      showToast('Backend is offline', true);
      return;
    }
    try {
      if (isRecording) {
        await client.stopRun();
        showToast('Recording saved');
      } else {
        setActiveViewKey('live');
        await client.startRun({
          name: runName.trim(),
          motor_name: motorName.trim(),
          prop_name: propName.trim(),
          battery_info: batteryInfo.trim(),
        });
        showToast('Recording started');
      }
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Recording command failed', true);
    }
  }, [backendConnected, isRecording, client, runName, motorName, propName, batteryInfo, showToast]);

  const handleTare = useCallback(async () => {
    try {
      await client.tareDevice(20);
      showToast('Load cell tared');
    } catch (err) {
      showToast(err instanceof Error ? err.message : 'Tare failed', true);
    }
  }, [client, showToast]);

  const handleExport = useCallback(
    async (format: ExportFormat) => {
      if (!activeDocument || activeDocument.samples.length === 0) {
        showToast('No graph data to export', true);
        return;
      }
      const isDark = window.matchMedia('(prefers-color-scheme: dark)').matches;
      try {
        const res = await exportGraphDocument(activeDocument, format, {
          timeUnit,
          thrustUnit,
          comparisonDoc,
          theme: isDark ? 'dark' : 'light',
          domainS,
        });
        if (res.saved) {
          showToast(`Exported ${res.fileName}`);
        }
      } catch (err) {
        showToast(err instanceof Error ? err.message : 'Export failed', true);
      }
    },
    [activeDocument, timeUnit, thrustUnit, comparisonDoc, domainS, showToast],
  );

  // Sync Electron menu state & listen for native menu commands
  useEffect(() => {
    if (!desktop) return;
    desktop.syncMenuState({
      isRecording,
      hasDocument: Boolean(activeDocument && activeDocument.samples.length > 0),
      timeUnit,
      thrustUnit,
    });
  }, [desktop, isRecording, activeDocument, timeUnit, thrustUnit]);

  useEffect(() => {
    if (!desktop) return;
    const offCmd = desktop.onMenuCommand((cmd) => {
      switch (cmd.type) {
        case 'open-file':
          handleOpenFile();
          break;
        case 'export':
          if (typeof cmd.payload === 'string') handleExport(cmd.payload as ExportFormat);
          break;
        case 'toggle-record':
          handleToggleRecord();
          break;
        case 'tare':
          handleTare();
          break;
        case 'toggle-sidebar':
          setSidebarOpen((v) => !v);
          break;
        case 'reset-zoom':
          setDomainS(null);
          break;
        case 'open-rig':
          setRigOpen(true);
          break;
        case 'set-time-unit':
          if (cmd.payload === 's' || cmd.payload === 'ms') setTimeUnit(cmd.payload);
          break;
        case 'set-thrust-unit':
          if (typeof cmd.payload === 'string') setThrustUnit(cmd.payload as ThrustUnit);
          break;
      }
    });
    const offFile = desktop.onOpenedFile((file) => {
      openParsedFile(file.fileName, file.content);
    });
    return () => {
      offCmd();
      offFile();
    };
  }, [desktop, handleOpenFile, handleExport, handleToggleRecord, handleTare, openParsedFile]);

  // Global keyboard shortcuts
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      const isTyping =
        target?.tagName === 'INPUT' ||
        target?.tagName === 'TEXTAREA' ||
        target?.tagName === 'SELECT' ||
        target?.isContentEditable;

      const mod = e.metaKey || e.ctrlKey;
      if (mod && e.key.toLowerCase() === 'o') {
        e.preventDefault();
        handleOpenFile();
      } else if (mod && e.key.toLowerCase() === 'b') {
        e.preventDefault();
        setSidebarOpen((v) => !v);
      } else if (mod && e.key.toLowerCase() === 't') {
        e.preventDefault();
        if (activeDevice?.connected) handleTare();
      } else if (mod && e.key === '0') {
        e.preventDefault();
        setDomainS(null);
      } else if (e.code === 'Space' && !isTyping && target?.tagName !== 'BUTTON') {
        e.preventDefault();
        if (backendConnected && (activeDevice?.connected || isRecording)) {
          handleToggleRecord();
        }
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [handleOpenFile, handleTare, handleToggleRecord, activeDevice, backendConnected, isRecording]);

  const title =
    mode === 'review' && activeDocument
      ? activeDocument.run.name
      : isRecording && activeRun
        ? activeRun.name
        : 'Live bench';
  const subtitle =
    mode === 'review' && activeDocument
      ? [activeDocument.run.motor_name, activeDocument.run.prop_name].filter(Boolean).join(' · ')
      : [motorName, propName, batteryInfo].filter(Boolean).join(' · ');

  return (
    <div
      className={`app-shell${dragActive ? ' drag-active' : ''}`}
      onDragOver={(e) => {
        e.preventDefault();
        setDragActive(true);
      }}
      onDragLeave={(e) => {
        if (e.currentTarget === e.target) setDragActive(false);
      }}
      onDrop={(e) => {
        e.preventDefault();
        setDragActive(false);
        const file = e.dataTransfer.files?.[0];
        if (!file) return;
        file.text().then((content) => openParsedFile(file.name, content));
      }}
    >
      <input
        ref={fileInputRef}
        type="file"
        accept=".csv,.tsv,.json,.thrust.json,.eng"
        style={{ display: 'none' }}
        onChange={(e) => {
          const file = e.target.files?.[0];
          if (!file) return;
          file.text().then((content) => openParsedFile(file.name, content));
          e.target.value = '';
        }}
      />

      <Toolbar
        isMacDesktop={desktop?.platform === 'darwin'}
        sidebarOpen={sidebarOpen}
        onToggleSidebar={() => setSidebarOpen((v) => !v)}
        title={title}
        subtitle={subtitle}
        timeUnit={timeUnit}
        onChangeTimeUnit={setTimeUnit}
        thrustUnit={thrustUnit}
        onChangeThrustUnit={setThrustUnit}
        isRecording={isRecording}
        canRecord={backendConnected && Boolean(activeDevice?.connected)}
        onToggleRecord={handleToggleRecord}
        canTare={backendConnected && Boolean(activeDevice?.connected) && !isRecording}
        onTare={handleTare}
        onOpenFile={handleOpenFile}
        canExport={Boolean(activeDocument && activeDocument.samples.length > 0)}
        onExport={handleExport}
        onOpenRigSetup={() => setRigOpen(true)}
      />

      <div className="workspace-body">
        <Sidebar
          open={sidebarOpen}
          activeViewKey={activeViewKey}
          onSelectLive={() => {
            setActiveViewKey('live');
            setDomainS(null);
            setHoveredSample(null);
          }}
          backendConnected={backendConnected}
          deviceConnected={Boolean(activeDevice?.connected)}
          sampleRateHz={activeDevice?.last_rate_hz ?? null}
          isRecording={isRecording}
          runs={runs}
          onSelectRun={handleSelectRun}
          onDeleteRun={handleDeleteRun}
          openedFiles={openedFiles}
          onSelectFile={(sourceId) => {
            setActiveViewKey(sourceId);
            setDomainS(null);
            setHoveredSample(null);
          }}
          onCloseFile={(sourceId) => {
            setOpenedFiles((prev) => prev.filter((f) => f.sourceId !== sourceId));
            if (activeViewKey === sourceId) setActiveViewKey('live');
            if (compareSourceId === sourceId) setCompareSourceId(null);
          }}
          onOpenFileDialog={handleOpenFile}
          compareSourceId={compareSourceId}
          onToggleCompareRun={handleToggleCompareRun}
          onToggleCompareFile={(sourceId) =>
            setCompareSourceId((prev) => (prev === sourceId ? null : sourceId))
          }
          thrustUnit={thrustUnit}
        />

        <main className="main-pane">
          <TelemetryStrip
            mode={mode}
            stats={stats}
            currentSample={currentSample}
            hoveredSample={hoveredSample}
            timeUnit={timeUnit}
            thrustUnit={thrustUnit}
          />

          {mode !== 'review' ? (
            <section className="bench-bar" aria-label="Test run metadata and load-cell stability">
              <div className="bench-fields">
                <input
                  type="text"
                  className="bench-input grow"
                  placeholder="Run name (optional)"
                  value={runName}
                  onChange={(e) => setRunName(e.target.value)}
                  disabled={isRecording}
                  aria-label="Run name"
                />
                <input
                  type="text"
                  className="bench-input"
                  placeholder="Motor (e.g. 2207 1800KV)"
                  value={motorName}
                  onChange={(e) => setMotorName(e.target.value)}
                  disabled={isRecording}
                  aria-label="Motor name"
                />
                <input
                  type="text"
                  className="bench-input"
                  placeholder="Propeller (e.g. 5x4.3x3)"
                  value={propName}
                  onChange={(e) => setPropName(e.target.value)}
                  disabled={isRecording}
                  aria-label="Propeller name"
                />
                <input
                  type="text"
                  className="bench-input"
                  placeholder="Battery (e.g. 6S 1300mAh)"
                  value={batteryInfo}
                  onChange={(e) => setBatteryInfo(e.target.value)}
                  disabled={isRecording}
                  aria-label="Battery info"
                />
              </div>

              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <span
                  className={`stability-pill ${activeDevice?.tared ? 'tared' : activeDevice ? 'untared' : ''}`}
                  title="Load-cell tare status and short-window noise ripple"
                >
                  {activeDevice
                    ? `${activeDevice.tared ? 'Tared' : 'Untared'} · ±${formatThrust(stats.stabilityRippleG, thrustUnit)}`
                    : 'No ESP connected'}
                </span>
                <span className="keycap">Space</span>
              </div>
            </section>
          ) : null}

          <ThrustChart
            mode={mode}
            samples={displayedSamples}
            comparisonDoc={comparisonDoc}
            timeUnit={timeUnit}
            thrustUnit={thrustUnit}
            liveWindowSec={liveWindowSec}
            onChangeLiveWindowSec={setLiveWindowSec}
            onHoverSample={setHoveredSample}
            domainS={domainS}
            onChangeDomainS={setDomainS}
            onOpenFile={handleOpenFile}
            onOpenRigSetup={() => setRigOpen(true)}
          />
        </main>
      </div>

      <RigSetupPanel
        open={rigOpen}
        onClose={() => setRigOpen(false)}
        backendConnected={backendConnected}
        devices={devices}
        sources={sources}
        profiles={profiles}
        onRefreshPorts={() => client.listSerialPorts()}
        onConnectSerial={async (port, baud) => {
          await client.connectSerial(port, baud);
          showToast(`Connected ${port}`);
        }}
        onDisconnectSerial={async () => {
          await client.disconnectSerial();
          showToast('Serial disconnected');
        }}
        onConnectEspAp={async (url) => {
          await client.connectEspAp(url);
          showToast('Connected to Board Wi-Fi');
        }}
        onDisconnectEspAp={async () => {
          await client.disconnectEspAp();
          showToast('Board Wi-Fi disconnected');
        }}
        onTare={async (samplesCount) => {
          await client.tareDevice(samplesCount);
          showToast('Load cell tared');
        }}
        onCalibrate={async (weightG, samplesCount) => {
          await client.calibrateDevice(weightG, samplesCount);
          showToast(`Calibrated at ${weightG} g`);
        }}
        onSaveProfile={async (name, offset, scaleFactor) => {
          await client.createCalibrationProfile({
            name,
            offset,
            scale_factor: scaleFactor,
            activate: true,
          });
          refreshRunsAndProfiles();
          showToast(`Saved profile ${name}`);
        }}
        onActivateProfile={async (id) => {
          await client.activateCalibrationProfile(id);
          refreshRunsAndProfiles();
          showToast('Calibration profile activated');
        }}
        onStartSimulator={async (opts) => {
          await client.startSimulator(opts);
          showToast('Simulator started');
        }}
        onStopSimulator={async () => {
          await client.stopSimulator();
          showToast('Simulator stopped');
        }}
        onSimulatorThrottle={async (throttle) => {
          await client.setSimulatorThrottle(throttle);
        }}
      />

      {toast ? (
        <div className={`status-banner${toast.isError ? ' error' : ''}`} role="status">
          <span>{toast.text}</span>
        </div>
      ) : null}
    </div>
  );
};
