const { app, BrowserWindow, Menu, dialog, ipcMain } = require('electron');
const { spawn } = require('child_process');
const fs = require('fs');
const http = require('http');
const net = require('net');
const os = require('os');
const path = require('path');

if (process.platform === 'linux' && process.env.APPIMAGE) {
  app.commandLine.appendSwitch('no-sandbox');
}

let mainWindow = null;
let backendProc = null;
let pendingOpenPath = null;
let activeBackendUrl = 'http://127.0.0.1:8000';
let activeBackendPort = 8000;
let menuState = {
  isRecording: false,
  hasDocument: false,
  timeUnit: 's',
  thrustUnit: 'n',
};

function checkBackendHealth(port = 8000) {
  return new Promise((resolve) => {
    const req = http.get(`http://127.0.0.1:${port}/api/v1/health`, (res) => {
      if (res.statusCode !== 200) {
        res.resume();
        resolve(false);
        return;
      }
      let raw = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => {
        raw += chunk;
      });
      res.on('end', () => {
        try {
          const parsed = JSON.parse(raw);
          resolve(
            Boolean(
              parsed &&
                parsed.status === 'ok' &&
                typeof parsed.connected_devices === 'number',
            ),
          );
        } catch {
          resolve(false);
        }
      });
    });
    req.on('error', () => resolve(false));
    req.setTimeout(800, () => {
      req.destroy();
      resolve(false);
    });
  });
}

function findFreePort(preferredPort = 8000) {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.once('error', () => {
      const fallback = net.createServer();
      fallback.unref();
      fallback.once('error', reject);
      fallback.listen(0, '0.0.0.0', () => {
        const addr = fallback.address();
        const port = typeof addr === 'object' && addr ? addr.port : preferredPort;
        fallback.close(() => resolve(port));
      });
    });
    srv.listen(preferredPort, '0.0.0.0', () => {
      const addr = srv.address();
      const port = typeof addr === 'object' && addr ? addr.port : preferredPort;
      srv.close(() => resolve(port));
    });
  });
}

function resolveBundledBackendBinary() {
  const exeName = process.platform === 'win32' ? 'thrust-backend.exe' : 'thrust-backend';
  const packagedPath = path.join(process.resourcesPath, 'backend', exeName);
  if (fs.existsSync(packagedPath)) return packagedPath;
  const localDistPath = path.resolve(__dirname, '..', '..', 'backend', 'dist', 'thrust-backend', exeName);
  if (fs.existsSync(localDistPath)) return localDistPath;
  return null;
}

function resolveBackendPython(backendDir) {
  const venvWin = path.join(backendDir, '.venv', 'Scripts', 'python.exe');
  const venvUnix = path.join(backendDir, '.venv', 'bin', 'python');
  if (process.platform === 'win32' && fs.existsSync(venvWin)) return venvWin;
  if (fs.existsSync(venvUnix)) return venvUnix;
  return process.platform === 'win32' ? 'python' : 'python3';
}

async function ensureBackendRunning() {
  if (await checkBackendHealth(8000)) {
    activeBackendPort = 8000;
    activeBackendUrl = 'http://127.0.0.1:8000';
    return;
  }

  const chosenPort = await findFreePort(8000);
  activeBackendPort = chosenPort;
  activeBackendUrl = `http://127.0.0.1:${chosenPort}`;

  const userDataDir = app.getPath('userData');
  const userDataDb = path.join(userDataDir, 'data', 'thrust_test.db');
  if (app.isPackaged) {
    fs.mkdirSync(path.dirname(userDataDb), { recursive: true });
  }

  const spawnEnv = {
    ...process.env,
    THRUST_HOST: '0.0.0.0',
    THRUST_PORT: String(chosenPort),
    ...(app.isPackaged ? { THRUST_DB_PATH: userDataDb } : {}),
  };

  const bundledBin = resolveBundledBackendBinary();
  if (bundledBin) {
    if (process.platform !== 'win32') {
      try {
        fs.chmodSync(bundledBin, 0o755);
      } catch {
        // ignore chmod error if read-only
      }
    }
    backendProc = spawn(bundledBin, [], {
      cwd: app.isPackaged ? userDataDir : path.dirname(bundledBin),
      env: spawnEnv,
      stdio: 'ignore',
      windowsHide: true,
    });
  } else {
    const backendDir = path.resolve(__dirname, '..', '..', 'backend');
    if (!fs.existsSync(path.join(backendDir, 'app', 'main.py'))) return;

    const pythonBin = resolveBackendPython(backendDir);
    backendProc = spawn(
      pythonBin,
      [
        '-m',
        'uvicorn',
        'app.main:app',
        '--app-dir',
        backendDir,
        '--host',
        '0.0.0.0',
        '--port',
        String(chosenPort),
      ],
      {
        cwd: path.dirname(backendDir),
        env: spawnEnv,
        stdio: 'ignore',
        windowsHide: true,
      },
    );
  }

  backendProc.on('exit', () => {
    backendProc = null;
  });

  // Wait briefly for backend readiness
  for (let i = 0; i < 40; i++) {
    if (await checkBackendHealth(chosenPort)) break;
    await new Promise((r) => setTimeout(r, 200));
  }
}

