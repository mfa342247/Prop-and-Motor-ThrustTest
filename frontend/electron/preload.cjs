const { contextBridge, ipcRenderer } = require('electron');

const urlArg = process.argv.find((arg) => arg.startsWith('--thrust-backend-url='));
const backendUrl = urlArg ? urlArg.slice('--thrust-backend-url='.length) : 'http://127.0.0.1:8000';

contextBridge.exposeInMainWorld('thrustDesktop', {
  isDesktop: true,
  platform: process.platform,
  backendUrl,
  getLanInfo: () => ipcRenderer.invoke('backend:lan-info'),
  openGraphDialog: () => ipcRenderer.invoke('dialog:open-graph'),
  saveExportDialog: (payload) => ipcRenderer.invoke('dialog:save-export', payload),
  onMenuCommand: (handler) => {
    const listener = (_event, cmd) => handler(cmd);
    ipcRenderer.on('menu:command', listener);
    return () => ipcRenderer.removeListener('menu:command', listener);
  },
  onOpenedFile: (handler) => {
    const listener = (_event, file) => handler(file);
    ipcRenderer.on('file:opened', listener);
    return () => ipcRenderer.removeListener('file:opened', listener);
  },
  syncMenuState: (state) => ipcRenderer.send('menu:sync-state', state),
});
