// macOS host for the shared authenticated desk, controller and non-activating overlay.
const { app, BrowserWindow, ipcMain, session, Menu, Tray, nativeImage, protocol,
  dialog, screen, powerMonitor } = require("electron");
const fs = require("node:fs");
const path = require("node:path");
const { watchController, permissions } = require("./runtime.cjs");
const { pages, pageURL, resource } = require("./pages.cjs");

process.env.MOCK_MODE = "true";
app.setName("Pip");
app.enableSandbox();
for (const flag of ["disable-background-networking", "disable-component-update", "no-proxy-server"])
  app.commandLine.appendSwitch(flag);
protocol.registerSchemesAsPrivileged([{ scheme: "pip", privileges: { standard: true, secure: true } }]);

let desk, overlay, views, tray, service, backend, watch, active;
let quitting = false, hidden = false, version = 0, painted = 0;
let deskView, live, dismissed, currentPage, prefsPath;
const settings = { setup: false, shortcuts: true, motion: true, hover: true };
function apply(prefs) {
  for (const k of Object.keys(settings)) if (typeof prefs?.[k] === "boolean") settings[k] = prefs[k];
}
function save() {
  fs.writeFileSync(prefsPath, JSON.stringify(settings), { mode: 0o600 });
}
function secureSession(id) {
  const ses = session.fromPartition(id, { cache: false });
  ses.setPermissionCheckHandler(() => false);
  ses.setPermissionRequestHandler((_wc, _permission, callback) => callback(false));
  ses.on("will-download", (event, item, sender) => {
    // The Builder's local draft card is the only supported export.
    if (id === "ambient" && currentPage === "builder" && active === views && sender === views.webContents &&
        item.getURL().startsWith("blob:pip://local/") && item.getMimeType() === "application/json" &&
        /^[a-z0-9_-]+\.json$/i.test(item.getFilename())) return;
    event.preventDefault();
  });
  return ses;
}
function makeWindow(ses, preload, options) {
  const win = new BrowserWindow({
    show: false, width: 1130, height: 840, minWidth: 800, minHeight: 575,
    backgroundColor: "#fbf7ec", ...options,
    webPreferences: {
      preload, session: ses, sandbox: true, contextIsolation: true, nodeIntegration: false,
      webSecurity: true, webviewTag: false, navigateOnDragDrop: false, spellcheck: false,
      backgroundThrottling: false, devTools: false,
    },
  });
  const wc = win.webContents;
  wc.setWindowOpenHandler(() => ({ action: "deny" }));
  for (const event of ["will-navigate", "will-redirect", "will-attach-webview"])
    wc.on(event, e => e.preventDefault());
  wc.on("render-process-gone", () => app.quit());
  win.on("closed", () => { if (!quitting) app.quit(); });
  return win;
}
function from(e, win, url) {
  return !quitting && !win.isDestroyed() && e.sender === win.webContents &&
    e.senderFrame === win.webContents.mainFrame && e.senderFrame.url.split("#")[0] === url;
}

