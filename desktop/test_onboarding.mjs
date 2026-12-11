// Tests for the Pip first-run onboarding + Judge Demo Control Deck. Run: node --test desktop/test_onboarding.mjs
// Pure controller logic (scripted Pip), the safe-DOM renderer (tiny fake DOM, no browser) and static guards
// (zero teal/blue/cyan/green, zero innerHTML, no browser popups).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

import {
  APPS, DEFAULT_APPS, SCENARIOS, TRY_SCENARIO, PRIVACY_LINE, LINKS, STEPS, EMAIL_SNIPPET, scenarioById, scopeLabel,
  createPipDemo, standbyView, deckStatus, createOnboardingApp,
} from "./onboarding.mjs";
import { pillView, notesView, cardView, MODES } from "./pill-state.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SRC = readFileSync(path.join(HERE, "onboarding.mjs"), "utf8");
const CSS = readFileSync(path.join(HERE, "onboarding.css"), "utf8");
const HTML = readFileSync(path.join(HERE, "onboarding.html"), "utf8");

// ------------------------------------------------------------------ helpers
function clock() {
  let t = 0, id = 0;
  const q = new Map();
  return {
    schedule(fn, ms) { const k = ++id; q.set(k, { at: t + ms, fn }); return k; },
    cancel(k) { q.delete(k); },
    advance(ms) {
      const end = t + ms;
      for (;;) {
        let best = null;
        for (const [k, v] of q) if (v.at <= end && (!best || v.at < best[1].at)) best = [k, v];
        if (!best) break;
        q.delete(best[0]); t = best[1].at; best[1].fn();
      }
      t = end;
    },
    pending: () => q.size,
    now: () => t,
  };
}
function ctl(opts = {}) {
  const c = clock();
  const pip = createPipDemo({ schedule: c.schedule, cancel: c.cancel, now: c.now, ...opts });
  return { c, pip, st: () => pip.getState(), view: () => pillView(pip.getState()), notes: () => notesView(pip.getState()) };
}
const key = (k, o = {}) => ({ key: k, altKey: false, shiftKey: false, ctrlKey: false, metaKey: false, target: null, preventDefault() { this.prevented = true; }, ...o });
const OPT_RIGHT = () => key("ArrowRight", { altKey: true });
/** Run a scenario on a controller and let Pip react. */
function play(h, id) { h.pip.runScenario(scenarioById(id)); h.c.advance(1000); }
const HUE_BAD = (hex) => {
  const n = hex.replace("#", ""); const f = n.length === 3 ? n.split("").map((x) => x + x).join("") : n;
  const [r, g, b] = [0, 2, 4].map((i) => parseInt(f.slice(i, i + 2), 16) / 255);
  return rgbBad(r, g, b);
};
function rgbBad(r, g, b) {
  const mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn;
  if (d < 0.06) return false; // neutral
  let hue = mx === r ? ((g - b) / d) % 6 : mx === g ? (b - r) / d + 2 : (r - g) / d + 4;
  hue = (hue * 60 + 360) % 360;
  return hue > 75 && hue < 300; // yellow-green … green … cyan … blue … purple
}

