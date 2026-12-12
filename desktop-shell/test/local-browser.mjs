// Opt-in only. Exercise the served renderer and real worker in fresh headless
// Chrome profiles. Substitute only the Electron preload and native UI intents.
import { execFileSync } from "node:child_process";
import { test } from "node:test";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { connectBackend } from "../local-backend.mjs";
import { serve } from "../service.mjs";

async function openDesk(t, replay) {
  const service = await serve(await connectBackend(replay));
  t.after(() => service.close());
  const env = {};
  for (const name of ["SystemRoot", "TEMP", "TMP", "ProgramFiles", "ProgramFiles(x86)"]) {
    if (process.env[name]) env[name] = process.env[name];
  }
  const browser = await chromium.launch({ channel: "chrome", headless: true, env });
  t.after(() => browser.close());
  const page = await browser.newPage({ serviceWorkers: "block" });
  const errors = [], approvals = [], requests = [], undos = [];
  page.on("pageerror", error => errors.push(error.message));
  await page.route("**/*", route => {
    const request = route.request();
    const url = new URL(request.url());
    requests.push(url.pathname);
    if (url.origin !== service.origin) return route.abort();
    const headers = { ...request.headers(), "x-pip-session": service.keys.desk };
    if (url.pathname === "/api/v1/execute") approvals.push(request.postDataJSON());
    if (url.pathname === "/api/v1/undo") undos.push({ headers: {
      "x-pip-session": service.keys.desk, "x-pip-local": headers["x-pip-local"],
      "x-pip-revision": headers["x-pip-revision"], "content-type": "application/json", origin: service.origin,
    }, body: request.postData() });
    return route.continue({ headers });
  });
  await page.addInitScript(motion => {
    window.pipDesk = {
      preferences: async () => ({ setup: true, shortcuts: true, hover: false, motion }),
      paint: view => { window.view = view; },
      onAction: fn => { window.intent = fn; },
    };
  }, replay);
  const act = action => page.evaluate(name => { window.intent(name, window.view.revision); }, action);
  const mode = async (value, timeout = 10000) => {
    await page.waitForFunction(m => window.view?.state.mode === m || window.view?.state.mode === "error",
      value, { timeout });
    const state = await page.evaluate(() => window.view.state);
    assert.equal(state.mode, value, state.note || errors.join(", "));
    return state;
  };
  const invoice = page.locator("#queue button").filter({ hasText: "INV-204" });
  await page.goto(service.origin + "/desk.html");
  await mode("off");
  return { page, service, errors, requests, approvals, undos, act, invoice, mode };
}

test("offline replay · live Pip assets, simulation and Undo without the browser worker", { timeout: 60000 }, async t => {
  const { page, errors, requests, approvals, undos, act, invoice, mode } = await openDesk(t, true);
  assert.ok(await page.locator("#local-open").isHidden());
  assert.equal(await page.locator("[data-pip] .pip-inline .pip-mascot").count(), 4);
  await page.locator("#home [data-go=desk]").click();
  assert.match(await page.locator("#simulation-label").innerText(), /Offline replay/i);
  await act("toggleWatching");
  await invoice.click();
  await page.locator("#read").click();
  await mode("offer");
  await act("openDetails");
  await page.locator("#date").fill("2026-12-17");
  await act("accept");
  const done = await mode("done");
  assert.equal(done.simulated, true);
  assert.equal(done.receipt.mock_mode, true);
  assert.deepEqual(approvals.map(request => request.executor_mode), ["mock"]);
  assert.equal(await page.locator("#status").innerText(), "Status: Open");
  await act("undo");
  await mode("undone");
  assert.equal(undos.length, 1);
  assert.equal(await page.locator("#date").inputValue(), "");
  await page.locator("nav [data-go=history]").click();
  assert.deepEqual(await page.locator("#runs .row b").allTextContents(),
    ["INV-204 · Simulation undone", "INV-204 · Run simulated"]);
  assert.ok(!requests.some(path => /local-client|local-run|health/.test(path)));
  assert.deepEqual(errors, []);
});

