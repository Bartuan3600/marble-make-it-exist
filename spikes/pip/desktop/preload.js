const { contextBridge, ipcRenderer } = require("electron");

const arg = process.argv.find((a) => a.startsWith("--workarea="));

contextBridge.exposeInMainWorld("pipHost", {
  workArea: arg ? JSON.parse(arg.slice("--workarea=".length)) : { x: 0, y: 0 },
  interactive: (on) => ipcRenderer.send("interactive", on),
  shortcuts: (on) => ipcRenderer.send("shortcuts", on),
  onKey: (cb) => ipcRenderer.on("key", (_, k) => cb(k)),
});
