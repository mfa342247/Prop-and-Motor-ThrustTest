const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('thrustDesktop', {
  isDesktop: true,
  platform: process.platform,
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
