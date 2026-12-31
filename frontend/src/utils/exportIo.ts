import type { ExportFormat, LoadedGraphDocument, ThrustUnit, TimeUnit } from '../core/types';
import { buildChartSvg, exportCsv, exportRaspEng, exportThrustJson } from '../core/formats';

export interface DesktopBridge {
  isDesktop: boolean;
  platform: string;
  backendUrl?: string;
  getLanInfo?: () => Promise<{ port: number; lanUrls: string[] }>;
  openGraphDialog: () => Promise<{ fileName: string; content: string } | null>;
  saveExportDialog: (payload: {
    defaultName: string;
    filters: Array<{ name: string; extensions: string[] }>;
    contentBase64?: string;
    contentUtf8?: string;
  }) => Promise<{ saved: boolean; filePath?: string }>;
  onMenuCommand: (handler: (cmd: { type: string; payload?: unknown }) => void) => () => void;
  onOpenedFile: (handler: (file: { fileName: string; content: string }) => void) => () => void;
  syncMenuState: (state: {
    isRecording: boolean;
    hasDocument: boolean;
    timeUnit: TimeUnit;
    thrustUnit: ThrustUnit;
  }) => void;
}

declare global {
  interface Window {
    thrustDesktop?: DesktopBridge;
  }
}

export function getDesktopBridge(): DesktopBridge | undefined {
  return typeof window !== 'undefined' ? window.thrustDesktop : undefined;
}

function sanitizeFilename(raw: string): string {
  return (raw || 'thrust-run')
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9._-]+/g, '-')
    .replace(/^-+|-+$/g, '') || 'thrust-run';
}

function triggerBrowserDownload(blob: Blob, filename: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export async function svgToPngBlob(svgText: string, width = 2400, height = 1440): Promise<Blob> {
  const svgBlob = new Blob([svgText], { type: 'image/svg+xml;charset=utf-8' });
  const url = URL.createObjectURL(svgBlob);
  try {
    const img = await new Promise<HTMLImageElement>((resolve, reject) => {
      const image = new Image();
      image.onload = () => resolve(image);
      image.onerror = () => reject(new Error('Failed to rasterize SVG figure'));
      image.src = url;
    });

    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext('2d');
    if (!ctx) {
      throw new Error('2D canvas context unavailable');
    }
    ctx.drawImage(img, 0, 0, width, height);

    return await new Promise<Blob>((resolve, reject) => {
      canvas.toBlob((blob) => {
        if (blob) resolve(blob);
        else reject(new Error('PNG encoding failed'));
      }, 'image/png');
    });
  } finally {
    URL.revokeObjectURL(url);
  }
}

function blobToBase64(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onloadend = () => {
      const result = String(reader.result || '');
      const comma = result.indexOf(',');
      resolve(comma >= 0 ? result.slice(comma + 1) : result);
    };
    reader.onerror = () => reject(new Error('Failed to encode binary export'));
    reader.readAsDataURL(blob);
  });
}

export async function exportGraphDocument(
  doc: LoadedGraphDocument,
  format: ExportFormat,
  options: {
    timeUnit: TimeUnit;
    thrustUnit: ThrustUnit;
    comparisonDoc?: LoadedGraphDocument | null;
    theme: 'light' | 'dark';
    domainS?: [number, number] | null;
  },
): Promise<{ saved: boolean; fileName: string }> {
  const base = sanitizeFilename(doc.run.name);
  const bridge = getDesktopBridge();

  if (format === 'png') {
    const svg = buildChartSvg(doc, options);
    const pngBlob = await svgToPngBlob(svg, 2400, 1440);
    const defaultName = `${base}.png`;
    if (bridge) {
      const base64 = await blobToBase64(pngBlob);
      const res = await bridge.saveExportDialog({
        defaultName,
        filters: [{ name: 'PNG Image', extensions: ['png'] }],
        contentBase64: base64,
      });
      return { saved: res.saved, fileName: defaultName };
    }
    triggerBrowserDownload(pngBlob, defaultName);
    return { saved: true, fileName: defaultName };
  }

  let content = '';
  let defaultName = `${base}.csv`;
  let filters: Array<{ name: string; extensions: string[] }> = [{ name: 'CSV Telemetry', extensions: ['csv'] }];
  let mime = 'text/csv;charset=utf-8';

  if (format === 'csv') {
    content = exportCsv(doc);
  } else if (format === 'thrust-json') {
    content = exportThrustJson(doc, { timeUnit: options.timeUnit, thrustUnit: options.thrustUnit });
    defaultName = `${base}.thrust.json`;
    filters = [{ name: 'Thrust Run JSON', extensions: ['thrust.json', 'json'] }];
    mime = 'application/json;charset=utf-8';
  } else if (format === 'eng') {
    content = exportRaspEng(doc);
    defaultName = `${base}.eng`;
    filters = [{ name: 'RASP Thrust Curve', extensions: ['eng'] }];
    mime = 'text/plain;charset=utf-8';
  } else if (format === 'svg') {
    content = buildChartSvg(doc, options);
    defaultName = `${base}.svg`;
    filters = [{ name: 'SVG Vector Figure', extensions: ['svg'] }];
    mime = 'image/svg+xml;charset=utf-8';
  }

  if (bridge) {
    const res = await bridge.saveExportDialog({
      defaultName,
      filters,
      contentUtf8: content,
    });
    return { saved: res.saved, fileName: defaultName };
  }

  triggerBrowserDownload(new Blob([content], { type: mime }), defaultName);
  return { saved: true, fileName: defaultName };
}
