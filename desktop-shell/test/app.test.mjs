import { test } from "node:test";
import assert from "node:assert/strict";
import { _electron as electron, chromium } from "playwright-core";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { setTimeout as delay } from "node:timers/promises";
import { mkdtempSync, mkdirSync, rmSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

const root = resolve(fileURLToPath(new URL("../", import.meta.url)));
const dir = resolve(root, "artifacts");
mkdirSync(dir, { recursive: true });

async function launch(t, replay) {
  const profile = mkdtempSync(resolve(dir, "test-"));
  const env = { ...process.env, MOCK_MODE: "false" };
  delete env.ELECTRON_RUN_AS_NODE;
  const executablePath = replay && process.env.PIP_TEST_PORTABLE === "1" &&
    resolve(root, "dist/Pip-win32-" + process.arch + "/Pip.exe");
  const args = [];
  if (!executablePath) args.push(root);
  args.push("--user-data-dir=" + profile);
  if (replay && !executablePath) args.push("--replay");
  let app;
  t.after(async () => {
    await app?.close();
    rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  });
  app = await electron.launch({ args, env, executablePath: executablePath || undefined, timeout: 25000 });
  const errors = [];
  app.process().stderr.on("data", data => {
    if (/error|failed/i.test(data)) t.diagnostic(data.toString().slice(0, 320));
  });
  const attach = page => {
    page.setDefaultTimeout(7000);
    page.on("pageerror", e => errors.push(e.message));
    page.on("console", msg => { if (msg.type() === "error") t.diagnostic(msg.text()); });
  };
  app.on("window", attach);
  for (const page of app.windows()) attach(page);
  await app.firstWindow();
  if (app.windows().length < 2) await app.waitForEvent("window", { timeout: 6000 });
  for (const page of app.windows()) await page.waitForURL(/\/(desk|overlay)\.html$/);
  const desk = app.windows().find(page => page.url().endsWith("/desk.html"));
  const overlay = app.windows().find(page => page.url().endsWith("/overlay.html"));
  const requests = [];
  desk.on("request", r => {
    if (r.method() === "POST") requests.push({ path: new URL(r.url()).pathname, body: r.postDataJSON() });
  });
  const mode = value => overlay.locator('.pip-dock[data-mode="' + value + '"]').waitFor({ state: "attached" });
  await mode("off");
  await desk.locator("#welcome").waitFor();
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(w => w.isFocusable()).focus());
  t.after(() => assert.deepEqual(errors, []));
  return { app, desk, overlay, requests, mode, args, env, profile };
}

async function checkHitRegion(app, overlay) {
  if (process.platform !== "win32") return;
  const hwnd = await app.evaluate(({ BrowserWindow }) =>
    BrowserWindow.getAllWindows().find(w => !w.isFocusable()).getNativeWindowHandle().readUInt32LE(0));
  const points = await overlay.evaluate(() => {
    const points = ["8,8"];
    for (const selector of [".pip-watch", ".pip-card", ".pip-mascot", "[data-action=accept]", "[data-action=wave_off]"]) {
      const {x,y,width,height} = document.querySelector(selector).getBoundingClientRect();
      points.push([x + width/2, (y + Math.min(innerHeight, y + height))/2]
        .map(n => Math.round(n * devicePixelRatio)).join(","));
    }
    return points.join(";");
  });
  const {stdout} = await promisify(execFile)("powershell.exe", ["-NoProfile", "-File",
    resolve(root, "test/check-region.ps1"), String(hwnd), points], {windowsHide:true, timeout:10000});
  assert.deepEqual(stdout.trim().split(/\s+/), ["False", "True", "True", "True", "True", "True"]);
}

