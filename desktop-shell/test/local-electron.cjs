// Windows-only opt-in check. Run via hidden-desktop.py. Use the actual main
// process, two BrowserWindows, preloads, native guards and renderer controls.
const { app, BrowserWindow } = require("electron");
const { execFileSync } = require("node:child_process");
const { appendFileSync } = require("node:fs");
const { join } = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const assert = require("node:assert/strict");

const name = process.env.PIP_TEST_DESKTOP;
if (!/^PipTest-[a-f0-9]{32}$/.test(name)) throw new Error("Run npm run test:electron from desktop-shell.");
// This private desktop has no display. Avoid relying on GPU availability.
app.disableHardwareAcceleration();
const report = text => appendFileSync(join(process.env.TEMP, "result.txt"), text);
function verifyWindow(win, ...point) {
  const hwnd = win.getNativeWindowHandle().readUInt32LE(0).toString();
  execFileSync(process.env.PIP_TEST_PYTHON, ["-I", "-S", "-B", join(__dirname, "hidden-desktop.py"),
    hwnd, String(process.pid), name, ...point.map(String)], { windowsHide: true, timeout: 10000 });
}
app.on("browser-window-created", (_, win) => {
  try {
    assert.equal(win.isVisible(), false);
    verifyWindow(win);
  } catch {
    report("Could not verify window isolation. Stopped before showing the desk.");
    app.exit(1);
  }
});

async function until(description, check, timeout = 20000) {
  const end = Date.now() + timeout;
  for (;;) {
    const result = await check();
    if (result) return result;
    if (Date.now() >= end) throw new Error("Timed out waiting for " + description);
    await delay(50);
  }
}

const read = (win, expression) => win.webContents.executeJavaScript(expression);
async function click(win, selector) {
  const { scale, ...point } = await until(selector, () => read(win, `(() => {
    const el = document.querySelector(${JSON.stringify(selector)});
    if (!el || el.disabled || !el.getClientRects().length) return false;
    el.scrollIntoView({ block: "nearest" });
    for (const animation of el.getAnimations({subtree:true})) {
      if (animation.playState === "running" && animation.effect.getTiming().iterations !== Infinity) return false;
    }
    const box = el.getBoundingClientRect();
    const x = Math.floor((Math.max(0, box.left) + Math.min(innerWidth, box.right))/2);
    const y = Math.floor((Math.max(0, box.top) + Math.min(innerHeight, box.bottom))/2);
    return el.contains(document.elementFromPoint(x, y)) && { x, y, scale: devicePixelRatio };
  })()`));
  if (!win.isFocusable()) {
    try { verifyWindow(win, Math.round(point.x * scale), Math.round(point.y * scale)); }
    catch { throw new Error("Windows hit region check failed for " + selector); }
  }
  // Send input to this webContents only. Never move or click the OS pointer.
  win.webContents.sendInputEvent({ type: "mouseMove", ...point });
  for (const type of ["mouseDown", "mouseUp"]) {
    win.webContents.sendInputEvent({ type, ...point, button: "left", clickCount: 1 });
  }
}

