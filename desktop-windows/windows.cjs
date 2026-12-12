// Windows build only. The shared desk, authenticated loopback service, tray
// and overlay keep their existing capabilities. Previews never get a preload.
const { app, BrowserWindow, ipcMain, powerMonitor, protocol, session } = require("electron");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const { createWatch } = require("./sidecar.cjs");

protocol.registerSchemesAsPrivileged([{ scheme: "pip-preview", privileges: { standard: true, secure: true } }]);
const origin = "pip-preview://local/";
const screens = ["onboarding", "builder", "insights"];
const page = name => origin + name + ".html?api=mock";

function previewSession() {
  const ses = session.fromPartition("pip-offline-previews", { cache: false });
  const files = new Map();
  for (const name of screens) {
    for (const ext of ["html", "css", "mjs", "boot.mjs"]) {
      files.set(name + "." + ext, ext === "html" ? "text/html" : ext === "css" ? "text/css" : "text/javascript");
    }
  }
  for (const asset of ["keys.mjs", "pill-state.mjs", "pip-ui.mjs", "pip-live.mjs", "pip.css"]) {
    files.set(asset, asset.endsWith("css") ? "text/css" : "text/javascript");
  }
  ses.setPermissionRequestHandler((_wc, _name, reply) => reply(false));
  ses.setPermissionCheckHandler(() => false);
  ses.on("will-download", event => event.preventDefault());
  ses.webRequest.onBeforeRequest((req, reply) => reply({ cancel: !req.url.startsWith(origin) }));
  ses.protocol.handle("pip-preview", req => {
    const { pathname, search } = new URL(req.url);
    const file = pathname.slice(1);
    const type = files.get(file);
    if (!type || req.method !== "GET" || search !== (type === "text/html" ? "?api=mock" : "")) {
      return new Response(null, { status: 403 });
    }
    return new Response(readFileSync(join(__dirname, "../desktop", file)), { headers: {
      "Content-Type": type + "; charset=utf-8", "Cache-Control": "no-store",
      "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
        "img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    } });
  });
  return ses;
}

module.exports = function bindWindows(desk, deskOrigin) {
  const previews = previewSession();
  let preview;
  const fromDesk = event => !desk.isDestroyed() && event.sender === desk.webContents &&
    event.senderFrame === desk.webContents.mainFrame && event.senderFrame.url === deskOrigin + "/desk.html";
  const available = () => desk.isVisible() && !desk.isMinimized() && desk.isFocused();
  const contents = desk.webContents;
  const watch = createWatch((state, pauses, suggestions) => {
    // Closing the desk can destroy its renderer before the window's closed event.
    // Always stop the worker, even when there is no longer a recipient for IPC.
    if (desk.isDestroyed() || contents.isDestroyed() || contents.isCrashed()) return;
    contents.send("windows:state", { state, pauses, suggestions });
  });
  const stop = () => watch.stop();
  for (const event of ["hide", "minimize", "closed"]) desk.on(event, () => {
    stop();
    if (preview && !preview.isDestroyed()) preview.close();
  });
  powerMonitor.on("lock-screen", stop);
  powerMonitor.on("suspend", stop);
  desk.webContents.on("render-process-gone", stop);
  app.on("before-quit", stop);
  ipcMain.on("windows:watch", (event, config) => {
    if (!fromDesk(event)) return;
    if (!config) return stop();
    if (!available() || !watch.enable(config)) watch.stop("unavailable");
  });
  ipcMain.on("windows:preview", (event, name) => {
    if (!fromDesk(event) || !available() || !screens.includes(name)) return;
    stop();
    if (!preview || preview.isDestroyed()) {
      const win = preview = new BrowserWindow({
        parent: desk, show: false, width: 1100, height: 800, backgroundColor: "#fffdf7",
        webPreferences: { session: previews, sandbox: true, contextIsolation: true,
          nodeIntegration: false, webviewTag: false, spellcheck: false, navigateOnDragDrop: false },
      });
      const wc = win.webContents;
      wc.setWindowOpenHandler(() => ({ action: "deny" }));
      for (const type of ["will-redirect", "will-attach-webview"]) wc.on(type, e => e.preventDefault());
      wc.on("will-navigate", (e, url) => {
        e.preventDefault();
        const target = screens.find(key => [page(key), origin + key + ".html"].includes(url));
        if (target) win.loadURL(page(target)).catch(() => win.close());
        else if (url.startsWith(origin + "pip-demo.html")) win.close();
      });
      win.once("ready-to-show", () => { if (!win.isDestroyed()) win.show(); });
    }
    const win = preview;
    win.loadURL(page(name)).catch(() => { if (!win.isDestroyed()) win.close(); });
  });
};
