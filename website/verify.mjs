// Headless Chrome verification (desktop 1280x800, phone 390x844 touch) over the Chrome DevTools Protocol.
// Usage: node verify.mjs   (env: CHROME=/path/to/chrome, SCREENSHOT_DIR=dir; default website/screenshots, git-ignored)
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { startServer } from "./serve.mjs";
import { isAllowedHref } from "./downloads.mjs";

const here = fileURLToPath(new URL(".", import.meta.url));
const outDir = process.env.SCREENSHOT_DIR || join(here, "screenshots");
mkdirSync(outDir, { recursive: true });
const chromeBin = process.env.CHROME || ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/usr/bin/google-chrome", "/usr/bin/chromium", "/usr/bin/chromium-browser"].find(existsSync);
if (!chromeBin) { console.error("No Chrome found; set CHROME"); process.exit(2); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class CDP {
  constructor(ws) { this.ws = ws; this.id = 0; this.wait = new Map(); this.handlers = []; ws.onmessage = (m) => this.onMsg(JSON.parse(m.data)); }
  static async connect(url) { const ws = new WebSocket(url); await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; }); return new CDP(ws); }
  onMsg(msg) {
    if (msg.id && this.wait.has(msg.id)) { const { res, rej } = this.wait.get(msg.id); this.wait.delete(msg.id); msg.error ? rej(new Error(msg.error.message)) : res(msg.result); }
    else if (msg.method) for (const h of this.handlers) h(msg);
  }
  send(method, params = {}) { const id = ++this.id; this.ws.send(JSON.stringify({ id, method, params })); return new Promise((res, rej) => this.wait.set(id, { res, rej })); }
  on(fn) { this.handlers.push(fn); }
}

const server = await startServer(0);
const base = "http://127.0.0.1:" + server.address().port + "/";
const profile = mkdtempSync(join(tmpdir(), "pip-web-verify-"));
const args = ["--headless=new", "--remote-debugging-port=0", "--user-data-dir=" + profile, "--no-first-run", "--no-default-browser-check", "--disable-extensions", "--disable-gpu", "--hide-scrollbars", "about:blank"];
if (process.getuid && process.getuid() === 0) args.unshift("--no-sandbox");
const chrome = spawn(chromeBin, args, { stdio: ["ignore", "ignore", "pipe"] });
let port = 0;
for (let i = 0; i < 100 && !port; i++) { await sleep(100); try { port = Number(readFileSync(join(profile, "DevToolsActivePort"), "utf8").split("\n")[0]); } catch {} }
if (!port) throw new Error("Chrome did not start");

const failures = [];
const check = (ok, msg) => { if (!ok) failures.push(msg); return ok; };
const results = { base, screenshots: [], viewports: {} };

