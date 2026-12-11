// Navigation routes, page structure and keyboard accessibility of the static HTML.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { resolveRoute, ROUTES, hrefFor } from "../router.mjs";
import { isAllowedHref } from "../downloads.mjs";
import { startServer, PUBLIC } from "../serve.mjs";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const app = readFileSync(new URL("../app.mjs", import.meta.url), "utf8");
const css = readFileSync(new URL("../styles.css", import.meta.url), "utf8") + readFileSync(new URL("../mascot.css", import.meta.url), "utf8");

test("hash routes resolve, unknown routes fall back home", () => {
  assert.deepEqual(ROUTES, ["home", "tutorial", "docs", "downloads"]);
  assert.deepEqual(resolveRoute(""), { view: "home", sub: null });
  assert.deepEqual(resolveRoute("#/"), { view: "home", sub: null });
  assert.deepEqual(resolveRoute("#/tutorial"), { view: "tutorial", sub: null });
  assert.deepEqual(resolveRoute("#/docs/privacy"), { view: "docs", sub: "privacy" });
  assert.deepEqual(resolveRoute("#/downloads"), { view: "downloads", sub: null });
  assert.deepEqual(resolveRoute("#/nope"), { view: "home", sub: null });
  assert.equal(hrefFor("docs", "shortcuts"), "#/docs/shortcuts");
});

test("homepage: headline, four routes and a view per route", () => {
  assert.match(html, /<h1 id="home-title"[^>]*>A little help with your next step<\/h1>/);
  for (const r of ROUTES) {
    assert.match(html, new RegExp('data-view="' + r + '"'), r + " view");
    assert.match(html, new RegExp('<a href="' + hrefFor(r) + '" data-route-link="' + r + '"'), r + " nav link");
  }
  for (const cta of ["demo", "tutorial", "docs", "downloads"]) assert.match(html, new RegExp('data-route-card="' + cta + '"'));
  assert.match(html, /href="https:\/\/pip-desk\.pages\.dev\/" data-cta="demo"/);
});

test("every link points to an allowed destination; new tabs use rel=noopener", () => {
  const hrefs = [...html.matchAll(/href="([^"]+)"/g)].map((m) => m[1]).filter((h) => !h.endsWith(".css") && h !== "data:,");
  for (const h of hrefs) assert.ok(isAllowedHref(h), h);
  for (const m of html.matchAll(/<a [^>]*target="_blank"[^>]*>/g)) assert.match(m[0], /rel="noopener"/);
});

test("keyboard and screen-reader basics", () => {
  assert.match(html, /<html lang="en">/);
  assert.match(html, /<a class="skip" href="#main">/);
  assert.match(html, /<main id="main" tabindex="-1">/);
  assert.match(html, /<nav aria-label="Main">/);
  assert.equal(/tabindex="[1-9]/.test(html + app), false, "no positive tabindex");
  for (const m of html.matchAll(/<button[^>]*>/g)) assert.match(m[0], /type="button"/);
  for (const m of html.matchAll(/<svg[^>]*>/g)) assert.match(m[0], /aria-hidden="true"/);
  for (const r of ROUTES) assert.match(html, new RegExp('<h1 id="' + r + '-title" tabindex="-1"'));
  assert.match(html, /<label for="doc-search">/);
  assert.match(app, /role: "switch"/);
  assert.match(app, /"aria-checked"/);
  assert.match(css, /:focus-visible/);
  assert.match(css, /prefers-reduced-motion/);
});

test("strictly one Pip pill, no external requests, no innerHTML", () => {
  assert.equal((app.match(/"data-pip-pill"/g) || []).length, 1);
  assert.equal(/data-pip-pill/.test(html), false);
  assert.equal(/innerHTML|insertAdjacentHTML|eval\(|fetch\(|XMLHttpRequest|WebSocket/.test(app), false);
  assert.match(html, /connect-src 'none'/);
  assert.equal(/<(script|link)[^>]+(src|href)="https?:/.test(html), false);
});

test("palette is the warm five-colour set (no teal)", () => {
  for (const hex of ["#f4d36b", "#b08734", "#6b4e08", "#f5efa6", "#3b2d03"]) assert.ok(css.toLowerCase().includes(hex), hex);
  for (const [, hex] of css.matchAll(/#([0-9a-f]{6})\b/gi)) {
    const [r, g, b] = [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
    const max = Math.max(r, g, b), min = Math.min(r, g, b);
    if (max - min < 0.08) continue;
    let hue = max === r ? ((g - b) / (max - min)) % 6 : max === g ? (b - r) / (max - min) + 2 : (r - g) / (max - min) + 4;
    hue = (hue * 60 + 360) % 360;
    assert.ok(hue < 150 || hue > 210, "teal-ish colour #" + hex);
  }
});

test("loopback server serves only the site files", async () => {
  const server = await startServer(0);
  const base = "http://127.0.0.1:" + server.address().port;
  try {
    const home = await fetch(base + "/");
    assert.equal(home.status, 200);
    assert.match(await home.text(), /A little help with your next step/);
    for (const p of PUBLIC) assert.equal((await fetch(base + p)).status, 200, p);
    const module = await fetch(base + "/app.mjs?v=1", { method: "HEAD" });
    assert.equal(module.status, 200);
    assert.match(module.headers.get("content-type"), /javascript/);
    assert.equal(await module.text(), "");
    assert.equal((await fetch(base + "/bad%")).status, 400);
    assert.equal((await fetch(base + "/", { method: "POST" })).status, 405);
    assert.equal((await fetch(base + "/package.json")).status, 404);
    assert.equal((await fetch(base + "/../desktop/pip.css")).status, 404);
  } finally { server.close(); }
});
