import React, { useEffect, useRef, useState } from 'react';
import {
  Download,
  FolderOpen,
  PanelLeft,
  Scale,
  SlidersHorizontal,
  Square,
  Circle,
} from 'lucide-react';
import type { ExportFormat, ThrustUnit, TimeUnit } from '../core/types';
import { THRUST_UNITS, TIME_UNITS } from '../core/units';

interface ToolbarProps {
  isMacDesktop: boolean;
  sidebarOpen: boolean;
  onToggleSidebar: () => void;
  title: string;
  subtitle: string;
  timeUnit: TimeUnit;
  onChangeTimeUnit: (unit: TimeUnit) => void;
  thrustUnit: ThrustUnit;
  onChangeThrustUnit: (unit: ThrustUnit) => void;
  isRecording: boolean;
  canRecord: boolean;
  onToggleRecord: () => void;
  canTare: boolean;
  onTare: () => void;
  onOpenFile: () => void;
  canExport: boolean;
  onExport: (format: ExportFormat) => void;
  onOpenRigSetup: () => void;
}

export const Toolbar: React.FC<ToolbarProps> = ({
  isMacDesktop,
  sidebarOpen,
  onToggleSidebar,
  title,
  subtitle,
  timeUnit,
  onChangeTimeUnit,
  thrustUnit,
  onChangeThrustUnit,
  isRecording,
  canRecord,
  onToggleRecord,
  canTare,
  onTare,
  onOpenFile,
  canExport,
  onExport,
  onOpenRigSetup,
}) => {
  const [exportOpen, setExportOpen] = useState(false);
  const exportRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    if (!exportOpen) return;
    const onPointerDown = (e: PointerEvent) => {
      if (exportRef.current && !exportRef.current.contains(e.target as Node)) {
        setExportOpen(false);
      }
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setExportOpen(false);
    };
    window.addEventListener('pointerdown', onPointerDown);
    window.addEventListener('keydown', onKeyDown);
    return () => {
      window.removeEventListener('pointerdown', onPointerDown);
      window.removeEventListener('keydown', onKeyDown);
    };
  }, [exportOpen]);

  return (
    <header className={`toolbar${isMacDesktop ? ' macos-inset' : ''}`}>
      <div className="toolbar-group">
        <button
          type="button"
          className="btn btn-icon"
          onClick={onToggleSidebar}
          title={sidebarOpen ? 'Hide sidebar (⌘B)' : 'Show sidebar (⌘B)'}
          aria-label={sidebarOpen ? 'Hide sidebar' : 'Show sidebar'}
        >
          <PanelLeft size={16} strokeWidth={1.5} />
        </button>

        <div className="toolbar-title-block">
          <span className="toolbar-title">{title}</span>
          {subtitle ? <span className="toolbar-subtitle">{subtitle}</span> : null}
        </div>
      </div>

      <div className="toolbar-group">
        <div className="segmented" role="group" aria-label="Time axis unit">
          {TIME_UNITS.map((u) => (
            <button
              key={u.id}
              type="button"
              className={`segmented-btn${timeUnit === u.id ? ' active' : ''}`}
              onClick={() => onChangeTimeUnit(u.id)}
              title={`X-axis in ${u.label}`}
            >
              {u.symbol}
            </button>
          ))}
        </div>

        <div className="segmented" role="group" aria-label="Thrust force unit">
          {THRUST_UNITS.map((u) => (
            <button
              key={u.id}
              type="button"
              className={`segmented-btn${thrustUnit === u.id ? ' active' : ''}`}
              onClick={() => onChangeThrustUnit(u.id)}
              title={`Y-axis in ${u.label}`}
            >
              {u.symbol}
            </button>
          ))}
        </div>
      </div>

      <div className="toolbar-group">
        <button
          type="button"
          className="btn"
          onClick={onOpenRigSetup}
          title="Rig, serial, calibration, and simulator setup"
        >
          <SlidersHorizontal size={15} strokeWidth={1.5} />
          <span>Rig</span>
        </button>

        <button
          type="button"
          className="btn"
          disabled={!canTare}
          onClick={onTare}
          title="Zero / Tare load cell"
        >
          <Scale size={15} strokeWidth={1.5} />
          <span>Tare</span>
        </button>

        <button type="button" className="btn" onClick={onOpenFile} title="Open saved graph file">
          <FolderOpen size={15} strokeWidth={1.5} />
          <span>Open</span>
        </button>

        <div className="menu-anchor" ref={exportRef}>
          <button
            type="button"
            className="btn"
            disabled={!canExport}
            onClick={() => setExportOpen((v) => !v)}
            aria-expanded={exportOpen}
            aria-haspopup="menu"
          >
            <Download size={15} strokeWidth={1.5} />
            <span>Export</span>
          </button>

          {exportOpen ? (
            <div className="menu-popover" role="menu" aria-label="Export graph">
              <div className="menu-section-label">Direct graph data</div>
              <button
                type="button"
                role="menuitem"
                className="menu-item"
                onClick={() => {
                  setExportOpen(false);
                  onExport('csv');
                }}
              >
                <span>CSV telemetry table</span>
                <span className="menu-item-meta">.csv</span>
              </button>
              <button
                type="button"
                role="menuitem"
                className="menu-item"
                onClick={() => {
                  setExportOpen(false);
                  onExport('thrust-json');
                }}
              >
                <span>Thrust Run document</span>
                <span className="menu-item-meta">.thrust.json</span>
              </button>
              <button
                type="button"
                role="menuitem"
                className="menu-item"
                onClick={() => {
                  setExportOpen(false);
                  onExport('eng');
                }}
              >
                <span>RASP thrust curve</span>
                <span className="menu-item-meta">.eng</span>
              </button>

              <div className="menu-divider" />
              <div className="menu-section-label">Graph figure</div>
              <button
                type="button"
                role="menuitem"
                className="menu-item"
                onClick={() => {
                  setExportOpen(false);
                  onExport('svg');
                }}
              >
                <span>Vector graphic</span>
                <span className="menu-item-meta">.svg</span>
              </button>
              <button
                type="button"
                role="menuitem"
                className="menu-item"
                onClick={() => {
                  setExportOpen(false);
                  onExport('png');
                }}
              >
                <span>High-DPI image</span>
                <span className="menu-item-meta">.png</span>
              </button>
            </div>
          ) : null}
        </div>

        <button
          type="button"
          className={`btn ${isRecording ? 'btn-recording' : 'btn-primary'}`}
          disabled={!canRecord && !isRecording}
          onClick={onToggleRecord}
          title={isRecording ? 'Stop recording (Space)' : 'Start recording (Space)'}
        >
          {isRecording ? (
            <>
              <Square size={14} strokeWidth={1.75} fill="currentColor" />
              <span>Stop</span>
            </>
          ) : (
            <>
              <Circle size={13} strokeWidth={1.75} fill="currentColor" />
              <span>Record</span>
            </>
          )}
        </button>
      </div>
    </header>
  );
};
