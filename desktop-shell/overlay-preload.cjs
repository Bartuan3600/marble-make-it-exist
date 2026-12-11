const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("pipOverlay", {
  windows: process.platform === "win32",
  linux: process.platform === "linux",
  mac: process.platform === "darwin",
  layout: boxes => ipcRenderer.send("pip:layout", boxes),
  hover: on => ipcRenderer.send("pip:hover", on),
  action: (action, revision) => ipcRenderer.send("pip:action", action, revision),
  painted: revision => ipcRenderer.send("pip:painted", revision),
  onPaint: fn => ipcRenderer.on("pip:paint", (_, view) => fn(view)),
});
