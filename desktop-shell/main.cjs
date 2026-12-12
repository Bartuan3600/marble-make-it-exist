const { app, BrowserWindow, ipcMain, session, Menu, Tray, nativeImage } = require("electron");
const path = require("node:path");
const fs = require("node:fs");

process.env.MOCK_MODE = "true";
app.enableSandbox();
app.commandLine.appendSwitch("disable-background-networking");
app.commandLine.appendSwitch("disable-component-update");
app.setName("Pip Practice");
let desk, overlay, tray, backend, service;
let hidden = false;
let ready = false;
let revision = 0;
let practicing = false;
let chrome, chromeItem;
let paintId = 0;
let painted = 0;
let owner;
const shaped = process.platform === "win32" || process.platform === "linux";

function icon() {
  const size = 32;
  const pixels = Buffer.alloc(size * size * 4);
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    const radius = Math.hypot(x - 15.5, y - 15.5);
    const eye = Math.hypot(Math.abs(x - 15.5) - 5, y - 14) < 2.5;
    if (radius < 15.5) pixels.writeUInt32LE(eye || radius > 13.5 ? 0xff3b2d03 : 0xffb08734, (y * size + x) * 4);
  }
  return nativeImage.createFromBitmap(pixels, { width: size, height: size });
}

function position() {
  if (!ready || desk.isMinimized()) return;
  const bounds = desk.getContentBounds();
  // Use the work area of the practice desk's display. No external window inspection.
  const { x, y, width, height } = owner === "chrome"
    ? require("electron").screen.getDisplayMatching(bounds).workArea : bounds;
  const h = Math.min(415, height);
  overlay.setBounds({ x, y: y + height - h, width, height: h });
}

function available() {
  return ready && !hidden && desk.isVisible() && !desk.isMinimized();
}

function canShowPip() {
  if (!available() || painted !== paintId) return false;
  if (owner === "chrome") return chrome.active && !desk.isFocused();
  return owner === "desk" && practicing && desk.isFocused();
}

function paint(source, state, settings) {
  if (owner !== source) {
    overlay.hide();
    overlay.setAlwaysOnTop(false);
    if (source === "chrome") desk.webContents.send("pip:action", "off");
  }
  owner = source;
  overlay.webContents.send("pip:paint", { revision: ++paintId, chrome: source === "chrome", state, settings });
  return paintId;
}

function clearChrome() {
  if (!ready || owner !== "chrome") return;
  paint(null, { mode: "off", watching: false }, {});
  desk.webContents.send("pip:action", "off");
}

function syncOverlay() {
  if (!ready) return;
  if (!canShowPip()) {
    overlay.hide();
    overlay.setAlwaysOnTop(false);
    return;
  }
  if (overlay.isVisible()) return;
  position();
  overlay.setAlwaysOnTop(true, "floating");
  overlay.showInactive();
}

function show() {
  if (!ready) return;
  chrome?.stop();
  hidden = false;
  if (desk.isMinimized()) desk.restore();
  desk.showInactive();
  syncOverlay();
}

function hide() {
  if (!ready) return;
  hidden = true;
  chrome?.stop();
  desk.webContents.send("pip:action", "off");
  overlay.hide();
  desk.hide();
}

function makeWindow(role, options, ses) {
  const win = new BrowserWindow({
    show: false, ...options,
    webPreferences: {
      preload: path.join(__dirname, role + "-preload.cjs"),
      session: ses, sandbox: true, contextIsolation: true, nodeIntegration: false,
      webSecurity: true, webviewTag: false, navigateOnDragDrop: false, spellcheck: false,
      backgroundThrottling: false,
    },
  });
  const wc = win.webContents;
  wc.setWindowOpenHandler(() => ({ action: "deny" }));
  for (const event of ["will-navigate", "will-redirect", "will-attach-webview"]) {
    wc.on(event, e => e.preventDefault());
  }
  wc.on("render-process-gone", () => app.quit());
  wc.on("did-start-navigation", details => {
    if (ready && details.isMainFrame) app.quit();
  });
  win.once("closed", () => { ready = false; app.quit(); });
  return win;
}

