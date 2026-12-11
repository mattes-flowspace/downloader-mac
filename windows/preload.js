'use strict';

const { contextBridge, ipcRenderer, webUtils } = require('electron');

contextBridge.exposeInMainWorld('api', {
  state: () => ipcRenderer.invoke('state'),
  defaults: () => ipcRenderer.invoke('defaults'),
  onState: cb => ipcRenderer.on('state', (_e, s) => cb(s)),
  add: (text, settings, folder) => ipcRenderer.invoke('add', text, settings, folder),
  addPaths: (paths, settings, folder) => ipcRenderer.invoke('add-paths', paths, settings, folder),
  remove: id => ipcRenderer.invoke('remove', id),
  retry: id => ipcRenderer.invoke('retry', id),
  togglePause: () => ipcRenderer.invoke('toggle-pause'),
  clearFinished: () => ipcRenderer.invoke('clear-finished'),
  openPath: p => ipcRenderer.invoke('open-path', p),
  openUrl: u => ipcRenderer.invoke('open-url', u),
  chooseFolder: current => ipcRenderer.invoke('choose-folder', current),
  chooseFiles: () => ipcRenderer.invoke('choose-files'),
  installTools: () => ipcRenderer.invoke('install-tools'),
  checkUpdates: () => ipcRenderer.invoke('check-updates'),
  installAppUpdate: () => ipcRenderer.invoke('install-app-update'),
  updateEngine: () => ipcRenderer.invoke('update-engine'),
  dismissMessage: () => ipcRenderer.invoke('dismiss-message'),
  pathForFile: file => webUtils.getPathForFile(file),
});
