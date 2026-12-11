'use strict';

const { app, BrowserWindow, ipcMain, dialog, shell, nativeTheme, Menu } = require('electron');
const path = require('path');
const { Tools, Queue, run, splitInputs, isNewer, latestTag, IS_WIN } = require('./engine');

const REPO = 'mattes-flowspace/downloader-mac';
const tools = new Tools(path.join(app.getPath('userData'), 'bin'));
const queue = new Queue(tools);

let win = null;
const state = {
  setup: null,            // { label, fraction } while installing tools, { error } on failure
  appUpdate: null,        // { version } when a newer release exists
  appDownload: null,      // 0…1 while downloading the app update
  engineVersion: null,
  engineLatest: null,     // set when newer than installed
  busy: null,
  message: null,
};

// ---------------------------------------------------------------------------
// Window

function createWindow() {
  nativeTheme.themeSource = 'light';
  win = new BrowserWindow({
    width: 780, height: 860, minWidth: 680, minHeight: 760,
    backgroundColor: '#ECEAE5',
    title: 'Downloader',
    icon: path.join(__dirname, 'build', 'icon.png'),
    titleBarStyle: 'hidden',
    titleBarOverlay: IS_WIN ? { color: '#ECEAE5', symbolColor: '#2A2927', height: 36 } : undefined,
    trafficLightPosition: { x: 14, y: 14 },
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, sandbox: false },
  });
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  win.webContents.setWindowOpenHandler(({ url }) => { shell.openExternal(url); return { action: 'deny' }; });
}

let pending = null;
function push() {
  if (pending) return;
  pending = setTimeout(() => {
    pending = null;
    if (win && !win.isDestroyed()) win.webContents.send('state', fullState());
  }, 80);
}

function fullState() {
  return {
    ...queue.snapshot(),
    ...state,
    missing: tools.missing(),
    canInstallTools: tools.canInstall,
    appVersion: app.getVersion(),
    platform: process.platform,
  };
}

queue.on('change', push);

// ---------------------------------------------------------------------------
// IPC

ipcMain.handle('state', () => fullState());
ipcMain.handle('defaults', () => ({ folder: app.getPath('downloads') }));
ipcMain.handle('add', (_e, text, settings, folder) => queue.add(splitInputs(text), settings, folder));
ipcMain.handle('add-paths', (_e, paths, settings, folder) => queue.add(paths, settings, folder));
ipcMain.handle('remove', (_e, id) => queue.remove(id));
ipcMain.handle('retry', (_e, id) => queue.retry(id));
ipcMain.handle('toggle-pause', () => queue.togglePause());
ipcMain.handle('clear-finished', () => queue.clearFinished());
ipcMain.handle('open-path', (_e, p) => shell.openPath(p));
ipcMain.handle('open-url', (_e, u) => shell.openExternal(u));
ipcMain.handle('dismiss-message', () => { state.message = null; push(); });

ipcMain.handle('choose-folder', async (_e, current) => {
  const r = await dialog.showOpenDialog(win, { defaultPath: current, properties: ['openDirectory', 'createDirectory'] });
  return r.canceled ? null : r.filePaths[0];
});

ipcMain.handle('choose-files', async () => {
  const r = await dialog.showOpenDialog(win, {
    properties: ['openFile', 'multiSelections'],
    filters: [{ name: 'Video & audio', extensions: ['mp4', 'mov', 'mkv', 'webm', 'avi', 'm4v', 'mp3', 'm4a', 'wav', 'flac'] }],
  });
  return r.canceled ? [] : r.filePaths;
});

ipcMain.handle('install-tools', () => installTools());
ipcMain.handle('check-updates', () => checkUpdates(true));
ipcMain.handle('install-app-update', () => installAppUpdate());
ipcMain.handle('update-engine', () => updateEngine());

// ---------------------------------------------------------------------------
// Tools setup (Windows: first run downloads yt-dlp, ffmpeg, deno)

async function installTools() {
  if (!tools.canInstall || state.setup?.label) return;
  state.setup = { label: 'Preparing', fraction: 0 };
  push();
  try {
    await tools.install(p => { state.setup = { label: p.unpacking ? `Unpacking ${p.label}` : `Downloading ${p.label}`, fraction: p.fraction }; push(); });
    state.setup = null;
    await checkEngine();
  } catch (e) {
    state.setup = { error: e.message };
  }
  push();
}