test("desk → desktop offer → inline edit → one mock receipt → undo", { timeout: 65000 }, async t => {
  const { app, desk, overlay, requests, mode } = await launch(t, false);
  const snap = name => desk.screenshot({path: resolve(dir, name + ".png")});
  await snap("welcome");
  await desk.getByRole("button", { name: "Set up Pip" }).click();
  await snap("privacy");
  await desk.getByRole("button", { name: "Try a practice run" }).click();
  await snap("tutorial");
  assert.equal(await desk.locator(".pip-watch, .pip-pill, #pip-browser-root, input[type=file]").count(), 0);
  assert.equal(await overlay.getByRole("switch").count(), 1);
  assert.match(await desk.locator("footer").innerText(), /MOCK_MODE=true · Local API/);
  await desk.getByText(/INV-204/).click();
  await desk.locator("#read").click();
  await desk.waitForTimeout(760);
  assert.equal(requests.length, 0);
  await overlay.getByRole("switch").click();
  await mode("watching");
  await desk.locator("#read").dblclick();
  await mode("offer");
  assert.equal(requests.length, 1);
  assert.equal(requests[0].body.surface, "desktop");
  assert.equal(requests[0].body.case_id, "INV-204");
  assert.equal(await overlay.locator(".pip-pill:visible").count(), 1);
  assert.match(await overlay.locator(".pip-text").innerText(), /INV-204/);
  await overlay.locator(".pip-mascot").click();
  await desk.locator("#date.pip-ghost-active").waitFor();
  await desk.locator("#date").fill("2026-12-17");
  await overlay.getByText(/Follow-up date: 2026-12-17/i).waitFor();
  await snap("desk");
  await overlay.screenshot({path:resolve(dir, "overlay.png"),omitBackground:true});
  await checkHitRegion(app, overlay);
  await overlay.locator('[data-action="accept"]').click();
  await mode("done");
  assert.equal(requests.length, 2);
  assert.equal(requests[1].body.edited_values["followup-date"], "2026-12-17");
  assert.match(await overlay.locator(".pip-pill").innerText(), /2026-12-17/);
  assert.equal(await overlay.locator(".pip-badge").innerText(), "Simulated");
  assert.equal(await desk.locator("#status").innerText(), "Status: Open");
  assert.equal(await desk.locator("#notice").innerText(), "");
  await overlay.locator('[data-action="undo"]').click();
  await mode("undone");
  assert.equal(await desk.locator("#date").inputValue(), "");
  await desk.getByRole("button", {name:"Finish tour"}).click();
  await snap("home");
  await desk.getByRole("button", {name:"Settings"}).click();
  await snap("settings");
});

async function openDesk(ctx) {
  const { desk, overlay, mode, app } = ctx;
  await desk.getByText("Skip to home").click();
  await desk.getByText("Open practice desk").click();
  await desk.locator("#practice").waitFor();
  await focusDesk(app);
  for (let i=0; i<20 && !(await windows(app)).pipVisible; i++) await delay(50);
  assert.deepEqual(await windows(app), {count:2, deskFocused:true, pipVisible:true, deskVisible:true});
  await overlay.getByRole("switch").click();
  await mode("watching");
}
const readCase = async (desk, id) => {
  await desk.locator("#queue button").filter({hasText: id}).click();
  await desk.locator("#read").click();
};

test("offline replay, switching, reset and access boundaries", { timeout: 65000 }, async t => {
  const ctx = await launch(t, true);
  const { app, desk, overlay, requests, mode } = ctx;
  await openDesk(ctx);
  assert.match(await desk.locator("footer").innerText(), /Offline replay/);
  const origin = new URL(desk.url()).origin;
  assert.equal((await fetch(desk.url())).status, 403);
  assert.equal(await overlay.evaluate(async origin => (await fetch(origin + "/desk.html")).status, origin), 403);
  assert.deepEqual(await desk.evaluate(() => [typeof require, typeof process, typeof pipOverlay, window.open("about:blank")]), ["undefined","undefined","undefined",null]);
  await readCase(desk, "204");
  await mode("offer");
  await overlay.locator(".pip-mascot").click();
  await desk.locator("#date.pip-ghost-active").waitFor();
  await desk.locator("#queue button").first().click();
  await mode("watching");
  assert.equal(await desk.locator("#date").inputValue(), "");
  await desk.locator("#read").click();
  await mode("offer");
  await desk.locator("#reset").click();
  await mode("watching");
  assert.equal(requests.filter(r => r.path.endsWith("execute")).length, 0);
});