// ------------------------------------------------------------------ fake DOM
class FText { constructor(t) { this.data = String(t); this.nodeType = 3; this.parent = null; } get textContent() { return this.data; } }
class FEl {
  constructor(tag, doc) { this.tag = tag.toLowerCase(); this.doc = doc; this.attrs = new Map(); this.children = []; this.listeners = {}; this.parent = null; this.nodeType = 1; }
  set className(v) { this.attrs.set("class", String(v)); } get className() { return this.attrs.get("class") || ""; }
  setAttribute(k, v) { this.attrs.set(k, String(v)); } getAttribute(k) { return this.attrs.has(k) ? this.attrs.get(k) : null; }
  append(...kids) { for (const k of kids) { const n = typeof k === "string" ? new FText(k) : k; n.parent = this; this.children.push(n); } }
  replaceChildren(...kids) { this.children = []; this.append(...kids); }
  get textContent() { return this.children.map((c) => c.textContent).join(""); }
  addEventListener(t, fn) { (this.listeners[t] ||= []).push(fn); }
  click() { if (this.attrs.has("disabled")) return; for (const fn of this.listeners.click || []) fn({ type: "click", target: this, preventDefault() {} }); }
  focus() { this.doc.activeElement = this; }
  get hidden() { return this.attrs.has("hidden"); }
  all() { const out = []; for (const c of this.children) if (c.nodeType === 1) out.push(c, ...c.all()); return out; }
  matches(compound) {
    const m = compound.match(/^([a-z0-9]*)((?:\.[\w-]+|\[[\w-]+(?:=(?:"[^"]*"|[^\]]*))?\])*)$/i);
    if (!m) throw new Error("bad selector " + compound);
    if (m[1] && m[1].toLowerCase() !== this.tag) return false;
    for (const part of m[2].match(/\.[\w-]+|\[[^\]]+\]/g) || []) {
      if (part[0] === ".") { if (!this.className.split(/\s+/).includes(part.slice(1))) return false; }
      else {
        const [k, ...rest] = part.slice(1, -1).split("=");
        const want = rest.length ? rest.join("=").replace(/^"|"$/g, "") : null;
        if (!this.attrs.has(k)) return false;
        if (want !== null && this.attrs.get(k) !== want) return false;
      }
    }
    return true;
  }
  querySelectorAll(sel) { return this.all().filter((el) => el.matches(sel.trim())); }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
}
class FDoc { constructor() { this.activeElement = null; } createElement(t) { return new FEl(t, this); } }

function setup({ initial = {}, apps } = {}) {
  const h = ctl(apps ? { apps } : {});
  const doc = new FDoc();
  const root = doc.createElement("div");
  const app = createOnboardingApp({ doc, root, controller: h.pip, schedule: h.c.schedule, cancel: h.c.cancel, initial, noticeMs: 2500 });
  app.init();
  const $ = (s) => root.querySelector(s);
  const $$ = (s) => root.querySelectorAll(s);
  const click = (s, i = 0) => { const el = $$(s)[i]; assert.ok(el, "nothing matches " + s); el.click(); };
  const text = (s) => { const el = $(s); assert.ok(el, "nothing matches " + s); return el.textContent; };
  return { ...h, doc, root, app, $, $$, click, text };
}

// ------------------------------------------------------------------ data + copy
test("five app cards, three on by default, with the requested names", () => {
  assert.deepEqual(APPS.map((a) => a.name), ["Mail / Outlook", "Chrome / Browser", "Excel / Numbers", "Slack / Teams", "Invoice Desk"]);
  assert.deepEqual([...DEFAULT_APPS], ["mail", "browser", "invoice"]);
  assert.equal(scopeLabel(3), "Watching 3 apps · 100% local");
  assert.equal(scopeLabel(1), "Watching 1 app · 100% local");
});

test("privacy guarantee wording is explicit", () => {
  assert.equal(PRIVACY_LINE, "Password fields & private windows are always skipped · nothing leaves your machine without approval");
});

test("four scenarios carry the exact stage copy, cases and cues", () => {
  assert.deepEqual(SCENARIOS.map((s) => s.case_id), ["INV-204", "INV-209", "INV-301", "P-104"]);
  assert.equal(SCENARIOS[0].proposal.pill_text, "Follow up Mon 14 Dec?");
  assert.equal(SCENARIOS[1].quietNote, "held back: says already paid");
  assert.match(SCENARIOS[1].desk.body, /We already paid this on Tuesday/);
  assert.deepEqual(SCENARIOS[2].desk.alternatives, ["Draft polite reminder?", "Wait until Friday", "Skip"]);
  assert.equal(SCENARIOS[3].proposal.receipt_text, "routed P-104 to Finance");
  for (const s of SCENARIOS) { assert.ok(s.cue.length > 10); assert.ok(s.expect.length > 10); }
  assert.equal(EMAIL_SNIPPET.body, "Hi team, we'll wire INV-204 next Monday — Sarah");
  assert.equal(STEPS.length, 3);
});

// ------------------------------------------------------------------ controller: watch + scope
test("Watch starts OFF, flips ON with a Salto count, and OFF clears everything", () => {
  const h = ctl();
  assert.equal(h.st().watching, false);
  assert.equal(h.st().mode, MODES.OFF);
  assert.equal(h.view().mascot, "sleeping");
  h.pip.toggleWatching();
  assert.equal(h.st().watching, true);
  assert.equal(h.st().mode, MODES.WATCHING);
  assert.equal(h.st().saltos, 1);
  play(h, "quiet");
  h.pip.toggleWatching();
  assert.equal(h.st().mode, MODES.OFF);
  assert.equal(h.st().notes.length, 0);
  assert.equal(h.view().mascot, "sleeping");
});

test("setApps keeps only known apps, in catalogue order", () => {
  const h = ctl();
  h.pip.setApps(["slack-nope", "chat", "mail"]);
  assert.deepEqual(h.st().apps, ["mail", "chat"]);
  h.pip.setApps([]);
  assert.deepEqual(h.st().apps, []);
});

test("an offer while Watch is OFF is refused (Pip never acts unwatched)", () => {
  const h = ctl();
  assert.deepEqual(h.pip.offer(SCENARIOS[0].proposal), { silent: "watch_off" });
  assert.equal(h.st().mode, MODES.OFF);
});

test("standby pill: resting when OFF, app count + ⌥→ ready when ON, hidden while an offer shows", () => {
  const h = ctl();
  assert.deepEqual(standbyView(h.st()), { visible: true, text: "Pip is resting", hint: "Watch OFF", badge: "Simulated" });
  h.pip.toggleWatching();
  assert.equal(standbyView(h.st()).text, "Watching 3 apps");
  assert.equal(standbyView(h.st()).hint, "⌥→ ready");
  play(h, "followup");
  assert.equal(standbyView(h.st()).visible, false);
});

// ------------------------------------------------------------------ controller: ⌥→ approve + Undo
test("scenario 1 offers “Follow up Mon 14 Dec?” with the ⌥→ hint and the peeking mascot", () => {
  const h = ctl();
  play(h, "followup"); // wakes Pip first
  assert.equal(h.st().watching, true);
  assert.equal(h.st().mode, MODES.OFFER);
  const v = h.view();
  assert.equal(v.text, "Follow up Mon 14 Dec?");
  assert.equal(v.hint, "⌥→");
  assert.equal(v.mascot, "peek");
  assert.equal(v.badge, "Simulated");
  assert.deepEqual(v.buttons.map((b) => b.id), ["accept", "wave_off"]);
});

test("Alt+ArrowRight approves: Done note with Undo, and the Jump-Flip Salto fires (Watch edge OFF→ON)", () => {
  const h = ctl();
  play(h, "followup");
  const before = h.st().saltos;
  const seen = [];
  h.pip.subscribe((s) => seen.push(s.watching));
  assert.equal(h.pip.handleKey(OPT_RIGHT()), true);
  assert.equal(h.st().mode, MODES.DONE);
  assert.equal(h.view().mascot, "done");
  assert.equal(h.st().saltos, before + 1);
  assert.deepEqual(seen.slice(-2), [false, true], "the salto edge is a synchronous OFF→ON pulse that ends ON");
  assert.equal(h.st().watching, true);
  const [n] = h.notes();
  assert.equal(n.text, "Done: follow-up Mon 14 Dec");
  assert.equal(n.undo, "Undo");
});

test("plain ArrowRight, Ctrl+Alt+→ and ⌥→ with nothing on offer never approve", () => {
  const h = ctl();
  h.pip.toggleWatching();
  assert.equal(h.pip.handleKey(OPT_RIGHT()), false);
  play(h, "followup");
  assert.equal(h.pip.handleKey(key("ArrowRight")), false);
  assert.equal(h.pip.handleKey(key("ArrowRight", { altKey: true, ctrlKey: true })), false);
  assert.equal(h.st().mode, MODES.OFFER);
});

test("clicking Approve (accept) does the same as ⌥→", () => {
  const h = ctl();
  play(h, "followup");
  assert.equal(h.pip.accept(), true);
  assert.equal(h.notes()[0].text, "Done: follow-up Mon 14 Dec");
});

test("Undo from the quiet note reverts cleanly and Pip settles back to watching", () => {
  const h = ctl();
  play(h, "followup");
  h.pip.accept();
  const id = h.notes()[0].id;
  assert.equal(h.pip.undoNote(id), true);
  assert.equal(h.st().mode, MODES.UNDONE);
  assert.match(h.view().text, /^Undone: follow-up Mon 14 Dec$/);
  assert.equal(h.view().fading, true);
  assert.equal(h.notes().length, 0);
  assert.equal(h.st().history.at(-1).kind, "undone");
  h.c.advance(2300);
  assert.equal(h.st().mode, MODES.WATCHING);
});

test("the Done pill returns to watching by itself; the Undo note stays for a while, then expires", () => {
  const h = ctl();
  play(h, "followup");
  h.pip.accept();
  h.c.advance(2700);
  assert.equal(h.st().mode, MODES.WATCHING);
  assert.equal(h.notes().length, 1);
  h.c.advance(15000);
  assert.equal(h.notes().length, 0);
});

test("Esc and ⌥← dismiss the offer without doing anything", () => {
  for (const k of [key("Escape"), key("ArrowLeft", { altKey: true })]) {
    const h = ctl();
    play(h, "followup");
    assert.equal(h.pip.handleKey(k), true);
    assert.equal(h.st().mode, MODES.WAVED_OFF);
    assert.equal(h.notes().length, 0);
    assert.equal(h.st().history.at(-1).kind, "waved_off");
  }
});

test("details (⌥↑) open the Trust Card with what / why / quote", () => {
  const h = ctl();
  play(h, "followup");
  h.pip.handleKey(key("ArrowUp", { altKey: true }));
  const c = cardView(h.st());
  assert.equal(c.open, true);
  assert.equal(c.what[0], "Set a follow-up for Mon 14 Dec");
  assert.equal(c.quote, "we'll wire INV-204 next Monday");
});

// ------------------------------------------------------------------ judge scenarios
test("scenario 2: Pip stays QUIET — no pill, no peek, a calm note, a log entry", () => {
  const h = ctl();
  play(h, "quiet");
  assert.equal(h.st().mode, MODES.WATCHING);
  assert.equal(h.view().visible, false);
  assert.notEqual(h.view().mascot, "peek");
  assert.equal(h.notes()[0].text, "held back: says already paid");
  assert.equal(h.notes()[0].kind, "quiet");
  assert.equal(h.notes()[0].undo, "", "a held-back note has nothing to undo");
  assert.equal(h.st().silentCount, 1);
  assert.equal(h.st().lastSilentReason, "payment_already_made");
  assert.equal(h.st().history.at(-1).kind, "quiet");
  assert.equal(h.pip.handleKey(OPT_RIGHT()), false, "⌥→ has nothing to approve while Pip is quiet");
  assert.match(deckStatus(SCENARIOS[1], h.st()).text, /stayed quiet — held back: says already paid/);
});

test("scenario 2: the quiet note fades away on its own", () => {
  const h = ctl();
  play(h, "quiet");
  h.c.advance(7100);
  assert.equal(h.notes().length, 0);
  assert.equal(h.st().history.filter((x) => x.kind === "quiet").length, 1, "…but it stays in the quiet log");
});

test("scenario 3: question pill offers Yes · Wait until Friday · Skip (+ Not now)", () => {
  const h = ctl();
  play(h, "question");
  const v = h.view();
  assert.equal(v.text, "Draft polite reminder?");
  assert.deepEqual(v.choices.map((c) => c.label), ["Yes", "Wait until Friday", "Skip"]);
  assert.deepEqual(v.buttons.map((b) => b.id), ["wave_off"]);
  assert.equal(h.st().proposal.requires_send_confirmation, true);
});

test("scenario 3: each alternative does what it says", () => {
  let h = ctl(); play(h, "question"); h.pip.choose(-1);
  assert.equal(h.notes()[0].text, "Done: drafted polite reminder (not sent)");
  h = ctl(); play(h, "question"); h.pip.choose(0);
  assert.equal(h.notes()[0].text, "Done: reminder set for Fri 18 Dec");
  h = ctl(); play(h, "question"); h.pip.choose(1);
  assert.equal(h.st().mode, MODES.WAVED_OFF);
  assert.equal(h.view().text, "Skipped INV-301");
  assert.equal(h.notes().length, 0);
  assert.equal(h.st().history.at(-1).kind, "skipped");
});

test("scenario 3: ⌥↓ cycles the alternatives and ⌥→ approves the highlighted one", () => {
  const h = ctl();
  play(h, "question");
  h.pip.handleKey(key("ArrowDown", { altKey: true }));
  assert.equal(h.st().altIndex, 0);
  h.pip.handleKey(OPT_RIGHT());
  assert.equal(h.notes()[0].text, "Done: reminder set for Fri 18 Dec");
});

test("scenario 4: trusted routine auto-runs with zero friction, then 1-click Undo reverts", () => {
  const h = ctl();
  play(h, "auto");
  assert.equal(h.st().mode, MODES.RUNNING);
  assert.equal(h.view().text, "Routing P-104…");
  assert.equal(h.view().mascot, "working");
  assert.equal(h.view().buttons.length, 0, "no question, no button");
  h.c.advance(1200);
  assert.equal(h.st().mode, MODES.DONE);
  assert.equal(h.notes()[0].text, "Done without asking: routed P-104 to Finance");
  assert.equal(h.notes()[0].undo, "Undo");
  assert.equal(h.st().saltos, 1, "auto-run does not salto — only watch-on and approve do");
  h.pip.undo();
  assert.equal(h.st().mode, MODES.UNDONE);
  assert.equal(h.view().text, "Undone: routed P-104 to Finance");
  assert.equal(h.notes().length, 0);
});

test("replaying or switching scenarios resets the previous one cleanly", () => {
  const h = ctl();
  play(h, "quiet");
  assert.equal(h.notes().length, 1);
  h.pip.runScenario(scenarioById("followup"));
  assert.equal(h.notes().length, 0, "the old quiet note is gone immediately");
  assert.equal(h.st().scenarioId, "followup");
  h.c.advance(1000);
  assert.equal(h.st().mode, MODES.OFFER);
  h.pip.runScenario(scenarioById("followup"));
  h.c.advance(1000);
  assert.equal(h.st().mode, MODES.OFFER);
});

test("running a scenario with Watch OFF wakes Pip first (salto) and never throws", () => {
  const h = ctl();
  h.pip.runScenario(scenarioById("auto"));
  assert.equal(h.st().watching, true);
  assert.equal(h.st().saltos, 1);
  h.c.advance(800);
  assert.equal(h.st().mode, MODES.WATCHING, "still waking up");
  h.c.advance(200);
  assert.equal(h.st().mode, MODES.RUNNING);
});

test("deckStatus walks through ready → offered → done → undone", () => {
  const h = ctl();
  const s1 = SCENARIOS[0];
  assert.equal(deckStatus(s1, h.st()).phase, "ready");
  play(h, "followup");
  assert.equal(deckStatus(s1, h.st()).phase, "offered");
  assert.equal(deckStatus(SCENARIOS[1], h.st()).phase, "ready", "other scenarios stay untouched");
  h.pip.accept();
  assert.equal(deckStatus(s1, h.st()).phase, "done");
  h.pip.undo();
  assert.equal(deckStatus(s1, h.st()).phase, "undone");
});

// ------------------------------------------------------------------ view 1: onboarding
test("step 1 renders five app cards, three watching, with the live count and the privacy line", () => {
  const t = setup();
  assert.equal(t.$$('[data-t="app"]').length, 5);
  assert.equal(t.$$('[data-t="app"][aria-checked="true"]').length, 3);
  assert.equal(t.text('[data-t="scope-count"]'), "Watching 3 apps · 100% local");
  assert.equal(t.text('[data-t="privacy"]'), PRIVACY_LINE);
  assert.equal(t.$('[data-t="step-1"]').getAttribute("aria-current"), "step");
});

test("toggling app cards changes the live count and the controller scope", () => {
  const t = setup();
  t.click('[data-t="app"][data-app="chat"]');
  assert.equal(t.text('[data-t="scope-count"]'), "Watching 4 apps · 100% local");
  t.click('[data-t="app"][data-app="mail"]');
  t.click('[data-t="app"][data-app="browser"]');
  t.click('[data-t="app"][data-app="invoice"]');
  t.click('[data-t="app"][data-app="chat"]');
  assert.equal(t.text('[data-t="scope-count"]'), "Watching 0 apps · 100% local");
  assert.deepEqual(t.st().apps, []);
  t.click('[data-t="app"][data-app="sheets"]');
  assert.equal(t.text('[data-t="scope-count"]'), "Watching 1 app · 100% local");
  assert.equal(t.$('[data-t="app"][data-app="sheets"]').getAttribute("role"), "switch");
});

test("the Watch switch is live: ON springs Pip up, OFF lets it sink", () => {
  const t = setup();
  assert.equal(t.$('[data-t="watch-switch"]').getAttribute("aria-checked"), "false");
  assert.equal(t.text('[data-t="watch-switch"]'), "Pip · Watch OFF");
  t.click('[data-t="watch-switch"]');
  assert.equal(t.st().watching, true);
  assert.equal(t.st().saltos, 1);
  assert.equal(t.text('[data-t="watch-switch"]'), "Pip · Watch ON");
  assert.equal(t.text('[data-t="watch-chip"]'), "Watch ON · 3 apps");
  t.click('[data-t="watch-switch"]');
  assert.equal(t.view().mascot, "sleeping");
  assert.equal(t.text('[data-t="watch-chip"]'), "Watch OFF");
});

test("Continue / Back / stepper walk the three steps", () => {
  const t = setup();
  t.click('[data-t="next"]');
  assert.equal(t.app.step, 2);
  assert.ok(t.$('[data-t="email"]'));
  t.click('[data-t="next"]');
  assert.equal(t.app.step, 3);
  assert.ok(t.$('[data-t="trust"]'));
  t.click('[data-t="back"]');
  assert.equal(t.app.step, 2);
  t.click('[data-t="step-1"]');
  assert.equal(t.app.step, 1);
  assert.equal(t.$('[data-t="step-3"]').getAttribute("data-done"), "false");
});

test("step 2 shows the sample email; Pip notices after a brief moment by itself once Watch is ON", () => {
  const t = setup();
  t.click('[data-t="watch-switch"]');
  t.click('[data-t="next"]');
  assert.match(t.text('[data-t="email"]'), /Hi team, we'll wire INV-204 next Monday — Sarah/);
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "reading");
  t.c.advance(2500);
  t.c.advance(450);
  assert.equal(t.st().mode, MODES.OFFER);
  assert.equal(t.view().text, "Follow up Mon 14 Dec?");
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "offered");
  assert.ok(t.$('[data-t="approve"]'));
});

test("step 2: ⌥→ (Alt+ArrowRight) approves through the page key handler, then Undo feels reversible", () => {
  const t = setup({ initial: { step: 2 } });
  t.click('[data-t="notice-now"]'); // wakes Pip (Watch was OFF) and notices
  t.c.advance(1000);
  assert.equal(t.st().mode, MODES.OFFER);
  const e = OPT_RIGHT();
  assert.equal(t.app.handleKey(e), true);
  assert.equal(e.prevented, true);
  assert.equal(t.st().mode, MODES.DONE);
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "approved");
  assert.match(t.text('[data-t="try-status"]'), /follow-up set for Mon 14 Dec/);
  t.pip.undo();
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "undone");
  t.click('[data-t="try-again"]');
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "reading", "Pip is already looking again");
  t.c.advance(3000);
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "offered");
});

