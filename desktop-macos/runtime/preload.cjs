const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("pipMac", {
  status: () => ipcRenderer.invoke("mac:status"),
  open: page => ipcRenderer.send("mac:open", page),
  watch: names => ipcRenderer.send("mac:watch", names),
  onChange: fn => { ipcRenderer.on("mac:status", (_, data) => fn(data)); },
  onExpand: fn => { ipcRenderer.on("mac:expand", () => fn()); },
});