function stopBackendProcess() {
  if (!backendProc) return;
  const proc = backendProc;
  backendProc = null;
  try {
    if (process.platform === 'win32') {
      spawn('taskkill', ['/pid', String(proc.pid), '/f', '/t'], { windowsHide: true });
    } else {
      proc.kill('SIGTERM');
    }
  } catch {
    // ignore cleanup error
  }
}

function sendMenuCommand(type, payload) {
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send('menu:command', { type, payload });
  }
}

function openFileIntoRenderer(filePath) {
  if (!filePath || !fs.existsSync(filePath)) return;
  try {
    const content = fs.readFileSync(filePath, 'utf8');
    const fileName = path.basename(filePath);
    app.addRecentDocument(filePath);
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.webContents.send('file:opened', { fileName, content });
    }
  } catch {
    // ignore unreadable file
  }
}

function buildAppMenu() {
  const isMac = process.platform === 'darwin';
  const timeUnits = [
    { id: 's', label: 'Seconds (s)' },
    { id: 'ms', label: 'Milliseconds (ms)' },
  ];
  const thrustUnits = [
    { id: 'n', label: 'Newtons (N)' },
    { id: 'kgf', label: 'Kilograms-force (kgf)' },
    { id: 'gf', label: 'Grams-force (gf)' },
    { id: 'lbf', label: 'Pounds-force (lbf)' },
    { id: 'ozf', label: 'Ounces-force (ozf)' },
    { id: 'mn', label: 'Millinewtons (mN)' },
  ];

  const template = [
    ...(isMac
      ? [
          {
            label: 'Thrust Bench',
            submenu: [
              { role: 'about' },
              { type: 'separator' },
              {
                label: 'Rig & Calibration…',
                accelerator: 'CmdOrCtrl+,',
                click: () => sendMenuCommand('open-rig'),
              },
              { type: 'separator' },
              { role: 'services' },
              { type: 'separator' },
              { role: 'hide' },
              { role: 'hideOthers' },
              { role: 'unhide' },
              { type: 'separator' },
              { role: 'quit' },
            ],
          },
        ]
      : []),
    {
      label: 'File',
      submenu: [
        {
          label: 'Open Graph…',
          accelerator: 'CmdOrCtrl+O',
          click: () => sendMenuCommand('open-file'),
        },
        ...(isMac ? [{ role: 'recentDocuments', submenu: [{ role: 'clearRecentDocuments' }] }] : []),
        { type: 'separator' },
        {
          label: 'Export As',
          enabled: menuState.hasDocument,
          submenu: [
            { label: 'CSV Telemetry (.csv)…', click: () => sendMenuCommand('export', 'csv') },
            { label: 'Thrust Run Document (.thrust.json)…', click: () => sendMenuCommand('export', 'thrust-json') },
            { label: 'RASP Thrust Curve (.eng)…', click: () => sendMenuCommand('export', 'eng') },
            { type: 'separator' },
            { label: 'Vector Graphic (.svg)…', click: () => sendMenuCommand('export', 'svg') },
            { label: 'High-DPI Image (.png)…', click: () => sendMenuCommand('export', 'png') },
          ],
        },
        { type: 'separator' },
        isMac ? { role: 'close' } : { role: 'quit' },
      ],
    },
    {
      label: 'Edit',
      submenu: [
        { role: 'undo' },
        { role: 'redo' },
        { type: 'separator' },
        { role: 'cut' },
        { role: 'copy' },
        { role: 'paste' },
        { role: 'selectAll' },
      ],
    },
    {
      label: 'View',
      submenu: [
        {
          label: 'Toggle Sidebar',
          accelerator: 'CmdOrCtrl+B',
          click: () => sendMenuCommand('toggle-sidebar'),
        },
        {
          label: 'Reset Chart Zoom',
          accelerator: 'CmdOrCtrl+0',
          click: () => sendMenuCommand('reset-zoom'),
        },
        { type: 'separator' },
        {
          label: 'X-Axis Time Unit',
          submenu: timeUnits.map((u) => ({
            label: u.label,
            type: 'radio',
            checked: menuState.timeUnit === u.id,
            click: () => sendMenuCommand('set-time-unit', u.id),
          })),
        },
        {
          label: 'Y-Axis Thrust Unit',
          submenu: thrustUnits.map((u) => ({
            label: u.label,
            type: 'radio',
            checked: menuState.thrustUnit === u.id,
            click: () => sendMenuCommand('set-thrust-unit', u.id),
          })),
        },
        { type: 'separator' },
        { role: 'togglefullscreen' },
      ],
    },
    {
      label: 'Bench',
      submenu: [
        {
          label: menuState.isRecording ? 'Stop Recording' : 'Start Recording',
          click: () => sendMenuCommand('toggle-record'),
        },
        {
          label: 'Tare Load Cell',
          accelerator: 'CmdOrCtrl+T',
          click: () => sendMenuCommand('tare'),
        },
        { type: 'separator' },
        {
          label: 'Rig & Calibration Setup…',
          click: () => sendMenuCommand('open-rig'),
        },
      ],
    },
    {
      label: 'Window',
      submenu: [{ role: 'minimize' }, { role: 'zoom' }, ...(isMac ? [{ role: 'front' }] : [])],
    },
  ];

  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function createMainWindow() {
  const isMac = process.platform === 'darwin';
  mainWindow = new BrowserWindow({
    width: 1280,
    height: 820,
    minWidth: 880,
    minHeight: 580,
    title: 'Thrust Bench',
    titleBarStyle: isMac ? 'hiddenInset' : 'default',
    trafficLightPosition: isMac ? { x: 16, y: 18 } : undefined,
    vibrancy: isMac ? 'under-window' : undefined,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      contextIsolation: true,
      nodeIntegration: false,
      additionalArguments: [`--thrust-backend-url=${activeBackendUrl}`],
    },
  });

  if (process.env.NODE_ENV === 'development') {
    mainWindow.loadURL('http://127.0.0.1:5173');
  } else {
    mainWindow.loadFile(path.join(__dirname, '..', 'dist', 'index.html'));
  }

  mainWindow.webContents.on('did-finish-load', () => {
    if (pendingOpenPath) {
      openFileIntoRenderer(pendingOpenPath);
      pendingOpenPath = null;
    }
  });
}