test("step 2: the Approve button works like the key; Not now dismisses", () => {
  let t = setup({ initial: { step: 2 } });
  t.click('[data-t="notice-now"]'); t.c.advance(1000);
  t.click('[data-t="approve"]');
  assert.equal(t.st().mode, MODES.DONE);
  t = setup({ initial: { step: 2 } });
  t.click('[data-t="notice-now"]'); t.c.advance(1000);
  t.click('[data-t="dismiss"]');
  assert.equal(t.$('[data-t="try-status"]').getAttribute("data-phase"), "dismissed");
});

test("step 2 respects the scope: Mail / Outlook off → Pip will not read the email until allowed", () => {
  const t = setup({ initial: { step: 2 } });
  t.pip.setWatching(true);
  t.click('[data-t="step-1"]');
  t.click('[data-t="app"][data-app="mail"]');
  t.click('[data-t="next"]');
  assert.match(t.text('[data-t="try-status"]'), /Mail \/ Outlook is off/);
  assert.equal(t.$('[data-t="notice-now"]').getAttribute("disabled"), "");
  t.c.advance(5000);
  assert.equal(t.st().mode, MODES.WATCHING, "nothing happens without the scope");
  t.click('[data-t="allow-mail"]');
  assert.deepEqual(t.st().apps.includes("mail"), true);
  t.c.advance(3000);
  assert.equal(t.st().mode, MODES.OFFER);
});