test("local browser · edited INV-204, one verified receipt and one Undo", { timeout: 150000 }, async t => {
  const { page, service, errors, approvals, undos, act, invoice, mode } = await openDesk(t, false);
  async function open() {
    await page.locator("#local-open").click();
    await page.waitForFunction(() => document.body.dataset.page === "local" ||
      document.querySelector("#local-check").textContent.includes("unavailable"), null, { timeout: 24000 });
    assert.equal(await page.locator("body").getAttribute("data-page"), "local",
      await page.locator("#local-check").textContent());
    assert.equal((await mode("off")).watching, false);
    await act("toggleWatching");
    await invoice.click();
  }
  const values = () => page.evaluate(() => [document.querySelector("#status").textContent,
    document.querySelector("#date").value]);
  await page.locator("#home [data-go=desk]").click();
  await invoice.click();
  await page.locator("#follow summary").click();
  await page.locator("#date").fill("2026-12-19");
  await page.locator("#saveDate").click();
  const practice = await values();
  await page.locator("nav [data-go=home]").click();

  // An old overlay action cannot be used after closing or changing the desk.
  for (const reason of ["off", "waveOff", "switch", "leave"]) {
    await open();
    await page.locator("#read").click();
    const offer = await mode("offer");
    assert.match(offer.proposal.pill_text, /Local save/);
    const revision = await page.evaluate(() => window.view.revision);
    const cancelled = page.waitForResponse("**/api/v1/cancel");
    if (reason === "switch") await page.locator("#queue button").first().click();
    else if (reason === "leave") await page.locator("nav [data-go=home]").click();
    else await act(reason);
    assert.equal((await cancelled).status(), 200);
    await page.evaluate(old => { window.intent("accept", old); }, revision);
    if (reason !== "leave") await page.locator("nav [data-go=home]").click();
  }
  assert.equal(approvals.length, 0);
  await page.locator("nav [data-go=history]").click();
  await page.locator("#clear").click();
  await page.locator("nav [data-go=home]").click();
  await open();
  const before = await values();
  assert.deepEqual(before, ["Status: Open", ""]);
  await page.locator("#read").click();
  await mode("offer");
  await act("openDetails");
  const date = page.locator("#date");
  assert.equal(await date.inputValue(), "2026-12-14");
  await date.fill("");
  await act("accept");
  assert.match((await mode("offer")).proposal.pill_text, /Enter a date/);
  assert.equal(approvals.length, 0);
  const old = await page.evaluate(() => window.view.revision);
  await date.fill("2026-12-17");
  await page.evaluate(revision => { window.intent("accept", revision); }, old);
  assert.match((await mode("offer")).proposal.pill_text, /2026-12-17/);
  await page.evaluate(() => {
    const { revision } = window.view;
    window.intent("accept", revision);
    window.intent("accept", revision);
  });
  const done = await mode("done", 98000);
  assert.equal(done.simulated, false);
  assert.equal(done.receipt.mock_mode, false);
  assert.equal(done.receipt.execution_path, "browser_screen");
  assert.equal(done.receipt.undo_token, true);
  assert.equal(done.receipt.steps.at(-1).label, "Verified on screen");
  assert.equal(approvals.length, 1);
  assert.equal(approvals[0].edited_values["followup-date"], "2026-12-17");
  const after = await values();
  assert.deepEqual(after, ["Status: Follow-up on 2026-12-17", "2026-12-17"]);
  await act("undo");
  assert.equal((await mode("watching")).receipt, null);
  assert.deepEqual(await values(), before);
  assert.match(await page.locator("#notice").innerText(), /Undo verified/);
  await page.locator("#queue button").first().click();
  await invoice.click();
  assert.deepEqual(await values(), before, "the reopened invoice must reflect the restored record");
  assert.equal(undos.length, 1);
  const replay = await fetch(service.origin + "/api/v1/undo", { method: "POST", ...undos[0] });
  assert.equal(replay.status, 409);
  await page.locator('[data-go="history"]').first().click();
  const rows = await page.locator("#runs .row").allTextContents();
  assert.equal(rows.length, 2);
  assert.match(rows[1], /Local browser · Save verified.*2026-12-17/);
  assert.match(rows[0], /Local browser · Undo verified.*Restored Open/);
  await page.locator("nav [data-go=desk]").click();
  await invoice.click();
  assert.deepEqual(await values(), practice);
  assert.deepEqual(errors, []);
  const base = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8", windowsHide: true }).trim();
  t.diagnostic(`Base ${base} · browser_screen · INV-204 · Open (empty) → 2026-12-17 → Open (empty) · one save · Undo replay HTTP 409`);
});
