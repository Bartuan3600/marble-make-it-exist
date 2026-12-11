import { test } from "node:test";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { serve } from "../service.mjs";
import { createChromeReceiver } from "../chrome-receiver.cjs";
import { B, fixture, result, view } from "./chrome-fixtures.mjs";

// Real renderer modules, synthetic preloads. Headless Shell uses a disposable
// profile. No extension, personal Chrome, visible window or desktop capture.
async function renderer(t, reducedMotion = "no-preference") {
  const errors = [];
  const service = await serve({ label: "Offline replay", close() {}, call() { errors.push("unexpected API call"); } });
  t.after(() => service.close());
  const browser = await chromium.launch({ headless: true, executablePath: process.env.PIP_TEST_HEADLESS_SHELL });
  t.after(() => browser.close());
  async function page(role) {
    const p = await browser.newPage({ viewport: { width: 1130, height: role === "overlay" ? 415 : 840 }, reducedMotion });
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
  const paint = (revision, state, chrome = true, motion = false) => p.evaluate(data => {
    window.paint(data);
    if (window.presented !== data.revision) throw Error("Paint not acknowledged");
  }, { revision, state, settings: { motion, shortcuts: true, hover: true }, chrome });
  return { p, paint, page, errors };
}

test("one overlay, deliberate Review and Approve, simulated Activity, return to practice", { timeout: 25000 }, async t => {
  const { p, paint, page, errors } = await renderer(t);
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

test("native regions match the resting desk and Chrome controls, including the positioned row", async t => {
  const { p, paint, errors } = await renderer(t, "reduce");
  async function check(...selectors) {
    const { boxes, controls, buttons } = await p.evaluate(selectors => {
      const controls = selectors.map(selector => {
        const { left, top, right, bottom } = document.querySelector(selector).getBoundingClientRect();
        return [Math.max(0, left), Math.max(0, top), Math.min(innerWidth, right), Math.min(innerHeight, bottom)];
      });
      const buttons = [...document.querySelectorAll(".pip-btn")].map(node => {
        const { x, y, width, height } = node.getBoundingClientRect();
        return { label: node.innerText, x: x + width / 2, y: y + height / 2 };
      });
      return { boxes: window.boxes, controls, buttons };
    }, selectors);
    for (const { label, x, y } of buttons) {
      assert.ok(boxes.some(b => x >= b.x && x < b.x + b.width && y >= b.y && y < b.y + b.height),
        `${label} at (${x}, ${y}) missed ${JSON.stringify(boxes)}`);
    }
    assert.equal(boxes.length, controls.length);
    controls.forEach((rect, i) => {
      const { x, y, width, height } = boxes[i];
      assert.ok([x, y, x + width, y + height].every((v, j) => Math.abs(v - rect[j]) <= 2),
        `${selectors[i]} expected ${rect}, got ${JSON.stringify(boxes[i])}`);
    });
  }
  await p.setViewportSize({ width: 1680, height: 415 });
  await paint(1, view(1).state);
  await check(".pip-mascot", ".pip-pill");
  const review = view(2, { mode: "review" }).state;
  await paint(2, review);
  await check(".pip-card", ".pip-mascot", ".pip-pill");
  const resting = await p.evaluate(() => window.boxes);
  // A resize during entry must not bake the spring's translation or scale into the shape.
  await p.emulateMedia({ reducedMotion: "no-preference" });
  await paint(3, review, true, true);
  const entering = await p.evaluate(() => {
    for (const selector of [".pip-pill", ".pip-card"]) {
      const animation = document.querySelector(selector).getAnimations().find(a => a.animationName === "pip-spring-up");
      animation.pause();
      animation.currentTime = 0;
    }
    window.dispatchEvent(new Event("resize"));
    return window.boxes;
  });
  assert.deepEqual(entering, resting);

  // Chromium 141 can retain a script-paused transform even after reduced motion is enabled.
  await p.evaluate(() => {
    for (const animation of document.getAnimations()) {
      if (animation.animationName === "pip-spring-up" && animation.playState === "paused") animation.cancel();
    }
  });

  // Clip the card above the viewport and drop hidden regions on each handoff.
  await p.emulateMedia({ reducedMotion: "reduce" });
  await p.setViewportSize({ width: 800, height: 195 });
  await paint(4, review, false);
  await check(".pip-watch", ".pip-card", ".pip-mascot", ".pip-pill");
  await paint(5, { watching: false, mode: "off" }, false);
  await check(".pip-watch");
  await paint(6, { watching: true, mode: "watching" });
  await check();
  assert.deepEqual(errors, []);
});

test("light overlay text is legible in desk and Chrome reviews and draft confirmation", async t => {
  const { p, paint, errors } = await renderer(t, "reduce");
  async function contrast(selector, pseudo) {
    const ratio = await p.locator(selector).evaluate((node, pseudo) => {
      function luminance(rgb) {
        const [r, g, b] = rgb.match(/\d+/g).map(n => n / 255)
          .map(c => c <= .04045 ? c / 12.92 : ((c + .055) / 1.055) ** 2.4);
        return .2126 * r + .7152 * g + .0722 * b;
      }
      const fg = luminance(getComputedStyle(node, pseudo).color);
      while (getComputedStyle(node).backgroundColor === "rgba(0, 0, 0, 0)") node = node.parentElement;
      const bg = luminance(getComputedStyle(node).backgroundColor);
      return (Math.max(fg, bg) + .05) / (Math.min(fg, bg) + .05);
    }, pseudo);
    assert.ok(ratio >= 4.5, `${selector} contrast was ${ratio.toFixed(2)}`);
  }
  for (const chrome of [false, true]) {
    const review = view(1, { mode: "review" }).state;
    if (chrome) delete review.proposal.evidence_quote;
    await paint(chrome ? 2 : 1, review, chrome);
    await contrast(".what .lbl + .main");
    await contrast(".what .main + .main");
    await contrast(".pip-card .src");
    if (!chrome) {
      await contrast(".pip-card blockquote");
      await contrast(".pip-hint");
      await contrast(".pip-watch", "::before");
    }
  }
  await paint(3, view(1, { mode: "confirm_send" }).state, false);
  await contrast("[data-action=keep_draft]");
  assert.deepEqual(errors, []);
});
