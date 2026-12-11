// The website's live Pip must stay the real thing: its engine copy is identical to desktop/pip-ui.mjs, the springs settle and the CSS has the live-mode rules.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { SPRING, springParams, createSpring, stepSpring, createMotionEngine } from "../motion.mjs";

const read = (rel) => readFileSync(new URL(rel, import.meta.url), "utf8");
const MARK = "/* ---------------------------------------------------------------------------------------------\n * Spring physics";

test("website/motion.mjs is a byte-for-byte copy of the engine in desktop/pip-ui.mjs", () => {
  const ui = read("../../desktop/pip-ui.mjs");
  const copy = read("../motion.mjs");
  assert.ok(ui.includes(MARK) && copy.includes(MARK));
  assert.equal(copy.slice(copy.indexOf(MARK)), ui.slice(ui.indexOf(MARK)), "run the sync: re-copy the engine section from desktop/pip-ui.mjs");
});

test("springs follow the WWDC23 duration/bounce model and settle on their target", () => {
  const { stiffness, damping } = springParams(0.5, 0);
  assert.ok(Math.abs(stiffness - (2 * Math.PI / 0.5) ** 2) < 1e-9);
  assert.ok(Math.abs(damping - 4 * Math.PI / 0.5) < 1e-9);
  const sp = createSpring(SPRING.bouncy); sp.target = 10;
  for (let i = 0; i < 600; i++) stepSpring(sp, 1 / 60);
  assert.ok(Math.abs(sp.x - 10) < 0.01 && Math.abs(sp.v) < 0.05);
  assert.equal(typeof createMotionEngine, "function");
});

test("site wires the live engine: hero, tutorial dock and a site dock; CSS has live mode; served files are allow-listed", () => {
  const app = read("../app.mjs"), css = read("../mascot.css") + read("../styles.css"), serve = read("../serve.mjs");
  assert.equal((app.match(/attachLive\(/g) || []).length >= 3, true, "hero + tutorial + site dock");
  assert.match(app, /live\.watch\(on\)|T\.live\.watch\(/);
  assert.match(css, /\.pip-stage\.pip-live \.pip-mascot/);
  assert.match(css, /\.site-dock/);
  assert.match(serve, /"\/motion\.mjs"/);
  assert.equal(/innerHTML|insertAdjacentHTML/.test(app + read("../mascot.mjs") + read("../motion.mjs")), false);
});