test("step 3 summarises the allowed apps, the trust defaults and the four links", () => {
  const t = setup({ initial: { step: 3 } });
  const names = t.$('[data-t="allowed"]').querySelectorAll("li").map((li) => li.textContent);
  assert.deepEqual(names, ["MMail / Outlook", "CChrome / Browser", "IInvoice Desk"]);
  const trust = t.text('[data-t="trust"]');
  assert.match(trust, /Ask me first/);
  assert.match(trust, /Every new routine starts in ask-first mode/);
  assert.deepEqual(LINKS.map((l) => l.href), ["insights.html", "builder.html", "pip-demo.html"]);
  for (const l of LINKS) assert.equal(t.$('[data-t="link-' + l.id + '"]').getAttribute("href"), l.href);
  assert.ok(t.$('[data-t="open-deck"]'));
});

test("step 3 with no apps says so, and 'Open Judge Demo Deck' switches tabs", () => {
  const t = setup({ initial: { step: 3 }, apps: [] });
  assert.match(t.text('[data-t="allowed-none"]'), /No apps yet/);
  t.click('[data-t="open-deck"]');
  assert.equal(t.app.view, "deck");
  assert.ok(t.$('[data-t="view-deck"]'));
  assert.equal(t.$('[data-t="tab-deck"]').getAttribute("aria-selected"), "true");
});

