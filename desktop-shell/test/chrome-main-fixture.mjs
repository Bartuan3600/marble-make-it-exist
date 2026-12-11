import { EventEmitter } from "node:events";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { compileFunction, constants } from "node:vm";
import { createChromeReceiver } from "../chrome-receiver.cjs";

// Run the actual main module and offline service, with in-memory Electron windows,
// menu and IPC. No Electron binary, external profile, native host or desktop input.
export async function desktop(t, load, { packaged = false, platform = "win32", args = [] } = {}) {
  const filename = fileURLToPath(new URL("../main.cjs", import.meta.url));
  const root = fileURLToPath(new URL("../", import.meta.url));
  const require = createRequire(filename);
  const windows = [], menu = [];
  const noop = () => {};
  const ipcMain = Object.assign(new EventEmitter(), { handle: noop });
  let starting;
  const app = Object.assign(new EventEmitter(), {
    isPackaged: packaged, setName: noop, enableSandbox: noop, commandLine: { appendSwitch: noop },
    getPath: () => root + "artifacts/fake-user", requestSingleInstanceLock: () => true,
    whenReady: () => ({ then: fn => starting = fn() }),
    quit() { app.emit("before-quit"); app.emit("will-quit"); },
  });
  class BrowserWindow extends EventEmitter {
    constructor(options) {
      super();
      this.options = options;
      this.messages = [];
      this.webContents = Object.assign(new EventEmitter(), {
        id: windows.push(this), mainFrame: {}, setWindowOpenHandler: noop,
        send: (...args) => this.messages.push(args),
      });
    }
    loadURL(url) { this.webContents.mainFrame.url = url; }
    isFocused() { return this.focused; }
    isMinimized() { return this.minimized; }
    isDestroyed() { return false; }
    isVisible() { return Boolean(this.visible); }
    showInactive() { this.visible = true; }
    hide() { this.visible = false; this.emit("hide"); }
    setIgnoreMouseEvents(value) { this.ignoring = value; }
    setShape(rects) { this.rects = rects; }
    setAlwaysOnTop(value) { this.top = value; }
    getContentBounds() { return { x: 0, y: 0, width: 1130, height: 840 }; }
    setBounds(box) { this.box = box; }
    send(name, ...args) {
      ipcMain.emit("pip:" + name, { sender: this.webContents, senderFrame: this.webContents.mainFrame }, ...args);
    }
  }
  const electron = {
    app, BrowserWindow, ipcMain, nativeImage: { createFromBitmap: noop },
    screen: { getDisplayMatching: workArea => ({ workArea }) },
    session: { fromPartition: () => ({ setPermissionCheckHandler: noop, setPermissionRequestHandler: noop,
      on: noop, webRequest: { onBeforeRequest: noop, onBeforeSendHeaders: noop } }) },
    Menu: { setApplicationMenu: noop, buildFromTemplate(options) {
      menu.push(...options);
      return { getMenuItemById: id => menu.find(item => item.id === id) };
    } },
    Tray: class extends EventEmitter { setToolTip() {} setContextMenu() {} destroy() {} },
  };
  const localRequire = id => {
    if (id === "electron") return electron;
    if (id === "./chrome-receiver.cjs") {
      if (packaged) throw Error("Source-only module loaded by portable app");
      return { createChromeReceiver: options => createChromeReceiver({ ...options, load }) };
    }
    return require(id);
  };
  const run = compileFunction(readFileSync(filename, "utf8"), ["require", "__dirname", "process"], {
    filename, importModuleDynamically: constants.USE_MAIN_CONTEXT_DEFAULT_LOADER,
  });
  run(localRequire, root, { env: {}, platform, argv: ["--replay", ...args] });
  await starting;
  t.after(() => app.quit());
  const [desk, overlay] = windows;
  const item = menu.find(entry => entry.type === "checkbox");
  function connect() { item.checked = true; return item.click(item); }
  function focus(value) { desk.focused = value; desk.emit(value ? "focus" : "blur"); }
  function paint(revision) {
    desk.send("paint", { revision, state: { mode: "off", watching: false }, visible: true, settings: {} });
  }
  const latest = () => overlay.messages.at(-1)?.[1];
  const present = () => overlay.send("painted", latest().revision);
  const act = (action, id = latest().revision) => overlay.send("action", action, id);
  return { app, windows, desk, overlay, menu, ipcMain, item, connect, focus, paint, latest, present, act };
}