async function exercise() {
  await until("two native windows", () => BrowserWindow.getAllWindows().length === 2, 90000);
  const windows = BrowserWindow.getAllWindows();
  const desk = windows.find(w => w.isFocusable());
  const overlay = windows.find(w => !w.isFocusable());
  await until("the isolated desk", () => desk.isVisible(), 120000);
  assert.equal(overlay.getParentWindow(), desk);
  assert.equal(overlay.isVisible(), false);
  assert.equal(process.env.MOCK_MODE, "true");
  assert.equal(await read(desk, "typeof process + ':' + typeof require"), "undefined:undefined");
  const requests = [];
  desk.webContents.session.webRequest.onCompleted(request => {
    if (request.method === "POST") requests.push([new URL(request.url).pathname, request.statusCode]);
  });
  desk.focus();
  await until("desk focus", () => desk.isFocused());
  await click(desk, "#welcome [data-go=home]");
  assert.equal(await read(desk, "document.querySelectorAll('[data-pip] .pip-inline .pip-mascot').length"), 4);
  await click(desk, "#local-open");
  await until("local practice", () => read(desk, "document.body.dataset.page === 'local'"), 30000);
  assert.equal(await read(desk, "document.querySelector('#simulation-label').hidden && !document.querySelector('#browser-label').hidden"), true);
  await until("visible pill on the isolated desktop", () => overlay.isVisible());
  const mode = (value, timeout) => until("pill " + value, async () => {
    const current = await read(overlay, "document.querySelector('.pip-dock')?.dataset.mode");
    if (current === "error") throw new Error(await read(overlay, "document.querySelector('.pip-text').innerText"));
    return current === value;
  }, timeout);
  await mode("off");
  assert.equal(await read(overlay, "document.querySelector('.pip-watch').getAttribute('aria-checked')"), "false");
  const mockLabel = await read(overlay, `(() => {
    const watch = document.querySelector('.pip-watch');
    return /MOCK/i.test(watch.title + getComputedStyle(watch, '::before').content);
  })()`);
  assert.equal(mockLabel, false, "Watch must describe the practice desk in both modes");
  await click(overlay, ".pip-watch");
  await mode("watching");
  assert.ok(desk.isFocused());
  const invoice = "#queue button:last-child";
  const values = () => read(desk, "[document.querySelector('#status').textContent, document.querySelector('#date').value]");
  await click(desk, invoice);
  const before = await values();
  assert.deepEqual(before, ["Status: Open", ""]);
  await click(desk, "#read");
  await mode("offer");
  await click(overlay, ".pip-mascot");
  await until("date preview", () => read(desk, "document.querySelector('#date').value === '2026-12-14'"));
  await read(desk, `(() => {
    const date = document.querySelector('#date');
    date.value = '2026-12-17';
    date.dispatchEvent(new Event('input', { bubbles: true }));
  })()`);
  await until("edited overlay", () => read(overlay, "document.querySelector('.pip-pill').innerText.includes('2026-12-17')"));
  await click(overlay, '[data-action="accept"]');
  await until("submitted offer", () => read(overlay, "document.querySelector('.pip-dock').dataset.mode !== 'offer'"));
  await mode("done", 98000);
  assert.deepEqual(await values(), ["Status: Follow-up on 2026-12-17", "2026-12-17"]);
  assert.doesNotMatch(await read(overlay, "document.querySelector('.pip-pill').innerText"), /simulat/i);
  await click(overlay, '[data-action="undo"]');
  await mode("watching");
  assert.deepEqual(await values(), before);
  assert.ok(desk.isFocused());
  await click(desk, "#queue button:first-child");
  await click(desk, invoice);
  assert.deepEqual(await values(), before);
  await click(desk, 'nav [data-go="history"]');
  await until("hidden overlay", () => !overlay.isVisible());
  await until("local session close", () => requests.some(([route, code]) => route === "/api/v1/cancel" && code === 200));
  const rows = await read(desk, "Array.from(document.querySelectorAll('#runs .row'), el => el.innerText)");
  assert.equal(rows.length, 2);
  assert.match(rows[0], /Undo verified/);
  assert.match(rows[1], /Save verified/);
  assert.deepEqual(requests.filter(([route]) => /execute|undo/.test(route)),
    [["/api/v1/execute", 200], ["/api/v1/undo", 200]]);
  report("Electron desk, overlay IPC and hit regions, Watch off, focus, local browser, INV-204 Open -> 2026-12-17 -> Open, reopen, Activity.\nPASS");
}

require("../main.cjs");
app.whenReady().then(exercise).catch(error => {
  report(error.stack);
  process.exitCode = 1;
}).finally(() => app.quit());
