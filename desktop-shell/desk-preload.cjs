const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("pipDesk", {
  paint: view => ipcRenderer.send("pip:paint", view),
  preferences: () => ipcRenderer.invoke("pip:preferences"),
  save: options => ipcRenderer.invoke("pip:preferences", options),
  windowAction: action => ipcRenderer.send("pip:window", action),
  mac: process.platform === "darwin",
  onAction: fn => ipcRenderer.on("pip:action", (_, action, revision) => fn(action, revision)),
  onChromeActivity: fn => { ipcRenderer.on("pip:chrome-activity", (_, item) => fn(item)); },
});