function position() {
  const bounds = live ? screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea : desk.getContentBounds();
  const height = Math.min(415, bounds.height);
  overlay.setBounds({ ...bounds, y: bounds.y + bounds.height - height, height });
}
function visible() {
  if (quitting || !active || hidden || active.isMinimized() || !active.isVisible()) return false;
  return live ? !dismissed && !views.isFocused() && !desk.isFocused() && watch.status().phase === "on"
    : active === desk && desk.isFocused() && deskView?.visible;
}
function sync() {
  if (quitting) return;
  if (!visible()) {
    overlay.hide();
    overlay.setAlwaysOnTop(false);
    overlay.setIgnoreMouseEvents(true, { forward: true });
  } else if (painted === version && !overlay.isVisible()) {
    position();
    overlay.setAlwaysOnTop(true, "floating");
    overlay.showInactive();
  }
}
function paint() {
  if (quitting) return;
  const state = live ? { mode: "offer", watching: true, proposal: { pill_text: live } } : deskView?.state;
  if (state) overlay.webContents.send("pip:paint", { revision: ++version, state, settings, live: !!live, chrome: false });
  sync();
}
function signal(text) {
  if (text === live || quitting) return;
  overlay.hide();
  dismissed = false;
  live = text;
  paint();
}
function show() {
  if (!active || quitting) return;
  hidden = false;
  if (active.isMinimized()) active.restore();
  active.show();
  sync();
}
function hide() {
  if (quitting) return;
  hidden = true;
  watch.stop();
  desk.webContents.send("pip:action", "off");
  active?.hide();
  sync();
}
async function open(page) {
  if (!active || quitting) return;
  if (page === "practice") {
    watch.stop();
    active = desk;
    views.hide();
    show();
    desk.webContents.send("pip:guide");
  } else if (pages.includes(page)) {
    desk.webContents.send("pip:action", "off");
    active = views;
    desk.hide();
    if (currentPage !== page) {
      currentPage = page;
      try { await views.loadURL(pageURL(page)); }
      catch (err) { if (err.code !== "ERR_ABORTED") app.quit(); }
    }
    show();
  }
}
function menu() {
  if (quitting) return;
  const { phase, selected } = watch.status();
  const engaged = ["starting", "on"].includes(phase);
  const links = [
    { label: "Onboarding", click: () => open("onboarding") },
    { label: "Insights", click: () => open("insights") },
    { label: "Routine Builder", click: () => open("builder") },
    { label: "Practice tutorial", click: () => open("practice") },
  ];
  const items = [
    { label: engaged ? "Turn Mac Watch off" : "Turn Mac Watch on…", click: async () => {
      if (engaged) return watch.stop();
      if (selected.length && (await watch.enable(selected) || hidden || quitting)) return;
      await open("onboarding");
      views.webContents.send("mac:expand");
    } },
    { label: "Mac Watch settings…", click: async () => {
      await open("onboarding");
      views.webContents.send("mac:expand");
    } },
    { type: "separator" }, ...links, { type: "separator" },
    { label: "Show Pip", click: show },
    { label: "Hide and turn Watch off", click: hide },
    { label: "Quit Pip", accelerator: "Cmd+Q", click: () => app.quit() },
  ];
  tray.setTitle(phase === "on" ? " ON" : "");
  tray.setToolTip("Pip · Mac Watch " + phase);
  tray.setContextMenu(Menu.buildFromTemplate(items));
  Menu.setApplicationMenu(Menu.buildFromTemplate([{ label: "Pip", submenu: items }, { role: "editMenu" }]));
  views.webContents.send("mac:status", watch.status());
}
function bind() {
  const isDesk = e => from(e, desk, service.origin + "/desk.html");
  const isOverlay = e => from(e, overlay, service.origin + "/overlay.html");
  const isPage = e => currentPage && from(e, views, pageURL(currentPage));
  ipcMain.handle("mac:status", async e => {
    if (isPage(e)) return { ...await permissions(), ...watch.status() };
  });
  ipcMain.on("mac:open", (e, page) => { if (isPage(e)) open(page); });
  ipcMain.on("mac:watch", (e, names) => {
    if (!isPage(e) || active !== views || !views.isFocused() || hidden) return;
    if (names === null) watch.stop();
    else if (currentPage === "onboarding") watch.enable(names);
  });
  ipcMain.handle("pip:preferences", (e, patch) => {
    if (!isDesk(e)) return;
    if (patch) { apply(patch); save(); }
    return settings;
  });
  ipcMain.on("pip:window", (e, action) => {
    if (!isDesk(e)) return;
    if (action === "quit") app.quit();
    if (action === "hide") hide();
  });
  ipcMain.on("pip:paint", (e, view) => {
    if (!isDesk(e) || !Number.isSafeInteger(view?.revision) || view.revision <= (deskView?.revision || 0)) return;
    deskView = view;
    if (!live) paint();
  });
  ipcMain.on("pip:painted", (e, id) => {
    if (!isOverlay(e) || id !== version) return;
    painted = id;
    sync();
  });
  ipcMain.on("pip:hover", (e, on) => {
    if (isOverlay(e) && visible()) overlay.setIgnoreMouseEvents(on !== true, { forward: true });
  });
  const actions = new Set(["toggleWatching", "accept", "waveOff", "openDetails", "toggleDetails", "undo", "keepDraft"]);
  ipcMain.on("pip:action", (e, action, id) => {
    if (!isOverlay(e) || id !== version || painted !== id || !visible() || !actions.has(action)) return;
    if (live) {
      if (action === "waveOff") { dismissed = true; sync(); }
      return;
    }
    desk.webContents.send("pip:action", action, deskView.revision);
  });
}