function bindBridge() {
  const from = (event, win, role) => !win.isDestroyed() && event.sender === win.webContents &&
    event.senderFrame === win.webContents.mainFrame && event.senderFrame.url === service.origin + "/" + role + ".html";
  ipcMain.on("pip:paint", (event, view) => {
    if (!from(event, desk, "desk") || !Number.isSafeInteger(view?.revision) || view.revision <= revision) return;
    revision = view.revision;
    if (chrome?.active) return;
    practicing = view.visible === true;
    paint("desk", view.state, view.settings);
    if (!practicing) syncOverlay();
  });
  ipcMain.on("pip:painted", (event, id) => {
    if (!from(event, overlay, "overlay") || id !== paintId || id === painted) return;
    painted = id;
    syncOverlay();
  });
  const prefs = path.join(app.getPath("userData"), "pip-settings.json");
  const settings = { setup: false, shortcuts: true, hover: true, motion: true };
  function apply(values) {
    for (const key of Object.keys(settings)) if (typeof values?.[key] === "boolean") settings[key] = values[key];
  }
  try { apply(JSON.parse(fs.readFileSync(prefs, "utf8"))); } catch { /* New profile. */ }
  if (!app.isPackaged) {
    const { createChromeReceiver } = require("./chrome-receiver.cjs");
    chrome = createChromeReceiver({
      eligible: () => available() && !desk.isFocused(),
      paint: state => paint("chrome", state, settings),
      clear: clearChrome,
      activity: item => desk.webContents.send("pip:chrome-activity", item),
      onStop: () => { if (chromeItem) chromeItem.checked = false; },
    });
  }
  ipcMain.handle("pip:preferences", (event, values) => {
    if (!from(event, desk, "desk")) return;
    if (values) {
      apply(values);
      fs.writeFileSync(prefs, JSON.stringify(settings));
    }
    return settings;
  });
  ipcMain.on("pip:window", (event, action) => {
    if (!from(event, desk, "desk")) return;
    if (action === "hide") hide();
    if (action === "quit") app.quit();
  });
  const actions = new Set(["toggleWatching", "accept", "waveOff", "openDetails", "toggleDetails", "undo", "keepDraft"]);
  ipcMain.on("pip:action", (event, action, version) => {
    if (!canShowPip() || !from(event, overlay, "overlay") || !actions.has(action) || version !== paintId) return;
    if (owner === "chrome") return chrome.act(action, version);
    desk.webContents.send("pip:action", action, revision);
  });
  ipcMain.on("pip:hover", (event, on) => {
    if (!shaped && from(event, overlay, "overlay")) overlay.setIgnoreMouseEvents(on !== true, { forward: true });
  });
  ipcMain.on("pip:layout", (event, boxes) => {
    if (!shaped || !from(event, overlay, "overlay") || !Array.isArray(boxes) || boxes.length > 4) return;
    // Linux cannot forward mouse movement through an ignored window. Give only
    // the visible controls a hit region, including on the very first click.
    const { width, height } = overlay.getContentBounds();
    const rects = boxes.filter(b => b && [b.x, b.y, b.width, b.height].every(Number.isSafeInteger) &&
      b.x >= 0 && b.y >= 0 && b.width > 0 && b.height > 0 && b.x + b.width <= width && b.y + b.height <= height);
    overlay.setIgnoreMouseEvents(!rects.length);
    if (rects.length) overlay.setShape(rects);
  });
}

