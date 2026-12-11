import assert from "node:assert/strict";
import { chromium } from "playwright";
import { mkdirSync } from "node:fs";
import { MIN_IDLE_MS } from "../browser/notice.js";
import { serve } from "./serve.mjs";

mkdirSync("screenshots", {recursive:true});
const errors = [], requests = [];
const {url, stop} = await serve();
let browser;
try {
  browser = await chromium.launch({headless:true});
  for (const [label, width, height] of [["desktop",1440,900], ["phone",390,844]]) {
    const mobile = width < 600;
    const context = await browser.newContext({
      viewport:{width,height}, isMobile:mobile, hasTouch:mobile, locale:"en-GB",
      timezoneId:"Europe/Berlin", serviceWorkers:"block", reducedMotion:"reduce",
    });
    const page = await context.newPage();
    page.setDefaultTimeout(4000);
    page.on("pageerror", e => errors.push(e.message));
    page.on("console", m => { if (["error","warning"].includes(m.type())) errors.push(m.text()); });
    page.on("websocket", s => errors.push(s.url()));
    await context.route("**/*", route => {
      const req = route.request();
      requests.push(req.url());
      if (req.url() === url && req.isNavigationRequest() && req.method() === "GET") return route.continue();
      errors.push(req.url());
      return route.abort();
    });
    const $ = sel => page.locator(sel);
    const click = sel => mobile ? $(sel).tap() : $(sel).click();
    const text = sel => $(sel).textContent();
    const input = sel => $(sel).inputValue();
    const visible = sel => $(sel).waitFor({state:"visible"});
    const quiet = async () => assert.equal(await $(".pip-dock").isVisible(), false);
    async function shot(name) {
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "Horizontal scroll on " + name);
      await page.screenshot({path:"screenshots/" + label + "-" + name + ".png"});
    }
    await page.goto(url);
    assert.deepEqual(errors, []);
    assert.equal(await $("html").getAttribute("data-pip-surface"), "demo-site");
    await shot("01-start");
    assert.equal(await $("#watch").getAttribute("aria-checked"), "false");
    await click("#guide");
    assert.match(await text("#tip"), /Turn on Watch/);
    await click("#guide");
    await click("#watch");
    assert.equal(await $("#watch").getAttribute("aria-label"), "Turn off Watch");
    await click("#read");
    await quiet();
    await visible("#offer");
    assert.equal(await text(".pip-badge"), "Simulated");
    assert.equal(await input("#date"), "");
    await shot("02-offer");
    await click("#offer");
    assert.equal(await input("#date"), "2026-12-14");
    assert.equal(await text("#msg.cited"), "Thanks for checking. We will pay this Friday, 11 December.");
    await shot("03-review");
    await $("#date").fill("2026-12-16");
    assert.equal(await $(".pip-ghost-active").count(), 0);
    assert.equal(await text("#ghostLabel"), "Your edit");
    await click("#save");
    await visible("#progress");
    await visible("#undo:enabled");
    assert.match(await text("#proof"), /Verified/);
    assert.match(await text("#savedValue"), /2026-12-16/);
    const first = await text("#receiptId");
    await shot("04-receipt");
    await click("#next");
    await click("#read");
    await visible("#offer");
    await click("#offer");
    assert.equal(await text("#msg.cited"), "We are looking into this and expect to pay soon.");
    assert.match(await input("#body"), /Alder Studio/);
    await shot("05-draft");
    const edit = "Hi Alder Studio,\nCan you confirm the payment date for INV-118?\nThanks!";
    await $("#body").fill(edit);
    await click("#save");
    await visible("#keep:enabled");
    assert.match(await text("#outcome"), /Review required/);
    assert.equal(await page.getByRole("button", {name:/send/i}).count(), 0);
    assert.equal(await text("#savedValue"), edit);
    await shot("06-confirm");
    await click("#keep");
    assert.equal(await text("#outcome"), "Draft kept · Nothing sent");
    assert.equal(await text("#savedValue"), edit);
    await click('[data-id="INV-204"]');
    assert.equal(await text("#receiptId"), first);
    assert.match(await text("#savedValue"), /2026-12-16/);
    await click("#undo");
    assert.equal(await input("#date"), "");
    assert.equal(await text("#status"), "Overdue");
    assert.equal(await $("#result").isVisible(), false);
    await click('[data-id="INV-118"]');
    assert.equal(await text("#savedValue"), edit);
    await click("#undo");
    assert.equal(await input("#body"), "");
    assert.equal(await text("#status"), "Overdue");
    console.log(label, "offers, quoted evidence, ghost fields, edited receipts, draft only, case isolation & Undo passed");

    // Stop wall time for race tests. Exercise real controls and the bundled detector.
    await page.clock.install({time:new Date("2026-12-07T10:00:00Z")});
    await page.clock.pauseAt(new Date("2026-12-07T10:00:05Z"));
    const advance = ms => page.clock.runFor(ms);
    const fern = '[data-id="INV-204"]', alder = '[data-id="INV-118"]';
    await click("#reset");
    await click("#read");
    await advance(2000);
    await quiet();
    await click("#watch");
    await advance(MIN_IDLE_MS - 1);
    await quiet();
    await advance(30);
    await click(alder); // after recall starts but before delivery
    await advance(1100);
    await quiet();
    assert.equal(await text("#number"), "INV-118");
    await click("#read");
    await advance(MIN_IDLE_MS + 20);
    await page.keyboard.press("Escape");
    await advance(1000);
    await quiet();
    await click(fern);
    await click(alder);
    await click("#read");
    await advance(1500);
    await quiet();
    assert.match(await text("#notice"), /muted/);
    await click(fern);
    await click("#read");
    await advance(1000);
    await visible("#offer");
    await click("#wave");
    await quiet();
    await click("#reset");
    await click("#guide");
    await click("#watch");
    assert.match(await text("#tip"), /Read the latest reply/);
    await click(alder);
    await click("#read");
    await advance(670);
    await click('[data-field="body"]');
    await click("#body");
    const previous = "I started this myself";
    await page.keyboard.type(previous);
    await page.keyboard.press("Enter");
    await page.keyboard.press("Backspace");
    await advance(2600);
    await quiet();
    assert.equal(await input("#body"), previous);
    assert.equal(await $("#result").isVisible(), false);
    await click("#heading");
    await advance(2100);
    await visible("#offer");
    await click("#offer");
    assert.match(await text("#tip"), /Edit/);
    assert.equal(await input("#body"), previous);
    assert.equal(await $(".pip-ghost-active").count(), 0);
    await $("#body").fill("    ");
    assert(await $("#save").isDisabled());
    await $("#body").fill("Edited <em>draft</em> & details");
    await click("#save");
    await page.evaluate(() => document.getElementById("action").requestSubmit());
    await advance(1600);
    assert.match(await text("#tip"), /Review the draft/);
    assert.equal(await text("#savedValue"), "Edited <em>draft</em> & details");
    assert.equal(await $("#savedValue em").count(), 0);
    const receipt = await text("#receiptId");
    await page.keyboard.press("Alt+ArrowRight");
    await page.keyboard.press("Enter");
    assert(await $("#keep").isVisible());
    await click("#keep");
    assert.equal(await text("#receiptId"), receipt);
    await click("#undo");
    assert.equal(await input("#body"), previous);
    await click("#reset");
    await click("#watch");
    await click("#read");
    await advance(1000);
    await click("#date");
    await quiet();
    await $("#date").fill("2026-12-17");
    await page.keyboard.press("Enter");
    await advance(2000);
    await quiet();
    assert.equal(await $("#result").isVisible(), false);
    await click("#heading");
    await advance(2200);
    await page.keyboard.press("Alt+ArrowUp");
    assert.equal(await input("#date"), "2026-12-17");
    await $("#date").fill("2026-12-18");
    await click("#dismiss");
    assert.equal(await input("#date"), "2026-12-18");
    await advance(2200);
    await quiet();
    console.log(label, "Watch off, idle, stale notices, per-case dismissal, manual typing, guide, edit preservation passed");

    for (const action of ["switch", "pause", "reset", "mismatch"]) {
      await click("#reset");
      await click("#watch");
      await click("#read");
      await advance(1000);
      await click("#offer");
      await click("#save");
      await advance(action === "pause" ? 300 : 900);
      if (action === "switch") await click(alder);
      if (action === "pause") await click("#watch");
      if (action === "reset") await click("#reset");
      if (action === "mismatch") {
        assert.match(await text("#proof"), /Checking/);
        await $("#savedValue").evaluate(el => {el.textContent = "Different value";});
      }
      await advance(2000);
      if (action === "switch") await click(fern);
      if (action === "mismatch") assert.match(await text("#notice"), /Couldn’t verify/);
      await quiet();
      assert.equal(await input("#date"), "");
      assert.equal(await text("#status"), "Overdue");
      assert.equal(await $("#result").isVisible(), false);
    }
    console.log(label, "interrupted saves, reset and failed readback passed");
    await click("#reset");
    await click("#watch");
    await click("#read");
    await advance(1000);
    await visible("#offer");
    await page.evaluate(() => document.documentElement.dataset.pipSurface = "extension");
    assert.equal(await $(".pip-dock").count(), 0);
    assert(await $("#watch").isDisabled());
    assert(await $("#save").isDisabled());
    await page.reload();
    await click("#watch");
    await click("#read");
    await page.evaluate(() => {
      const owner = document.createElement("div");
      owner.id = "pill";
      owner.innerHTML = '<canvas id="peek"></canvas><button id="offer">Practice desk</button>';
      document.body.append(owner);
    });
    assert.equal(await $(".pip-dock").count(), 0);
    assert.equal(await text("#pill #offer"), "Practice desk");
    assert(await $("#pill #offer").isEnabled());
    assert(await $("#watch").isDisabled());
    // Simulate an existing team mount before the packaged script runs.
    await context.addInitScript(() => {
      const observer = new MutationObserver(() => {
        if (!document.documentElement) return;
        observer.disconnect();
        const owner = document.createElement("div");
        owner.dataset.pipUi = "1";
        document.documentElement.append(owner);
      });
      observer.observe(document, {childList:true});
    });
    await page.reload();
    assert.equal(await $("[data-pip-ui]").count(), 1);
    assert.equal(await $(".pip-dock").count(), 0);
    assert(await $("#watch").isDisabled());
    console.log(label, "existing UI and late owner handoff passed");
    await context.close();
  }
  // The actual artifact must also run directly from disk, including at a nested path.
  const file = new URL("./dist/index.html", import.meta.url).href;
  const page = await browser.newPage({viewport:{width:1280,height:720}});
  page.on("pageerror", e => errors.push(e.message));
  page.on("console", m => { if (["error","warning"].includes(m.type())) errors.push(m.text()); });
  page.on("request", req => { if (req.url() !== file) errors.push(req.url()); });
  await page.context().setOffline(true);
  await page.goto(file);
  page.setDefaultTimeout(4000);
  await page.click("#watch");
  await page.click("#read");
  await page.waitForSelector("#offer");
  for (const [width, height] of [[1280,720],[820,740],[600,900],[375,667],[320,568]]) {
    await page.setViewportSize({width,height});
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth &&
      document.querySelector(".pip-pill").getBoundingClientRect().bottom <= innerHeight &&
      [...document.querySelectorAll(".pip-pill, #watch, #read, #save")].every(el => {
        const box = el.getBoundingClientRect();
        return box.left >= 0 && box.right <= innerWidth;
      })), "Overflow at " + width);
  }
  await page.click("#offer");
  await page.click("#save");
  await page.waitForSelector("#undo:enabled");
  assert.match(await page.textContent("#savedValue"), /2026-12-14/);
  await page.click("#undo");
  console.log("Offline file entry, five additional widths and default save passed");
  assert.deepEqual(errors, []);
  console.log("Requests",requests.length,"· local document only · no page or console errors");
} finally {
  await browser?.close();
  stop();
}