test("watch off drops an open offer and blocks stale approvals", { timeout: 45000 }, async t => {
  const ctx = await launch(t, true);
  const { desk, overlay, requests, mode } = ctx;
  await openDesk(ctx);
  await readCase(desk, "204");
  await mode("offer");
  await overlay.getByRole("switch").click();
  await mode("off");
  await desk.keyboard.press("Alt+ArrowRight");
  await desk.keyboard.press("Control+Shift+Space");
  await mode("watching");
  assert.equal(requests.length, 1);
});

test("wave-off, draft-only and preferences", { timeout: 65000 }, async t => {
  const ctx = await launch(t, true);
  const { app, desk, overlay, requests, mode } = ctx;
  await openDesk(ctx);
  await readCase(desk, "204");
  await mode("offer");
  await overlay.getByText("Not now").click();
  await mode("waved_off");
  const count = requests.length;
  await readCase(desk, "204");
  await desk.waitForTimeout(800);
  assert.equal(requests.length, count);
  assert.ok(requests.every(r => r.path.endsWith("notice")));
  await readCase(desk, "118");
  await mode("offer");
  await desk.keyboard.press("Alt+ArrowUp");
  await desk.locator("#body.pip-ghost-active").waitFor();
  await desk.locator("#body").fill("Practice only");
  await overlay.locator('[data-action="accept"]').click();
  await mode("confirm_send");
  assert.equal(await overlay.locator('[data-action="confirm_send"]').count(), 0);
  await desk.waitForTimeout(500);
  await desk.locator("#read").focus();
  await desk.keyboard.press("Alt+ArrowRight");
  assert.equal(requests.filter(r => r.path.endsWith("confirm-send")).length, 0);
  await overlay.getByText("Keep draft").click();
  await mode("done");
  assert.equal(requests.at(-2).body.edited_values["reminder-draft"], "Practice only");
  assert.equal(requests.at(-1).body.confirmed, false);
  await desk.getByRole("button", {name:"Activity"}).click();
  await mode("off");
  await desk.getByText("INV-204 · Waved off").waitFor();
  await desk.getByText("Clear activity").click();
  assert.equal(await desk.locator("#runs .row").count(), 0);
  await desk.getByRole("button", {name:"Settings"}).click();
  await desk.locator("#shortcuts").uncheck();
  await desk.locator("#motion").uncheck();
  await desk.locator("#hover").uncheck();
  await desk.getByRole("button", {name:"Practice desk"}).click();
  await desk.keyboard.press("Control+Shift+Space");
  await mode("off");
  assert.deepEqual(await desk.evaluate(() => window.pipDesk.preferences()), {
    setup: true, motion: false, hover: false, shortcuts: false,
  });
  assert.equal(await app.evaluate(({BrowserWindow}) => BrowserWindow.getAllWindows().length), 2);
});

test("late replies cannot cross a closed or reopened invoice", { timeout: 55000 }, async t => {
  const ctx = await launch(t, true);
  const { desk, mode, requests } = ctx;
  await openDesk(ctx);
  await desk.route("**/api/v1/notice", async route => {
    await delay(480);
    await route.continue().catch(() => {});
  });
  for (const action of ["reset", "switch", "off"]) {
    const pending = desk.waitForRequest("**/api/v1/notice");
    const response = desk.waitForResponse("**/api/v1/notice");
    await readCase(desk, "204");
    await pending;
    if (action === "off") {
      await desk.keyboard.press("Control+Shift+Space");
      await mode("off");
      await desk.keyboard.press("Control+Shift+Space");
    } else {
      await desk.locator(action === "reset" ? "#reset" : "#queue button:first-child").click();
      await desk.locator("#queue button:last-child").click();
    }
    await response;
    await delay(150);
    await mode("watching");
  }
  assert.equal(requests.length, 3);
});

