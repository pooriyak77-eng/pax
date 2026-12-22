const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('store', {
  load: () => ipcRenderer.sendSync('load'),
  save: (data) => ipcRenderer.sendSync('save', data)
});