// ---------------------------------------------------------------------------
// Updates

let autoUpdater = null;
let lastCheck = 0;

function setupAppUpdater() {
  if (!app.isPackaged || !IS_WIN) return; // updates are installed by the Windows installer only
  ({ autoUpdater } = require('electron-updater'));
  autoUpdater.autoDownload = false;
  autoUpdater.autoInstallOnAppQuit = false;
  autoUpdater.on('update-available', info => { state.appUpdate = { version: info.version }; push(); });
  autoUpdater.on('update-not-available', () => { state.appUpdate = null; push(); });
  autoUpdater.on('download-progress', p => { state.appDownload = p.percent / 100; push(); });
  autoUpdater.on('update-downloaded', () => autoUpdater.quitAndInstall(true, true));
  autoUpdater.on('error', e => {
    if (state.appDownload !== null) { state.message = `Update failed: ${e.message}`; state.appDownload = null; push(); }
  });
}

async function checkUpdates(force = false) {
  if (!force && Date.now() - lastCheck < 6 * 3600 * 1000) return;
  lastCheck = Date.now();
  if (force) state.message = null;
  const appCheck = autoUpdater ? autoUpdater.checkForUpdates().catch(() => null) : Promise.resolve();
  await Promise.all([appCheck, checkEngine()]);
  if (force && !state.appUpdate && !state.engineLatest) state.message = 'Everything is up to date.';
  push();
}

async function installAppUpdate() {
  if (!autoUpdater || !state.appUpdate) return;
  state.appDownload = 0;
  push();
  try { await autoUpdater.downloadUpdate(); } catch (e) { state.message = `Update failed: ${e.message}`; state.appDownload = null; push(); }
}

async function checkEngine() {
  const yt = tools.find('yt-dlp');
  if (!yt) { state.engineVersion = null; push(); return; }
  const r = run(yt, ['--version'], { env: tools.env });
  await r.code;
  state.engineVersion = r.output.trim() || null;
  const latest = await latestTag('yt-dlp/yt-dlp');
  state.engineLatest = latest && state.engineVersion && isNewer(latest, state.engineVersion) ? latest : null;
  push();
}

async function updateEngine() {
  const yt = tools.find('yt-dlp');
  if (!yt) return;
  state.busy = 'Updating yt-dlp…';
  push();
  const target = state.engineLatest;
  let r;
  if (yt.startsWith(tools.binDir)) {
    r = run(yt, ['-U'], { env: tools.env });              // our own copy updates itself
  } else {
    const brew = ['/opt/homebrew/bin/brew', '/usr/local/bin/brew'].find(p => require('fs').existsSync(p));
    r = brew ? run(brew, ['upgrade', 'yt-dlp', 'ffmpeg'], { env: tools.env }) : run(yt, ['-U'], { env: tools.env });
  }
  const code = await r.code;
  await checkEngine();
  state.busy = null;
  if (code !== 0) state.message = 'Update failed: ' + (r.output.trim().split(/\r?\n/).pop() || 'unknown error');
  else if (target && state.engineLatest) state.message = `yt-dlp ${target} isn't available from your installer yet — try again later.`;
  else state.message = `yt-dlp is up to date (${state.engineVersion}).`;
  push();
}

// ---------------------------------------------------------------------------

app.whenReady().then(() => {
  if (!IS_WIN) {
    Menu.setApplicationMenu(Menu.buildFromTemplate([
      { role: 'appMenu', submenu: [{ role: 'about' }, { label: 'Check for Updates…', click: () => checkUpdates(true) }, { type: 'separator' }, { role: 'quit' }] },
      { role: 'editMenu' }, { role: 'windowMenu' },
    ]));
  } else {
    Menu.setApplicationMenu(null);
  }
  setupAppUpdater();
  createWindow();
  win.on('focus', () => checkUpdates());
  checkUpdates(false);
  if (tools.missing().length && tools.canInstall) installTools();
});

app.on('window-all-closed', () => app.quit());