// ------------------------------------------------------------------ view 2: judge deck + keys
test("the deck lists four scenarios; one click selects AND runs", () => {
  const t = setup({ initial: { view: "deck" } });
  assert.equal(t.$$('[data-t="scenario"]').length, 4);
  assert.match(t.text('[data-t="cue"]'), /A customer promised Monday/);
  t.click('[data-t="scenario"][data-scenario="quiet"]');
  assert.equal(t.app.selected, "quiet");
  assert.equal(t.st().scenarioId, "quiet");
  t.c.advance(1000);
  assert.equal(t.notes()[0].text, "held back: says already paid");
  assert.match(t.text('[data-t="deck-status"]'), /Pip stayed quiet/);
  assert.match(t.text('[data-t="quiet-log"]'), /INV-209/);
  assert.match(t.text('[data-t="cue"]'), /Pip read “already paid”/);
});

test("keys 1–4 switch scenarios on the deck", () => {
  const t = setup({ initial: { view: "deck" } });
  const expect = ["followup", "quiet", "question", "auto"];
  for (let i = 1; i <= 4; i++) {
    assert.equal(t.app.handleKey(key(String(i))), true);
    assert.equal(t.app.selected, expect[i - 1]);
    assert.equal(t.st().scenarioId, expect[i - 1]);
  }
  t.c.advance(1500);
  assert.equal(t.st().mode, MODES.RUNNING);
});

