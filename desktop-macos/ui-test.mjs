// Optional headless renderer integration. Only a fresh Chromium headless shell,
// mocked native bridges, synthetic inputs and the staged authenticated service.
import assert from "node:assert/strict";
import { mkdirSync, existsSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { here } from "./stage.mjs";

const require = createRequire(import.meta.url);
const { chromium } = require(require.resolve("playwright-core", { paths: [join(here, "build/tools"), join(here, "../desktop-shell")] }));
const exe = process.env.PIP_HEADLESS_SHELL;
if (!exe || !existsSync(exe) || !/headless[_-]shell(.exe)?$/i.test(exe))
  throw Error("Set PIP_HEADLESS_SHELL to an installed chrome-headless-shell executable.");
const load = name => import(pathToFileURL(join(process.env.PIP_VERIFY_ROOT, name)));
const views = await load("desktop_macos/pages.cjs");
const { default: runtime } = await load("desktop_macos/runtime.cjs");
const { connectBackend } = await load("desktop-shell/backend.mjs");
const { serve } = await load("desktop-shell/service.mjs");
const command = runtime.command;
runtime.command = (...args) => {
  const [, argv, options] = command(...args);
  if (process.platform === "win32") options.env.SystemRoot = process.env.SystemRoot;
  return [process.env.PIP_VERIFY_PYTHON, argv, options];
};
const artifacts = join(here, "artifacts");
mkdirSync(artifacts, { recursive: true });
const snap = (page, name) => page.screenshot({ path: join(artifacts, name + ".png"), animations: "disabled" });
const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--disable-background-networking"] });
const errors = [], external = [];
try {
  const context = await browser.newContext({ viewport: { width: 1130, height: 840 }, serviceWorkers: "block" });
  context.setDefaultTimeout(7500);
  context.on("page", page => page.on("pageerror", err => errors.push(err.message)));
  const view = await context.newPage();
  const origin = "https://pip.invalid";
  await view.route("**/*", async route => {
    const req = route.request();
    if (!req.url().startsWith(origin + "/")) { external.push(req.url()); return route.abort(); }
    const result = views.resource(req.url().replace(origin, "pip://local"), req.method());
    return route.fulfill({ status: result.status, headers: Object.fromEntries(result.headers), body: await result.text() });
  });
  await view.addInitScript(() => {
    window.actions = [];
    window.pipMac = {
      status: async () => ({ phase: "off", selected: [], checked: true, accessibility: false, screen: false }),
      open: page => window.actions.push(["open", page]),
      watch: () => { throw Error("Real Watch must never be reached"); },
      onChange() {}, onExpand() {},
    };
  });
  for (const page of views.pages) {
    await view.goto(views.pageURL(page).replace("pip://local", origin));
    if (page === "onboarding") {
      await view.locator('[data-t="step-1"]').waitFor();
      assert.equal(await view.locator("#mac-state").innerText(), "Mac Watch off");
      assert.match(await view.locator("#mac-permissions").innerText(), /Accessibility off.*Screen Recording off/);
      assert.match(await view.locator('[data-t="scope-count"]').innerText(), /demo apps selected/);
      assert.equal(await view.locator('[data-t="watch-switch"]').getAttribute("aria-checked"), "false");
      await snap(view, "onboarding");
      await view.locator("#mac-panel summary").click();
      assert.equal(await view.locator("#mac-panel input:checked").count(), 0);
      assert.equal(await view.locator("#mac-start").isDisabled(), true);
      await snap(view, "permissions");
      await view.locator("#mac-panel summary").click();
      await view.locator('[data-t="watch-switch"]').click();
      assert.deepEqual(await view.evaluate(() => window.actions), []);
      await view.locator('[data-t="step-3"]').click();
      await view.locator('[data-t="finish"]').click();
      assert.deepEqual(await view.evaluate(() => window.actions), [["open", "practice"]]);
    } else {
      await view.locator(page === "insights" ? '[data-source="mock"]' : '[data-t="api-badge"]').first().waitFor();
      await snap(view, page);
      if (page === "insights") {
        const note = await view.locator(".done-note").boundingBox();
        const bar = await view.locator(".ins-bar .pip-pill").boundingBox();
        assert.ok(note.y + note.height < bar.y);
        await view.locator('[data-act="undo-done"]').click();
        await view.getByRole("tab", { name: "Routines" }).click();
        await view.locator('[data-t="routine-card"]').first().waitFor();
      } else {
        const download = view.waitForEvent("download");
        await view.locator('[data-act="download"]').click();
        const draft = await download;
        assert.match(draft.suggestedFilename(), /^[\w-]+\.json$/);
        await draft.delete();
      }
      await view.locator('[data-view="practice"]').click();
      assert.deepEqual(await view.evaluate(() => window.actions), [["open", "practice"]]);
    }
  }
  await view.close();

  const api = await serve(await connectBackend(false));
  const requests = [];
  try {
    const desk = await context.newPage(), overlay = await context.newPage();
    await overlay.setViewportSize({ width: 1130, height: 415 });
    for (const [page, role] of [[desk, "desk"], [overlay, "overlay"]]) {
      await page.route("**/*", async route => {
        const req = route.request();
        if (!req.url().startsWith(api.origin + "/")) { external.push(req.url()); return route.abort(); }
        if (req.method() === "POST") requests.push([new URL(req.url()).pathname, req.postDataJSON()]);
        await route.continue({ headers: { ...req.headers(), "X-Pip-Session": api.keys[role] } });
      });
    }
    await overlay.exposeFunction("act", (action, rev) => desk.evaluate(([a, r]) => window.receive(a, r), [action, rev]));
    await desk.exposeFunction("paint", data => overlay.evaluate(v => window.receive(v), { ...data, chrome: false }));
    await overlay.addInitScript(() => {
      window.pipOverlay = { mac: true, action: window.act, onPaint: fn => { window.receive = fn; }, hover() {}, painted() {} };
    });
    await desk.addInitScript(() => {
      window.pipDesk = {
        mac: true, onAction: fn => { window.receive = fn; },
        preferences: async () => ({ setup: false, motion: true, hover: false, shortcuts: true }),
        save: async () => {}, paint: window.paint,
      };
    });
    await overlay.goto(api.origin + "/overlay.html");
    await desk.goto(api.origin + "/desk.html");
    const mode = name => overlay.locator('.pip-dock[data-mode="' + name + '"]').waitFor({ state: "attached" });
    const read = async id => {
      await desk.locator("#queue button").filter({ hasText: id }).click();
      await desk.locator("#read").click();
    };
    await desk.locator("#welcome").waitFor();
    await desk.evaluate(() => document.querySelector("nav [data-go=guide]").click());
    await desk.locator("#coach").waitFor();
    await mode("off");
    await snap(desk, "tutorial");
    assert.equal(requests.length, 0);
    await overlay.locator(".pip-watch").click();
    await mode("watching");
    await read("INV-204");
    await mode("offer");
    assert.equal(await overlay.locator(".pip-pill:visible").count(), 1);
    await overlay.locator(".pip-mascot").click();
    await desk.locator("#date.pip-ghost-active").waitFor();
    assert.equal(await desk.locator("#date").inputValue(), "2026-12-14");
    await desk.locator("#date").fill("2026-12-17");
    await overlay.getByText(/Follow-up date: 2026-12-17/i).waitFor();
    assert.doesNotMatch(await overlay.locator(".pip-card").innerText(), /Mon 14 Dec/);
    assert.doesNotMatch(await overlay.locator(".pip-text").innerText(), /Mon 14 Dec/);
    await snap(overlay, "edited-pill");
    await overlay.locator('[data-action="accept"]').click();
    await mode("done");
    assert.equal(await overlay.locator(".pip-badge").innerText(), "Simulated");
    assert.match(await overlay.locator(".pip-pill").innerText(), /2026-12-17/);
    await snap(overlay, "receipt");
    await overlay.locator('[data-action="undo"]').click();
    await mode("undone");
    assert.equal(await desk.locator("#date").inputValue(), "");
    await mode("watching");  // Let the transient Undo receipt and typing guard expire.
    await read("INV-118");
    await mode("offer");
    await overlay.locator('[data-action="accept"]').click();
    await mode("confirm_send");
    assert.equal(await overlay.locator('[data-action="confirm_send"]').count(), 0);
    await overlay.locator('[data-action="keep_draft"]').click();
    await mode("done");
    assert.deepEqual(requests.map(([path]) => path.split("/").at(-1)),
      ["notice", "execute", "undo", "notice", "execute", "confirm-send"]);
    assert.equal(requests[1][1].edited_values["followup-date"], "2026-12-17");
    assert.equal(requests.at(-1)[1].confirmed, false);
    assert.deepEqual(external, []);
    assert.deepEqual(errors, []);
    console.log("Headless UI passed: three mock views, privacy, tutorial, one edited approval, Undo, Keep draft, no external requests.");
  } finally { api.close(); }
} finally {
  await browser.close();
  if (errors.length) console.error(errors);
}