async function start() {
  const { connectBackend } = await import(app.isPackaged ? "./backend.mjs" : "./local-backend.mjs");
  const { serve } = await import("./service.mjs");
  backend = await connectBackend(app.isPackaged || process.argv.includes("--replay"));
  service = await serve(backend);
  const ses = session.fromPartition("pip-practice", { cache: false });
  ses.setPermissionCheckHandler(() => false);
  ses.setPermissionRequestHandler((_wc, _permission, callback) => callback(false));
  ses.on("will-download", event => event.preventDefault());
  const local = url => url.startsWith(service.origin + "/");
  ses.webRequest.onBeforeRequest((request, callback) => callback({ cancel: !local(request.url) }));
  Menu.setApplicationMenu(null);
  desk = makeWindow("desk", {
    width: 1130, height: 840, minWidth: 800, minHeight: 575, icon: icon(),
    backgroundColor: "#fbf7ec", title: "Pip · Invoice practice",
  }, ses);
  desk.on("page-title-updated", e => e.preventDefault());
  overlay = makeWindow("overlay", {
    parent: desk, frame: false, transparent: true, hasShadow: false,
    type: process.platform === "darwin" ? "panel" : undefined,
    resizable: false, movable: false, focusable: false, skipTaskbar: true,
    fullscreenable: false, minimizable: false, maximizable: false,
  }, ses);
  overlay.setIgnoreMouseEvents(true, { forward: true });
  // A paused request may resume during shutdown after a BrowserWindow was destroyed.
  const roles = new Map([[desk.webContents.id, "desk"], [overlay.webContents.id, "overlay"]]);
  ses.webRequest.onBeforeSendHeaders((request, callback) => {
    const role = roles.get(request.webContentsId);
    if (!role || !local(request.url) || desk.isDestroyed() || overlay.isDestroyed()) return callback({ cancel: true });
    request.requestHeaders["X-Pip-Session"] = service.keys[role];
    callback({ requestHeaders: request.requestHeaders });
  });
  bindBridge();
  for (const event of ["move", "resize", "restore", "maximize", "unmaximize"]) desk.on(event, position);
  for (const event of ["focus", "restore"]) desk.on(event, () => { chrome?.stop(); syncOverlay(); });
  desk.on("blur", () => { if (ready) { overlay.hide(); overlay.setAlwaysOnTop(false); } });
  desk.on("hide", () => chrome?.stop());
  desk.on("minimize", () => {
    chrome?.stop();
    overlay.hide();
    desk.webContents.send("pip:action", "off");
  });
  tray = new Tray(icon());
  tray.setToolTip(app.isPackaged ? "Pip · Practice desk · MOCK_MODE=true" : "Pip · Practice desk");
  const menu = Menu.buildFromTemplate([
    { label: "Show practice desk", click: show },
    { label: "Hide and turn watch off", click: hide },
    ...(chrome ? [{ id: "chrome-practice", label: "Connect Chrome practice", type: "checkbox", click(item) {
      if (!available()) item.checked = false;
      if (item.checked) return chrome.connect();
      chrome.stop();
    } }] : []),
    { type: "separator" },
    { label: "Quit Pip", click: () => app.quit() },
  ]);
  chromeItem = menu.getMenuItemById("chrome-practice");
  tray.setContextMenu(menu);
  tray.on("click", () => hidden || desk.isMinimized() ? show() : hide());
  await overlay.loadURL(service.origin + "/overlay.html");
  await desk.loadURL(service.origin + "/desk.html");
  ready = true;
  show();
  // Explicit source launch for a desktop without a system tray. Never enable
  // browser Watch or reuse this opt-in on restore or a second app instance.
  if (chromeItem && process.argv.includes("--connect-chrome-practice")) {
    chromeItem.checked = true;
    await chrome.connect();
  }
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on("second-instance", show);
  app.on("activate", show);
  app.on("before-quit", () => {
    if (ready && !overlay.isDestroyed()) overlay.hide();
    ready = false;
    chrome?.stop();
  });
  app.on("will-quit", () => {
    tray?.destroy();
    if (service) service.close();
    else backend?.close();
  });
  app.whenReady().then(start).catch(error => {
    console.error("Could not start Pip Practice.", error.message);
    app.quit();
    process.exitCode = 1;
  });
}