async function runViewport(vp) {
  const target = await (await fetch("http://127.0.0.1:" + port + "/json/new?about:blank", { method: "PUT" })).json();
  const cdp = await CDP.connect(target.webSocketDebuggerUrl);
  const errors = [], requests = [];
  cdp.on((m) => {
    if (m.method === "Runtime.exceptionThrown") errors.push("exception: " + (m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text));
    if (m.method === "Runtime.consoleAPICalled" && ["error", "assert", "warning"].includes(m.params.type)) errors.push("console." + m.params.type + ": " + m.params.args.map((a) => a.value ?? a.description).join(" "));
    if (m.method === "Log.entryAdded" && m.params.entry.level === "error") errors.push("log: " + m.params.entry.text + " " + (m.params.entry.url || ""));
    if (m.method === "Network.requestWillBeSent") requests.push(m.params.request.url);
  });
  await Promise.all(["Runtime.enable", "Log.enable", "Network.enable", "Page.enable"].map((x) => cdp.send(x)));
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: vp.w, height: vp.h, deviceScaleFactor: vp.mobile ? 2 : 1, mobile: vp.mobile });
  if (vp.mobile) await cdp.send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 5 });
  const ev = async (expr) => { const r = await cdp.send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true }); if (r.exceptionDetails) throw new Error(expr + " -> " + r.exceptionDetails.text); return r.result.value; };
  const key = async (key, code, vk, modifiers = 0, text) => {
    await cdp.send("Input.dispatchKeyEvent", { type: text ? "keyDown" : "rawKeyDown", key, code, windowsVirtualKeyCode: vk, modifiers, text });
    await cdp.send("Input.dispatchKeyEvent", { type: "keyUp", key, code, windowsVirtualKeyCode: vk, modifiers });
    await sleep(120);
  };
  const shot = async (name, full = false) => {
    let clip;
    if (full) { const m = await cdp.send("Page.getLayoutMetrics"); clip = { x: 0, y: 0, width: vp.w, height: Math.ceil(m.cssContentSize.height), scale: 1 }; }
    const { data } = await cdp.send("Page.captureScreenshot", { format: "png", captureBeyondViewport: full, ...(clip ? { clip } : {}) });
    const file = join(outDir, vp.name + "-" + name + ".png");
    writeFileSync(file, Buffer.from(data, "base64"));
    results.screenshots.push(file);
  };
  const overflow = () => ev("document.documentElement.scrollWidth - window.innerWidth");
  const r = { routes: {}, keyboard: {}, tutorial: {}, docs: {}, downloads: {} };

  await cdp.send("Page.navigate", { url: base + "#/" });
  await sleep(900);

  // Routes: visible view, heading, overflow, screenshot.
  for (const [route, hash] of [["home", "#/"], ["tutorial", "#/tutorial"], ["docs", "#/docs"], ["downloads", "#/downloads"]]) {
    await ev("location.hash = " + JSON.stringify(hash));
    await sleep(350);
    const info = await ev("(() => { const v = [...document.querySelectorAll('[data-view]')].filter(s => !s.hidden).map(s => s.dataset.view); return { v, h1: document.querySelector('[data-view=\"' + v[0] + '\"] h1').textContent, current: document.querySelector('nav [aria-current=page]')?.textContent || null }; })()");
    const ov = await overflow();
    r.routes[route] = { ...info, overflowPx: ov };
    check(info.v.length === 1 && info.v[0] === route, vp.name + " route " + route + " shows " + info.v);
    check(ov <= 0, vp.name + " horizontal overflow on " + route + ": " + ov + "px");
    await shot(route, true);
  }
  check(r.routes.home.h1 === "A little help with your next step", vp.name + " headline");

  // Keyboard: Tab to skip link, Enter focuses main; Tab through nav and open Tutorial with Enter.
  await ev("location.hash = '#/'"); await sleep(200);
  await cdp.send("Page.reload", { ignoreCache: true });
  await sleep(900);
  await key("Tab", "Tab", 9);
  r.keyboard.firstTab = await ev("document.activeElement.className + ':' + document.activeElement.textContent");
  check(r.keyboard.firstTab.startsWith("skip"), vp.name + " first Tab reaches skip link: " + r.keyboard.firstTab);
  await key("Enter", "Enter", 13, 0, "\r");
  r.keyboard.afterSkip = await ev("document.activeElement.id");
  check(r.keyboard.afterSkip === "main", vp.name + " skip link moves focus to main");
  await ev("document.querySelector('.brand').focus()");
  let reached = "";
  for (let i = 0; i < 6 && reached !== "Tutorial"; i++) { await key("Tab", "Tab", 9); reached = await ev("document.activeElement.textContent.trim()"); }
  check(reached === "Tutorial", vp.name + " Tab reaches Tutorial nav link");
  await key("Enter", "Enter", 13, 0, "\r");
  await sleep(300);
  r.keyboard.enterTutorial = await ev("location.hash + ' focus=' + document.activeElement.id");
  check(r.keyboard.enterTutorial === "#/tutorial focus=tutorial-title", vp.name + " Enter opens tutorial and focuses its heading: " + r.keyboard.enterTutorial);

  // Tutorial flow.
  const T = (q) => ev("(() => { " + q + " })()");
  const pills = () => ev("document.querySelectorAll('[data-pip-pill], .pip-pill').length");
  const st = () => T("const s = document.querySelector('.tut-dock'); const p = document.querySelector('[data-pip-pill]'); return { mascot: s.dataset.mascot, watch: document.querySelector('[data-watch]').getAttribute('aria-checked'), pill: p.hidden ? null : p.querySelector('.pip-text').textContent, record: document.querySelector('[data-record]').textContent, card: !document.querySelector('[data-pip-card]').hidden };");
  let s = await st();
  r.tutorial.start = s;
  check(s.watch === "false" && s.mascot === "sleeping" && s.pill === null, vp.name + " tutorial starts Watch OFF: " + JSON.stringify(s));
  await key(" ", "Space", 32, 2 | 8, " ");
  s = await st(); r.tutorial.watchOn = s;
  check(s.watch === "true" && s.mascot === "idle", vp.name + " Ctrl+Shift+Space turns Watch ON: " + JSON.stringify(s));
  await T("document.querySelector('[data-act=read]').click()");
  await sleep(900);
  s = await st(); r.tutorial.offer = s;
  check(s.mascot === "peek" && s.pill === "Follow up INV-204?", vp.name + " offer for INV-204 after pause: " + JSON.stringify(s));
  await shot("tutorial-offer");
  await key("ArrowUp", "ArrowUp", 38, 1);
  await sleep(200);
  s = await st();
  check(s.card && s.mascot === "working", vp.name + " Alt+Up opens details: " + JSON.stringify(s));
  r.tutorial.cardFocus = await ev("document.activeElement.id");
  check(r.tutorial.cardFocus === "pip-field", vp.name + " focus moves into the editable field");
  await T("const f = document.querySelector('#pip-field'); f.value = '2026-12-16'; f.dispatchEvent(new Event('input', { bubbles: true }));");
  await sleep(100);
  await shot("tutorial-review");
  await T("document.querySelector('[data-pip-card] [data-act=save]').click()");
  await sleep(1000);
  s = await st(); r.tutorial.saved = s;
  check(s.record === "2026-12-16" && s.mascot === "done" && /Follow-up on 2026-12-16/.test(s.pill), vp.name + " INV-204 saved with edited date: " + JSON.stringify(s));
  await shot("tutorial-saved");
  await T("document.querySelector('[data-pip-pill] [data-act=undo]').click()");
  await sleep(200);
  s = await st(); r.tutorial.undone = s;
  check(s.record === "Not set" && /Undone/.test(s.pill), vp.name + " Undo restores INV-204: " + JSON.stringify(s));
  await T("document.querySelector('[data-case=\"INV-118\"]').click()");
  await T("document.querySelector('[data-act=read]').click()");
  await sleep(900);
  s = await st();
  check(s.pill === "Draft reminder INV-118?", vp.name + " INV-118 offers a draft: " + JSON.stringify(s));
  await T("document.querySelector('[data-pip-pill] [data-act=review]').click()");
  await sleep(150);
  await T("const f = document.querySelector('#pip-field'); f.value = 'Hi Alder Studio, could you share a payment date?'; f.dispatchEvent(new Event('input', { bubbles: true }));");
  await T("document.querySelector('[data-pip-card] [data-act=save]').click()");
  await sleep(150);
  const confirm = await T("return [...document.querySelectorAll('[data-confirm] button')].map(b => b.textContent)");
  check(JSON.stringify(confirm) === JSON.stringify(["Confirm & Send", "Keep draft"]), vp.name + " INV-118 asks Confirm & Send / Keep draft: " + confirm);
  await shot("tutorial-draft-confirm");
  await T("document.querySelector('[data-act=confirmSend]').click()");
  await sleep(200);
  s = await st(); r.tutorial.draft = s;
  check(/Draft saved \(not sent\)/.test(s.record) && /nothing was sent/i.test(s.pill), vp.name + " INV-118 stays draft-only: " + JSON.stringify(s));
  r.tutorial.pills = await pills();
  check(r.tutorial.pills === 1, vp.name + " exactly one Pip pill (" + r.tutorial.pills + ")");
  r.tutorial.guide = await ev("document.querySelector('.guide-now').textContent");
  check(/complete/.test(r.tutorial.guide), vp.name + " guide completes: " + r.tutorial.guide);
  check(await overflow() <= 0, vp.name + " no overflow after tutorial");
  await shot("tutorial-done", true);

  // Docs search.
  await ev("location.hash = '#/docs'"); await sleep(300);
  await ev("document.querySelector('#doc-search').focus()");
  await cdp.send("Input.insertText", { text: "offline replay" }); await sleep(150);
  r.docs.offline = await ev("[...document.querySelectorAll('[data-guide-id]')].filter(a => !a.hidden).map(a => a.dataset.guideId)");
  check(r.docs.offline.includes("practice-offline-vs-chrome"), vp.name + " search finds offline replay guide: " + r.docs.offline);
  await shot("docs-search");
  await ev("{ const i = document.querySelector('#doc-search'); i.value = 'zzzz'; i.dispatchEvent(new Event('input')); }"); await sleep(100);
  r.docs.none = await ev("[document.querySelectorAll('[data-guide-id]:not([hidden])').length, !document.querySelector('[data-empty]').hidden]");
  check(r.docs.none[0] === 0 && r.docs.none[1], vp.name + " empty search state");
  await ev("{ const i = document.querySelector('#doc-search'); i.value = ''; i.dispatchEvent(new Event('input')); }");

  // Downloads destinations.
  await ev("location.hash = '#/downloads'"); await sleep(300);
  r.downloads = await ev("[...document.querySelectorAll('[data-download]')].map(c => ({ id: c.dataset.download, label: c.querySelector('[data-label]').textContent, status: c.querySelector('[data-status]').textContent, checksum: c.querySelector('[data-checksum]').textContent, hrefs: [...c.querySelectorAll('a')].map(a => a.getAttribute('href')) }))");
  const allHrefs = await ev("[...document.querySelectorAll('a[href]')].map(a => a.getAttribute('href'))");
  for (const h of allHrefs) check(isAllowedHref(h), vp.name + " disallowed link " + h);
  check(r.downloads.length === 3 && /Unsigned Windows preview/.test(r.downloads[0].label) && /#38/.test(r.downloads[2].label), vp.name + " download cards");
  check(r.downloads.every((d) => /not published/.test(d.checksum) && !/[a-f0-9]{64}/.test(d.checksum)), vp.name + " no fabricated checksums");

  r.errors = errors;
  r.offsiteRequests = requests.filter((u) => !u.startsWith(base) && !u.startsWith("data:"));
  check(errors.length === 0, vp.name + " console/page errors: " + errors.join(" | "));
  check(r.offsiteRequests.length === 0, vp.name + " off-site requests: " + r.offsiteRequests.join(", "));
  results.viewports[vp.name] = r;
  cdp.ws.close();
}

try {
  await runViewport({ name: "desktop", w: 1280, h: 800, mobile: false });
  await runViewport({ name: "phone", w: 390, h: 844, mobile: true });
} catch (e) { failures.push("crash: " + e.stack); }
finally { chrome.kill("SIGKILL"); server.close(); await sleep(200); rmSync(profile, { recursive: true, force: true }); }

results.failures = failures;
writeFileSync(join(outDir, "verify-report.json"), JSON.stringify(results, null, 2));
for (const [name, v] of Object.entries(results.viewports)) {
  console.log(name + ": routes " + Object.entries(v.routes).map(([k, x]) => k + " overflow=" + x.overflowPx).join(", ") + " · errors " + v.errors.length + " · off-site " + v.offsiteRequests.length + " · pills " + v.tutorial.pills);
}
console.log(results.screenshots.length + " screenshots in " + outDir);
if (failures.length) { console.error("FAIL\n- " + failures.join("\n- ")); process.exit(1); }
console.log("verify: ok");