ipcMain.handle('dialog:open-graph', async () => {
  const res = await dialog.showOpenDialog(mainWindow, {
    title: 'Open Saved Thrust Graph',
    properties: ['openFile'],
    filters: [
      { name: 'Thrust Graph Files', extensions: ['thrust.json', 'json', 'csv', 'tsv', 'eng'] },
      { name: 'All Files', extensions: ['*'] },
    ],
  });
  if (res.canceled || res.filePaths.length === 0) return null;
  const filePath = res.filePaths[0];
  app.addRecentDocument(filePath);
  return {
    fileName: path.basename(filePath),
    content: fs.readFileSync(filePath, 'utf8'),
  };
});

ipcMain.handle('dialog:save-export', async (_event, payload) => {
  const res = await dialog.showSaveDialog(mainWindow, {
    title: 'Export Thrust Graph',
    defaultPath: payload.defaultName,
    filters: payload.filters,
  });
  if (res.canceled || !res.filePath) {
    return { saved: false };
  }
  if (payload.contentBase64) {
    fs.writeFileSync(res.filePath, Buffer.from(payload.contentBase64, 'base64'));
  } else {
    fs.writeFileSync(res.filePath, payload.contentUtf8 ?? '', 'utf8');
  }
  return { saved: true, filePath: res.filePath };
});

ipcMain.on('menu:sync-state', (_event, nextState) => {
  menuState = { ...menuState, ...nextState };
  buildAppMenu();
});

ipcMain.handle('backend:lan-info', () => {
  const interfaces = os.networkInterfaces();
  const lanUrls = [];
  for (const entries of Object.values(interfaces)) {
    if (!entries) continue;
    for (const info of entries) {
      if (info.family === 'IPv4' && !info.internal) {
        lanUrls.push(`http://${info.address}:${activeBackendPort}`);
      }
    }
  }
  return {
    port: activeBackendPort,
    lanUrls: Array.from(new Set(lanUrls)),
  };
});

app.on('open-file', (event, filePath) => {
  event.preventDefault();
  if (mainWindow && !mainWindow.isDestroyed()) {
    openFileIntoRenderer(filePath);
  } else {
    pendingOpenPath = filePath;
  }
});

app.whenReady().then(async () => {
  buildAppMenu();
  await ensureBackendRunning();
  createMainWindow();

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) {
      createMainWindow();
    }
  });
});

app.on('will-quit', () => {
  stopBackendProcess();
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') {
    app.quit();
  }
});

process.on('exit', stopBackendProcess);
process.on('SIGINT', () => {
  stopBackendProcess();
  process.exit(0);
});
process.on('SIGTERM', () => {
  stopBackendProcess();
  process.exit(0);
});
