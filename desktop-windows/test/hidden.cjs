// Test-only entrypoint outside the payload. This file is NEVER distributed.
// Use the extracted Electron binary, ASAR and Python; replace only native
// presentation/focus and the tray. No OS-level input or app enumeration.
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const { PassThrough } = require("node:stream");
const { writeFileSync } = require("node:fs");
const { join } = require("node:path");
const Module = require("node:module");
const { setTimeout: delay } = require("node:timers/promises");
const electron = require("electron");
const { app, ipcMain } = electron;
const result = join(process.env.TEMP, "smoke.json");
const checkpoint = label => writeFileSync(join(process.env.TEMP, "check.txt"), label);
checkpoint("bootstrap");
const steps = [];
const windows = [];
let tray, exited = false, startedWorkers = 0;
const delayed = process.env.PIP_FIXTURE_HOLD_READY === "1";
const measurements = { delayed, readyMs: null, layouts: [] };
const finish = (error) => {
  if (exited) return;
  exited = true;
  const views = windows.map(w => w.isDestroyed() || w.webContents.isDestroyed() ? "closed" : {
    page: w.webContents.getURL().split("/").at(-1), loading: w.webContents.isLoading(), presented: !!w.present,
  });
  writeFileSync(result, JSON.stringify({ steps, error: error?.message, startedWorkers, views, measurements }));
  if (error) app.exit(1);
};
process.on("uncaughtException", finish);
process.on("unhandledRejection", finish);
setTimeout(() => finish(new Error("Hidden launch timed out")), 110000).unref();
app.disableHardwareAcceleration();
app.setPath("userData", process.env.TEMP);
app.setPath("sessionData", process.env.TEMP);
app.commandLine.appendSwitch("disable-background-networking");
app.commandLine.appendSwitch("no-proxy-server");
app.commandLine.appendSwitch("disable-component-update");

class HiddenWindow extends electron.BrowserWindow {
  constructor(options) {
    assert.equal(options.show, false);
    assert.ok(options.webPreferences.sandbox && options.webPreferences.contextIsolation);
    assert.equal(options.webPreferences.nodeIntegration, false);
    super({ ...options, show: false, skipTaskbar: true, focusable: false,
      webPreferences: { ...options.webPreferences, offscreen: true, backgroundThrottling: false } });
    windows.push(this);
    this.on("show", () => finish(new Error("Unexpected native presentation")));
    this.webContents.on("preload-error", () => finish(new Error("Preload failed")));
    this.webContents.on("did-fail-load", (_e, code) => finish(new Error("Load failed " + code)));
  }
  show() { this.present = true; }
  showInactive() { this.present = true; }
  hide() { this.present = false; }
  focus() {}
  setAlwaysOnTop() {}
  isVisible() { return !!this.present; }
  isFocused() { return !!this.present && this === windows[0]; }
}
class FakeTray extends EventEmitter {
  constructor() { super(); tray = this; }
  setToolTip(text) { this.tooltip = text; }
  setContextMenu(menu) { this.menu = menu; }
  destroy() {}
}
const stub = Object.create(electron, { BrowserWindow: { value: HiddenWindow }, Tray: { value: FakeTray } });
const load = Module._load;
Module._load = function (id, ...args) {
  return id === "electron" ? stub : load.call(this, id, ...args);
};
assert.equal(require("electron").Tray, FakeTray);
assert.equal(require("electron").BrowserWindow, HiddenWindow);
const cp = require("node:child_process");
const spawn = cp.spawn;
cp.spawn = (file, args, options) => {
  assert.equal(file, join(process.resourcesPath, "recall/runtime/python.exe"));
  assert.equal(args.at(-1), join(process.resourcesPath, "recall/desktop-shell/worker.py"));
  assert.equal(options.windowsHide, true);
  assert.equal(options.env.MOCK_MODE, "true");
  assert.equal(options.env.PIP_TODAY, "2026-12-07");
  assert.equal(options.env.PATH, join(process.env.SystemRoot, "System32"));
  assert.equal(++startedWorkers, 1);
  const start = performance.now();
  const child = spawn(file, args, options);
  if (delayed) {
    // Keep the actual Python process and original ASAR. Hold the private
    // pipe beyond the old timeout without changing the shipped worker.
    const raw = child.stdout;
    child.stdout = new PassThrough();
    setTimeout(() => raw.pipe(child.stdout), 7000);
  }
  child.stdout.once("data", () => { measurements.readyMs = Math.round(performance.now() - start); });
  return child;
};
assert.equal(app.isPackaged, true);
assert.equal(process.env.PATH, join(process.env.SystemRoot, "System32"));
checkpoint("loading shared main");
require("../payload.asar/desktop-shell/main.cjs");