async function focusDesk(app) {
  await app.evaluate(({BrowserWindow}) => BrowserWindow.getAllWindows().find(w => w.isFocusable()).focus());
  for (let i=0; i<20; i++) {
    const state = await windows(app);
    if (state.deskFocused && state.pipVisible) return;
    await delay(50);
  }
  assert.deepEqual(await windows(app), {count:2, deskFocused:true, pipVisible:true, deskVisible:true});
}
const windows = app => app.evaluate(({BrowserWindow}) => {
  const all = BrowserWindow.getAllWindows();
  const pip = all.find(w => !w.isFocusable());
  const desk = all.find(w => w.isFocusable());
  return { count: all.length, deskFocused: desk.isFocused(), pipVisible: pip.isVisible(), deskVisible: desk.isVisible() };
});

test("Chrome coexistence, delayed notice, single instance and tray restore", {
  skip: process.env.PIP_TEST_CHROME !== "1", timeout: 80000,
}, async t => {
  const ctx = await launch(t, true);
  const { app, desk, overlay, requests, mode, args, env } = ctx;
  await openDesk(ctx);
  assert.deepEqual(await windows(app), {count:2, deskFocused:true, pipVisible:true, deskVisible:true});
  let release;
  const paused = new Promise(resolve => { release = resolve; });
  await desk.route("**/api/v1/notice", async route => { await paused; await route.continue().catch(() => {}); });
  const pending = desk.waitForRequest("**/api/v1/notice");
  await readCase(desk, "204");
  await pending;
  // Headed Chrome owned by this test, ephemeral profile, no account, extension or remote page.
  const chrome = await chromium.launch({channel:"chrome", headless:false, args:["--disable-extensions", "--disable-sync"]});
  t.after(() => chrome.close());
  const tab = await chrome.newPage();
  await tab.route("**/*", route => route.abort());
  await tab.setContent('<title>Synthetic invoice</title><button>Read latest reply</button><input>');
  async function switchToChrome() {
    // bringToFront alone selects a tab but Windows can leave Electron active.
    await app.evaluate(({BrowserWindow}) => BrowserWindow.getAllWindows().find(w => w.isFocusable()).blur());
    await tab.bringToFront();
    await tab.locator("input").focus();
    await tab.waitForFunction(() => document.hasFocus(), undefined, {timeout:3000});
    await delay(150);
  }
  await switchToChrome();
  assert.equal((await windows(app)).deskFocused, false);
  assert.equal((await windows(app)).pipVisible, false);
  release();
  await mode("offer");
  await tab.locator("button").click();
  await tab.locator("input").fill("Synthetic");
  await tab.keyboard.press("Alt+ArrowRight");
  await tab.keyboard.press("Escape");
  await delay(180);
  assert.equal((await windows(app)).pipVisible, false);
  assert.equal(requests.length, 1);
  await focusDesk(app);
  assert.equal((await windows(app)).pipVisible, true);
  assert.equal(await overlay.locator(".pip-pill:visible").count(), 1);
  await overlay.getByText("Run", {exact:true}).click();
  await mode("done");
  assert.equal(requests.filter(r => r.path.endsWith("execute")).length, 1);
  await desk.evaluate(() => window.pipDesk.windowAction("hide"));
  await mode("off");
  assert.equal((await windows(app)).deskVisible, false);
  await tab.bringToFront();
  // A real duplicate launch calls the same show() as the tray menu.
  const executable = await app.evaluate(() => process.execPath);
  await promisify(execFile)(executable, args, {env, timeout:12000});
  await delay(300);
  assert.deepEqual(await windows(app), {count:2, deskFocused:false, pipVisible:false, deskVisible:true});
});
