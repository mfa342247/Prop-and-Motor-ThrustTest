import React from 'react';
import { FileText, FolderOpen, GitCompare, Trash2, X } from 'lucide-react';
import type { LoadedGraphDocument, RunMetadata, ThrustUnit } from '../core/types';
import { formatThrust } from '../core/units';

interface SidebarProps {
  open: boolean;
  activeViewKey: string;
  onSelectLive: () => void;
  backendConnected: boolean;
  deviceConnected: boolean;
  sampleRateHz: number | null;
  isRecording: boolean;
  runs: RunMetadata[];
  onSelectRun: (runId: number) => void;
  onDeleteRun: (runId: number) => void;
  openedFiles: LoadedGraphDocument[];
  onSelectFile: (sourceId: string) => void;
  onCloseFile: (sourceId: string) => void;
  onOpenFileDialog: () => void;
  compareSourceId: string | null;
  onToggleCompareRun: (runId: number) => void;
  onToggleCompareFile: (sourceId: string) => void;
  thrustUnit: ThrustUnit;
}

export const Sidebar: React.FC<SidebarProps> = ({
  open,
  activeViewKey,
  onSelectLive,
  backendConnected,
  deviceConnected,
  sampleRateHz,
  isRecording,
  runs,
  onSelectRun,
  onDeleteRun,
  openedFiles,
  onSelectFile,
  onCloseFile,
  onOpenFileDialog,
  compareSourceId,
  onToggleCompareRun,
  onToggleCompareFile,
  thrustUnit,
}) => {
  const statusClass = isRecording ? 'recording' : deviceConnected ? 'online' : 'offline';
  const liveSubtitle = !backendConnected
    ? 'Backend offline'
    : isRecording
      ? 'Recording'
      : deviceConnected
        ? `${sampleRateHz ? sampleRateHz.toFixed(0) : '0'} Hz`
        : 'Waiting for ESP';

  return (
    <aside className={`sidebar${open ? '' : ' collapsed'}`} aria-label="Workspace navigation">
      <div className="sidebar-section-label">
        <span>Bench</span>
      </div>

      <button
        type="button"
        className={`sidebar-row${activeViewKey === 'live' ? ' active' : ''}`}
        onClick={onSelectLive}
      >
        <span className="sidebar-row-leading">
          <span className={`status-dot ${statusClass}`} />
          <span className="sidebar-row-text">
            <span className="sidebar-row-title">Live bench</span>
            <span className="sidebar-row-sub">{liveSubtitle}</span>
          </span>
        </span>
      </button>

      <div className="sidebar-section-label">
        <span>Recorded runs</span>
        <span className="mono">{runs.length}</span>
      </div>

      {runs.length === 0 ? (
        <div className="sidebar-row-sub" style={{ padding: '6px 8px' }}>
          {backendConnected ? 'No recorded runs yet' : 'Start backend to view database runs'}
        </div>
      ) : (
        runs.map((run) => {
          const key = `run:${run.id}`;
          const isCompared = compareSourceId === key;
          const subtitle = [run.motor_name, run.prop_name].filter(Boolean).join(' · ') || `${run.sample_count} samples`;
          return (
            <div
              key={run.id}
              className={`sidebar-row${activeViewKey === key ? ' active' : ''}`}
              role="button"
              tabIndex={0}
              onClick={() => run.id && onSelectRun(run.id)}
              onKeyDown={(e) => {
                if ((e.key === 'Enter' || e.key === ' ') && run.id) {
                  e.preventDefault();
                  onSelectRun(run.id);
                }
              }}
            >
              <span className="sidebar-row-leading">
                <span className="sidebar-row-text">
                  <span className="sidebar-row-title">{run.name}</span>
                  <span className="sidebar-row-sub">{subtitle}</span>
                </span>
              </span>

              <span className="sidebar-row-trailing">
                <span className="sidebar-metric">{formatThrust(run.peak_thrust_g, thrustUnit)}</span>
                {run.status === 'completed' && activeViewKey !== key ? (
                  <button
                    type="button"
                    className={`row-action-btn${isCompared ? ' pinned' : ''}`}
                    title={isCompared ? 'Remove comparison overlay' : 'Compare against active graph'}
                    aria-label={isCompared ? 'Remove comparison overlay' : 'Compare against active graph'}
                    onClick={(e) => {
                      e.stopPropagation();
                      if (run.id) onToggleCompareRun(run.id);
                    }}
                  >
                    <GitCompare size={13} strokeWidth={1.5} />
                  </button>
                ) : null}
                <button
                  type="button"
                  className="row-action-btn"
                  title="Delete run"
                  aria-label={`Delete ${run.name}`}
                  onClick={(e) => {
                    e.stopPropagation();
                    if (run.id) onDeleteRun(run.id);
                  }}
                >
                  <Trash2 size={13} strokeWidth={1.5} />
                </button>
              </span>
            </div>
          );
        })
      )}

      <div className="sidebar-section-label">
        <span>Opened files</span>
        <button
          type="button"
          className="row-action-btn pinned"
          onClick={onOpenFileDialog}
          title="Open saved graph file"
          aria-label="Open saved graph file"
        >
          <FolderOpen size={13} strokeWidth={1.5} />
        </button>
      </div>

      {openedFiles.length === 0 ? (
        <div className="sidebar-row-sub" style={{ padding: '6px 8px' }}>
          Drop .csv, .thrust.json, or .eng here
        </div>
      ) : (
        openedFiles.map((file) => {
          const isCompared = compareSourceId === file.sourceId;
          return (
            <div
              key={file.sourceId}
              className={`sidebar-row${activeViewKey === file.sourceId ? ' active' : ''}`}
              role="button"
              tabIndex={0}
              onClick={() => onSelectFile(file.sourceId)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' || e.key === ' ') {
                  e.preventDefault();
                  onSelectFile(file.sourceId);
                }
              }}
            >
              <span className="sidebar-row-leading">
                <FileText size={14} strokeWidth={1.5} style={{ color: 'var(--text-muted)', flexShrink: 0 }} />
                <span className="sidebar-row-text">
                  <span className="sidebar-row-title">{file.run.name}</span>
                  <span className="sidebar-row-sub">{file.fileName ?? 'Imported file'}</span>
                </span>
              </span>

              <span className="sidebar-row-trailing">
                {activeViewKey !== file.sourceId ? (
                  <button
                    type="button"
                    className={`row-action-btn${isCompared ? ' pinned' : ''}`}
                    title={isCompared ? 'Remove comparison overlay' : 'Compare against active graph'}
                    aria-label={isCompared ? 'Remove comparison overlay' : 'Compare against active graph'}
                    onClick={(e) => {
                      e.stopPropagation();
                      onToggleCompareFile(file.sourceId);
                    }}
                  >
                    <GitCompare size={13} strokeWidth={1.5} />
                  </button>
                ) : null}
                <button
                  type="button"
                  className="row-action-btn"
                  title="Close file"
                  aria-label={`Close ${file.run.name}`}
                  onClick={(e) => {
                    e.stopPropagation();
                    onCloseFile(file.sourceId);
                  }}
                >
                  <X size={13} strokeWidth={1.5} />
                </button>
              </span>
            </div>
          );
        })
      )}
    </aside>
  );
};