const js = (win, source) => win.webContents.executeJavaScript(source);
async function until(label, condition) {
  checkpoint(label);
  const end = Date.now() + (label === "first launch" ? 60000 : 15000);
  while (Date.now() < end) {
    if (await condition()) return;
    await delay(65);
  }
  throw new Error("Missing " + label);
}
async function check() {
  await until("first launch", () => windows.length === 2 && windows[0].present);
  const [desk, pill] = windows;
  assert.ok(tray?.menu && tray.tooltip.includes("MOCK_MODE=true"));
  assert.match(desk.webContents.getURL(), /^http:\/\/127\.0\.0\.1:\d+\/desk\.html$/);
  const query = expression => js(desk, expression);
  const click = (win, selector) => js(win, "document.querySelector(" + JSON.stringify(selector) + ").click()");
  const mode = value => until(value, () => js(pill, "document.querySelector('.pip-dock')?.dataset.mode === '" + value + "'"));
  const go = name => click(desk, '[data-go="' + name + '"]');
  const edit = date => query("document.querySelector('#date').value='" + date +
    "';document.querySelector('#date').dispatchEvent(new Event('input',{bubbles:true}))");
  await mode("off");
  assert.ok(await query("!document.querySelector('#welcome').hidden && !document.querySelector('input[type=file]')"));
  assert.match(await query("document.querySelector('footer').textContent"), /Offline · bundled Recall/);
  assert.ok(measurements.readyMs !== null && (!delayed || measurements.readyMs > 6000));
  assert.ok(await query("document.querySelector('#windows-watch').textContent.includes('reads real app windows')"));
  assert.match(await js(pill, "getComputedStyle(document.querySelector('.pip-watch'),'::before').content"), /DESK/);
  assert.ok(await query("document.querySelector('#windows-watch button').disabled && !document.querySelector('#windows-watch input[type=checkbox]').checked"));
  assert.equal(await query("typeof require + typeof process + typeof window.pipWindows"), "undefinedundefinedundefined");
  steps.push("onboarding, tray setup, bundled Recall, Watch off");
  await go("privacy");
  await go("preferences");
  await go("guide");
  await until("practice", () => query("!document.querySelector('#practice').hidden"));
  await click(desk, "#queue button:last-child");
  await click(desk, "#read");
  await delay(850);
  await mode("off");
  await click(pill, ".pip-watch");
  await mode("watching");
  await click(desk, "#read");
  await mode("offer");
  assert.match(await query("document.querySelector('#heading').textContent"), /INV-204$/);
  assert.match(await js(pill, "document.querySelector('.pip-text').textContent"), /Mon 14 Dec/);
  await click(pill, ".pip-mascot");
  await until("date preview", () => query("!!document.querySelector('#date.pip-ghost-active')"));
  assert.equal(await query("document.querySelector('#date').value"), "2026-12-14");
  const readReview = () => js(pill, "['.pip-text', '.pip-card .what .main', '.pip-card .what'].map(s => document.querySelector(s)?.textContent || '')");
  await edit("");
  await until("blank date cue", async () => (await readReview())[2].includes("(empty)"));
  const blank = await readReview();
  assert.match(blank[0], /valid follow-up date/i);
  assert.match(blank[1], /valid follow-up date/i);
  assert.doesNotMatch(blank.join(" "), /14 Dec|2026-12-14/);
  await edit("2026-12-17");
  await until("edited date", async () => (await readReview())[2].includes("2026-12-17"));
  const reviewed = await readReview();
  assert.match(reviewed[0], /Thu 17 Dec/);
  assert.match(reviewed[1], /Thu 17 Dec/);
  assert.match(reviewed[2], /Follow-up date: 2026-12-17/);
  assert.doesNotMatch(reviewed.join(" "), /14 Dec|2026-12-14|valid follow-up date/i);
  measurements.review = reviewed.slice(0, 2);
  await click(pill, '[data-action="accept"]');
  await mode("done");
  assert.match(await js(pill, "document.querySelector('.pip-pill').textContent"), /2026-12-17/);
  assert.equal(await js(pill, "document.querySelector('.pip-badge').textContent"), "Simulated");
  assert.equal(await query("document.querySelector('#status').textContent"), "Status: Open");
  await click(pill, '[data-action="undo"]');
  await mode("undone");
  assert.equal(await query("document.querySelector('#date').value"), "");
  steps.push("INV-204, edited Run, Simulated receipt, Undo");
  await edit("2026-12-18");
  await click(desk, "#saveDate");
  assert.equal(await query("document.querySelector('#notice').textContent"), "Saved locally.");
  await click(desk, "#queue button:first-child");
  await click(desk, "#queue button:last-child");
  assert.equal(await query("document.querySelector('#status').textContent"), "Status: Follow-up on 2026-12-18");
  await click(desk, "#reset");
  await click(desk, "#queue button:last-child");
  assert.equal(await query("document.querySelector('#status').textContent"), "Status: Open");
  steps.push("separate local Save, reopen, reset");
  await click(desk, "#finish");
  await mode("off");
  for (const section of ["history", "settings", "home"]) {
    await click(desk, 'nav [data-go="' + section + '"]');
    assert.ok(await query("!document.querySelector('#" + section + "').hidden"));
  }
  steps.push("Activity, Settings, Home");
  for (const name of ["onboarding", "builder", "insights"]) {
    assert.ok(await query("!!document.querySelector('[data-preview=" + name + "]')"));
    // The test window has no native focus. Exercise the exact IPC receiver
    // using the real desk frame, without fabricating a trusted user gesture.
    const n = windows.length;
    ipcMain.emit("windows:preview", { sender: desk.webContents, senderFrame: desk.webContents.mainFrame }, name);
    await until(name + " navigation", () => windows.length > n && windows[n].present);
    const preview = windows[n];
    assert.equal(preview.webContents.getURL().split("#")[0], "pip-preview://local/" + name + ".html?api=mock");
    await until(name + " content", () => js(preview,
      "!!document.querySelector('#app > *:not(.boot-error)') && document.querySelector('#app').textContent.length > 50"));
    assert.equal(await js(preview, "typeof window.pipDesk"), "undefined");
    const text = selector => js(preview, "document.querySelector(" + JSON.stringify(selector) + ")?.textContent");
    if (name === "onboarding") {
      assert.match(await text('[data-t="privacy"]'), /Simulation only.*Windows Watch.*Settings/);
      assert.match(await text('[data-t="scope-count"]'), /demo apps? selected/);
      assert.equal(await text('[data-t="watch-chip"]'), "Demo Watch OFF");
      await click(preview, '[data-t="watch-switch"]');
      assert.equal(await text('[data-t="watch-chip"]'), "Demo Watch ON");
      assert.match(await text('[data-t="standby"]'), /demo apps? selected/);
      assert.equal(startedWorkers, 1);
    } else if (name === "builder") {
      assert.match(await text('[data-t="api-badge"]'), /simulated/);
      assert.match(await text('[data-t="stage"]'), /Simulated pill preview/);
    } else {
      assert.equal(await text('[data-t="source"]'), "Simulated demo data");
      await click(preview, '[data-t="line-mode"][data-mode="morning"]');
      await until("Insights demo label", async () => await text(".ins-bar .pip-text") === "Demo · ready");
      const measure = async () => {
        const layout = await js(preview, "(() => {" +
          "const box=s=>document.querySelector(s).getBoundingClientRect();" +
          "const receipt=box('.done-note'),pill=box('.ins-bar .pip-pill');" +
          "return {width:innerWidth,height:innerHeight,receiptBottom:receipt.bottom,pillTop:pill.top," +
          "padding:getComputedStyle(document.querySelector('.page')).paddingBottom," +
          "undoVisible:!!document.querySelector('.done-note [data-act=undo-done]')};})()");
        assert.ok(layout.receiptBottom > 0 && layout.pillTop < layout.height);
        assert.ok(layout.pillTop - layout.receiptBottom >= 8, JSON.stringify(layout));
        assert.equal(layout.padding, "166px");
        measurements.layouts.push(layout);
      };
      await measure();
      preview.setContentSize(820, 640);
      await until("compact Insights", () => js(preview, "innerWidth <= 860 && innerHeight <= 660"));
      await measure();
      await click(preview, '[data-act="undo-done"]');
      await until("example undone", async () => (await text(".done-note .txt")).includes("Undone"));
      await measure();
      assert.deepEqual(measurements.layouts.map(row => row.undoVisible), [true, true, false]);
    }
    preview.destroy();
    steps.push(name + " offline preview");
  }
  assert.equal(startedWorkers, 1);
  for (const win of windows) if (!win.isDestroyed()) assert.equal(electron.BrowserWindow.prototype.isVisible.call(win), false);
  // Exercise the packaged close path, including Watch teardown. A forced
  // app.exit() here would skip the real before-quit and will-quit handlers.
  const contents = desk.webContents;
  app.once("quit", (_, code) => {
    measurements.cleanQuit = code === 0 && contents.isDestroyed();
    finish(measurements.cleanQuit ? undefined : new Error("Desk shutdown failed"));
  });
  desk.close();
}
check().catch(finish);