test("on the onboarding tab digits are ignored (no surprise scenarios) unless the drawer is open", () => {
  const t = setup();
  assert.equal(t.app.handleKey(key("2")), false);
  assert.equal(t.st().scenarioId, null);
  t.app.handleKey(key("D", { shiftKey: true }));
  assert.equal(t.app.handleKey(key("2")), true);
  assert.equal(t.st().scenarioId, "quiet");
});

test("Shift+D toggles the drawer from anywhere; Esc closes it; the toggle button mirrors it", () => {
  const t = setup();
  assert.equal(t.$('[data-t="drawer"]').hidden, true);
  const e = key("D", { shiftKey: true });
  assert.equal(t.app.handleKey(e), true);
  assert.equal(e.prevented, true);
  assert.equal(t.app.drawerOpen, true);
  assert.equal(t.$('[data-t="drawer"]').hidden, false);
  assert.equal(t.$('[data-t="drawer-toggle"]').getAttribute("aria-expanded"), "true");
  assert.equal(t.$$('[data-t="drawer-scenario"]').length, 4);
  assert.equal(t.app.handleKey(key("Escape")), true);
  assert.equal(t.app.drawerOpen, false);
  t.app.setStep(3);
  t.app.handleKey(key("d", { shiftKey: true }));
  assert.equal(t.app.drawerOpen, true, "also from step 3, lower-case d");
  t.click('[data-t="drawer-close"]');
  assert.equal(t.app.drawerOpen, false);
});

