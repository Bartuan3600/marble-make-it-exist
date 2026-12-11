// Pip's desktop window: transparent, always on top, on every Space and over full-screen apps.
// Clicks pass through everywhere except Pip, its bubble and its log, so it never blocks your work.
const { app, BrowserWindow, screen, ipcMain, globalShortcut } = require("electron");
const path = require("path");

let win;

app.whenReady().then(() => {
  if (process.platform === "darwin") app.dock.hide();
  const { workArea } = screen.getPrimaryDisplay();
  win = new BrowserWindow({
    ...workArea,
    type: process.platform === "darwin" ? "panel" : undefined, // non-activating: clicking Pip doesn't steal focus
    transparent: true,
    frame: false,
    hasShadow: false,
    resizable: false,
    movable: false,
    fullscreenable: false,
    skipTaskbar: true,
    alwaysOnTop: true,
    webPreferences: {
      preload: path.join(__dirname, "preload.js"),
      additionalArguments: [`--workarea=${JSON.stringify(workArea)}`],
    },
  });
  win.setAlwaysOnTop(true, "screen-saver");
  win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
  win.setIgnoreMouseEvents(true, { forward: true });
  win.loadFile("index.html");

  // PIP_CAPTURE=<file.png>: save what the window draws after a few seconds, then quit (for checks without screen recording).
  if (process.env.PIP_CAPTURE)
    setTimeout(async () => {
      require("fs").writeFileSync(process.env.PIP_CAPTURE, (await win.webContents.capturePage()).toPNG());
      app.quit();
    }, Number(process.env.PIP_CAPTURE_MS || 3000));

  // The renderer says when the pointer is over Pip or its bubble: only then take mouse events.
  ipcMain.on("interactive", (_, on) => win.setIgnoreMouseEvents(!on, { forward: true }));

  // While a suggestion is showing, ⌥↩ accepts and ⌥Esc waves Pip off from any app.
  ipcMain.on("shortcuts", (_, on) => {
    globalShortcut.unregisterAll();
    if (!on) return;
    globalShortcut.register("Alt+Enter", () => win.webContents.send("key", "accept"));
    globalShortcut.register("Alt+Esc", () => win.webContents.send("key", "dismiss"));
  });
});

app.on("will-quit", () => globalShortcut.unregisterAll());
app.on("window-all-closed", () => app.quit());
