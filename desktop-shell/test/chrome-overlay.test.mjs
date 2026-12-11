import { test } from "node:test";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { serve } from "../service.mjs";
import { createChromeReceiver } from "../chrome-receiver.cjs";
import { B, fixture, result, view } from "./chrome-fixtures.mjs";

// Real renderer modules, synthetic preloads. Headless Shell uses a disposable
// profile. No extension, personal Chrome, visible window or desktop capture.
test("one overlay, deliberate Review and Approve, simulated Activity, return to practice", { timeout: 25000 }, async t => {
  const errors = [];
  const service = await serve({ label: "Offline replay", close() {}, call() { errors.push("unexpected API call"); } });
  t.after(() => service.close());
  const browser = await chromium.launch({ headless: true, executablePath: process.env.PIP_TEST_HEADLESS_SHELL });
  t.after(() => browser.close());
  async function page(role) {
    const p = await browser.newPage({ viewport: { width: 1130, height: role === "overlay" ? 415 : 840 } });
    p.setDefaultTimeout(4000);
    p.on("pageerror", e => errors.push(e.message));
    await p.route("**/*", route => {
      const request = route.request();
      if (new URL(request.url()).origin !== service.origin || request.method() !== "GET") {
        errors.push("unexpected request");
        return route.abort();
      }
      return route.continue({ headers: { ...request.headers(), "X-Pip-Session": service.keys[role] } });
    });
    await p.addInitScript(() => {
      window.actions = [];
      window.pipOverlay = { linux: true, layout(boxes) { window.boxes = boxes; }, onPaint(fn) { window.paint = fn; },
        action(...args) { window.actions.push(args); }, painted(id) { window.presented = id; } };
      window.pipDesk = { mac: false, preferences: async () => ({ setup: true }), paint() {}, onAction() {},
        onChromeActivity(fn) { window.activity = fn; } };
    });
    await p.goto(service.origin + "/" + role + ".html");
    return p;
  }
  const p = await page("overlay");
  const paint = (revision, state, chrome = true) => p.evaluate(data => {
    window.paint(data);
    if (window.presented !== data.revision) throw Error("Paint not acknowledged");
  }, { revision, state, settings: { motion: false, shortcuts: true, hover: true }, chrome });
  const actions = () => p.evaluate(() => window.actions);
  const button = p.locator('[data-action="accept"]');
  const f = fixture();
  const frames = [], activity = [];
  const chrome = createChromeReceiver({ eligible: () => true, load: f.load,
    paint: s => frames.push(s), clear() {}, activity: item => activity.push(item), onStop() {} });
  await chrome.connect();
  t.after(() => chrome.stop());
  const { onView, onActivity } = f.sessions[0];
  async function show(v) {
    const id = frames.length + 1;
    onView(v);
    assert.equal(frames.length, id);
    await paint(id, frames.at(-1));
  }
  await show(view(1));
  assert.equal(await p.locator(".pip-pill:visible").count(), 1);
  assert.ok(await p.evaluate(() => window.boxes.length > 0));
  assert.equal(await p.locator(".pip-watch").isVisible(), false);
  assert.equal(await p.locator(".pip-hint").isVisible(), false);
  assert.equal(await button.innerText(), "Review");
  await button.dblclick();
  assert.deepEqual(await actions(), [["accept", 1]]);
  assert.ok(chrome.act(...(await actions()).at(-1)));
  await show(view(2, { mode: "review", value: "" }));
  assert.equal(await button.innerText(), "Approve");
  assert.ok(await button.isDisabled());
  await show(view(3, { mode: "review" }));
  assert.match(await p.locator(".pip-card").innerText(), /2026-12-17/);
  assert.equal(await p.locator(".pip-card blockquote").count(), 0);
  assert.match(await p.locator(".pip-card").innerText(), /current reply in Chrome/);
  await button.hover();
  await p.mouse.down();
  onView(null);
  await show(view(1, { session: B }));
  await p.mouse.up();
  await button.evaluate(node => node.click()); // untrusted event
  assert.deepEqual(await actions(), [["accept", 1]]);
  await button.click();
  assert.ok(chrome.act(...(await actions()).at(-1)));
  await show(view(2, { session: B, mode: "review" }));
  await button.click();
  assert.deepEqual(await actions(), [["accept", 1], ["accept", 4], ["accept", 5]]);
  assert.ok(chrome.act(...(await actions()).at(-1)));
  assert.deepEqual(activity, []);
  await show(view(3, { session: B, mode: "done" }));
  onActivity(result);
  onActivity(result);
  assert.deepEqual(activity, [result]);
  assert.equal(await p.locator(".pip-badge").innerText(), "Simulated");
  assert.match(await p.locator(".pip-pill").innerText(), /Saved in Chrome/);
  assert.equal(await p.locator(".pip-btn").count(), 0);
  await paint(7, { watching: false, mode: "off" }, false);
  assert.ok(await p.locator(".pip-watch").isVisible());
  assert.equal(await p.locator(".pip-watch").getAttribute("aria-checked"), "false");
  assert.equal(await p.locator(".pip-pill:visible").count(), 0);

  // Both desk modes can report simulated=false before any receipt. The switch
  // describes the scope of Watch. Only the result can label a run as simulated.
  const watch = p.locator(".pip-watch");
  const scope = "Watch only checks replies you open in this practice desk.";
  assert.equal(await watch.getAttribute("title"), scope);
  assert.equal(await watch.evaluate(node => getComputedStyle(node, "::before").content), '"DESK"');
  for (const simulated of [true, false]) {
    const state = view(1, { mode: "done" }).state;
    state.simulated = simulated;
    state.receipt.mock_mode = simulated;
    await paint(simulated ? 8 : 9, state, false);
    assert.equal(await watch.getAttribute("title"), scope);
    assert.deepEqual(await p.locator(".pip-badge").allTextContents(), simulated ? ["Simulated"] : []);
  }

  const desk = await page("desk");
  await desk.evaluate(item => window.activity(item), activity[0]);
  await desk.locator("nav [data-go=history]").click();
  assert.equal(await desk.locator("#runs .row").count(), 1);
  assert.match(await desk.locator("#runs").innerText(), /INV-204 · Saved in Chrome/);
  assert.ok((await desk.locator("#runs").innerText()).includes(result.detail));
  await desk.locator("#clear").click();
  assert.equal(await desk.locator("#runs .row").count(), 0);
  assert.deepEqual(errors, []);
});