test("the drawer runs scenarios too and shows the cue, the desk and the live status", () => {
  const t = setup();
  t.app.handleKey(key("D", { shiftKey: true }));
  t.click('[data-t="drawer-scenario"][data-scenario="question"]');
  t.c.advance(1500);
  assert.equal(t.st().mode, MODES.OFFER);
  assert.match(t.text('[data-t="drawer-cue"]'), /only fairly sure/);
  assert.match(t.text('[data-t="drawer-desk"]'), /INV-301 · Thanks for the reminder/);
  assert.match(t.text('[data-t="drawer-status"]'), /Pip asks/);
});

test("⌥→ and Esc reach Pip through the page handler; Esc prefers dismissing the offer over closing the drawer", () => {
  const t = setup({ initial: { view: "deck" } });
  t.app.handleKey(key("1"));
  t.c.advance(1500);
  t.app.handleKey(key("D", { shiftKey: true }));
  assert.equal(t.app.handleKey(key("Escape")), true);
  assert.equal(t.st().mode, MODES.WAVED_OFF);
  assert.equal(t.app.drawerOpen, true, "first Esc dismissed the offer only");
  t.app.handleKey(key("Escape"));
  assert.equal(t.app.drawerOpen, false);
  t.app.handleKey(key("1"));
  t.c.advance(1500);
  t.app.handleKey(OPT_RIGHT());
  assert.equal(t.notes()[0].text, "Done: follow-up Mon 14 Dec");
});