async function start() {
  const { connectBackend } = await import("../desktop-shell/backend.mjs");
  const { serve } = await import("../desktop-shell/service.mjs");
  backend = await connectBackend(false).catch(() => connectBackend(true));
  service = await serve(backend);
  prefsPath = path.join(app.getPath("userData"), "pip-settings.json");
  try { apply(JSON.parse(fs.readFileSync(prefsPath, "utf8"))); } catch { /* First run. */ }

  const practice = secureSession("practice");
  const shell = name => path.join(__dirname, "../desktop-shell/" + name + "-preload.cjs");
  desk = makeWindow(practice, shell("desk"), { title: "Pip · Offline practice" });
  overlay = makeWindow(practice, shell("overlay"), {
    type: "panel", minWidth: 1, minHeight: 1, frame: false, transparent: true, backgroundColor: "#00000000",
    hasShadow: false, resizable: false, movable: false, focusable: false, skipTaskbar: true,
    fullscreenable: false, minimizable: false, maximizable: false,
  });
  overlay.setIgnoreMouseEvents(true, { forward: true });
  const roles = new Map([[desk.webContents.id, "desk"], [overlay.webContents.id, "overlay"]]);
  const local = url => url.startsWith(service.origin + "/");
  practice.webRequest.onBeforeRequest((req, cb) => cb({ cancel: !local(req.url) }));
  practice.webRequest.onBeforeSendHeaders((req, cb) => {
    const role = roles.get(req.webContentsId);
    if (!role || !local(req.url) || quitting) return cb({ cancel: true });
    req.requestHeaders["X-Pip-Session"] = service.keys[role];
    cb({ requestHeaders: req.requestHeaders });
  });
  const ambient = secureSession("ambient");
  ambient.protocol.handle("pip", req => resource(req.url, req.method));
  ambient.webRequest.onBeforeRequest((req, cb) => cb({ cancel: !req.url.startsWith("pip://local/") &&
    !(currentPage === "builder" && req.url.startsWith("blob:pip://local/")) }));
  views = makeWindow(ambient, path.join(__dirname, "preload.cjs"), {});
  watch = watchController({
    signal, changed: menu,
    confirm: async names => (await dialog.showMessageBox({
      type: "question", buttons: ["Cancel", "Start Mac Watch"], defaultId: 0, cancelId: 0,
      message: "Allow Pip to read " + names.join(", ") + " this session?",
      detail: "Pip reads front window titles and accessible text, including ordinary fields, locally. " +
        "Use synthetic data only. Private windows may be visible. No screenshots, uploads, edits or sends.",
    })).response === 1,
  });
  bind();
  for (const win of [desk, views]) {
    win.on("minimize", () => { watch.stop(); desk.webContents.send("pip:action", "off"); sync(); });
    win.on("focus", sync);
    win.on("blur", sync);
  }
  for (const event of ["move", "resize", "restore"]) desk.on(event, () => { if (!live) position(); });
  for (const event of ["suspend", "lock-screen", "user-did-resign-active"])
    powerMonitor.on(event, () => watch.stop());
  const image = nativeImage.createFromPath(path.join(__dirname, "tray.png")).resize({ width: 18, height: 18 });
  tray = new Tray(image);
  menu();
  await overlay.loadURL(service.origin + "/overlay.html");
  await desk.loadURL(service.origin + "/desk.html");
  active = desk;
  if (settings.setup) show();
  else await open("onboarding");
}

if (process.argv.includes("--pip-offline-smoke")) {
  app.whenReady().then(async () => {
    const { smoke } = await import("./smoke.mjs");
    await smoke();
    console.log("PIP_OFFLINE_OK");
    app.exit(0);
  }).catch(() => { console.error("Offline smoke failed."); app.exit(1); });
} else if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on("second-instance", show);
  app.on("activate", show);
  app.on("hide", () => { if (active && !quitting) hide(); });
  app.on("before-quit", () => { quitting = true; watch?.stop(); });
  app.on("will-quit", () => {
    tray?.destroy();
    if (service) service.close();
    else backend?.close();
  });
  app.whenReady().then(start).catch(() => { console.error("Pip could not start."); app.quit(); process.exitCode = 1; });
}