test("typing in a field never triggers shortcuts", () => {
  const t = setup({ initial: { view: "deck" } });
  assert.equal(t.app.handleKey(key("1", { target: { tagName: "INPUT" } })), false);
  assert.equal(t.app.handleKey(key("D", { shiftKey: true, target: { tagName: "TEXTAREA" } })), false);
  assert.equal(t.app.handleKey(key("1", { ctrlKey: true })), false);
  assert.equal(t.st().scenarioId, null);
});

test("Reset desk clears Pip, notes and status", () => {
  const t = setup({ initial: { view: "deck" } });
  t.app.handleKey(key("2")); t.c.advance(1500);
  t.click('[data-t="reset-desk"]');
  assert.equal(t.notes().length, 0);
  assert.equal(t.st().scenarioId, null);
  assert.match(t.text('[data-t="deck-status"]'), /Ready/);
});

test("focus returns to the control you used after a re-render", () => {
  const t = setup();
  const sw = t.$('[data-t="app"][data-app="sheets"]');
  sw.focus();
  sw.click();
  assert.equal(t.doc.activeElement.getAttribute("data-app"), "sheets");
});

// ------------------------------------------------------------------ static guards
const ALL = { "onboarding.mjs": SRC, "onboarding.css": CSS, "onboarding.html": HTML };

test("zero teal / blue / cyan / green: every colour in css, html and js is warm or neutral", () => {
  for (const [name, text] of Object.entries(ALL)) {
    for (const hex of text.match(/#[0-9a-fA-F]{6}\b|#[0-9a-fA-F]{3}\b/g) || []) assert.equal(HUE_BAD(hex), false, name + " has a cool colour " + hex);
    for (const m of text.matchAll(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/g)) assert.equal(rgbBad(m[1] / 255, m[2] / 255, m[3] / 255), false, name + " has a cool colour " + m[0]);
    assert.doesNotMatch(text, /\b(teal|cyan|aqua|turquoise|blue|green|azure|indigo|emerald|mint)\b/i, name);
    assert.doesNotMatch(text, /\bhsla?\(/i, name + " should use the fixed palette, not hsl()");
  }
});

test("the 5-colour palette and the warm surfaces are actually used", () => {
  for (const hex of ["#F4D36B", "#B08734", "#6B4E08", "#F5EFA6", "#3B2D03", "#FFFDF6", "#FBF7EC", "#EAE1BF"]) assert.match(CSS, new RegExp(hex, "i"), hex);
  assert.match(CSS, /var\(--pip-bronze\)/);
  assert.match(CSS, /var\(--pip-honey\)/);
});

test("zero innerHTML / outerHTML / insertAdjacentHTML / document.write, and no browser popups", () => {
  for (const [name, text] of Object.entries(ALL)) {
    assert.doesNotMatch(text, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\s*\(|new Function/, name);
    assert.doesNotMatch(text, /(^|[^\w.])(alert|confirm|prompt)\s*\(/m, name);
  }
});

test("page wiring: pip.css + insights.css + onboarding.css, one module, mascot from pip-ui, no outside files", () => {
  assert.match(HTML, /href="\.\/pip\.css"/);
  assert.match(HTML, /href="\.\/insights\.css"/);
  assert.match(HTML, /href="\.\/onboarding\.css"/);
  assert.match(HTML, /import \{ mountOnboarding \} from "\.\/onboarding\.mjs"/);
  assert.match(SRC, /from "\.\/pip-ui\.mjs"/);
  assert.match(SRC, /from "\.\/pill-state\.mjs"/);
  for (const m of SRC.matchAll(/from "([^"]+)"/g)) assert.match(m[1], /^\.\/[\w-]+\.mjs$/);
  assert.match(SRC, /listenKeys: false/, "one key handler: the page routes keys so 1–4, Shift+D, ⌥→ and Esc never fight");
});

test("a11y + calm motion: focus-visible rings, aria switches, reduced-motion fallback, hidden drawer attribute", () => {
  assert.match(CSS, /:focus-visible/);
  assert.match(CSS, /prefers-reduced-motion: reduce/);
  assert.match(SRC, /role: "switch"/);
  assert.match(SRC, /"aria-live": "polite"/);
  assert.match(SRC, /role: "dialog"/);
  assert.match(CSS, /\.ob-drawer\[hidden\] \{ display: none; \}/);
});
