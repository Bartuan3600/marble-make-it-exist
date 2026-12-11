// Tests for the Pip Insights + Routines screens. Run: node --test desktop/test_insights.mjs
// Pure logic, API fallback/contract, and the DOM renderer (driven through a tiny fake DOM, no browser needed).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

import {
  PERIODS, ROUTINES_SIM, QUESTIONS_SIM, SESSION_ID, reasonLabel, normalizeStats, simulatedStats, minutesMethodText,
  simulatedMorningLine, simulatedDaySummary, sentenceOf, cloneRoutine, parseEdit, applyOps, previewEdit, recentCases,
  mergeLive, createInsightsApi, createInsightsApp, matchTag,
} from "./insights.mjs";
import { validateDef } from "./contract-validate.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SCHEMAS = JSON.parse(readFileSync(path.join(HERE, "..", "contracts", "schemas.json"), "utf8"));
const SRC = readFileSync(path.join(HERE, "insights.mjs"), "utf8");
const CSS = readFileSync(path.join(HERE, "insights.css"), "utf8");
const HTML = readFileSync(path.join(HERE, "insights.html"), "utf8");

// ------------------------------------------------------------------ tiny fake DOM
class FText { constructor(t) { this.data = String(t); this.nodeType = 3; this.parent = null; } get textContent() { return this.data; } }
class FEl {
  constructor(tag, doc) { this.tag = tag.toLowerCase(); this.doc = doc; this.attrs = new Map(); this.children = []; this.listeners = {}; this.parent = null; this.value = ""; this.nodeType = 1; }
  set className(v) { this.attrs.set("class", String(v)); } get className() { return this.attrs.get("class") || ""; }
  setAttribute(k, v) { this.attrs.set(k, String(v)); } getAttribute(k) { return this.attrs.has(k) ? this.attrs.get(k) : null; }
  append(...kids) { for (const k of kids) { const n = typeof k === "string" ? new FText(k) : k; n.parent = this; this.children.push(n); } }
  replaceChildren(...kids) { this.children = []; this.append(...kids); }
  set textContent(t) { this.children = [new FText(t)]; this.children[0].parent = this; }
  get textContent() { return this.children.map((c) => c.textContent).join(""); }
  addEventListener(t, fn) { (this.listeners[t] ||= []).push(fn); }
  fire(type, extra = {}) { for (const fn of this.listeners[type] || []) fn({ type, target: this, preventDefault() {}, ...extra }); }
  click() { if (this.attrs.has("disabled")) return; this.fire("click"); }
  type(text) { this.value = text; this.fire("input"); }
  press(key) { this.fire("keydown", { key }); }
  focus() { this.doc.activeElement = this; }
  scrollIntoView() { this.doc.scrolled.push(this); }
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
  querySelectorAll(sel) {
    const chain = sel.trim().split(/\s+/);
    let cands = this.all();
    return cands.filter((el) => {
      if (!el.matches(chain[chain.length - 1])) return false;
      let anc = el.parent, i = chain.length - 2;
      while (i >= 0) { while (anc && !(anc.nodeType === 1 && anc.matches(chain[i]))) anc = anc.parent; if (!anc) return false; anc = anc.parent; i--; }
      return true;
    });
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
}
class FDoc {
  constructor() { this.activeElement = null; this.scrolled = []; }
  createElement(t) { return new FEl(t, this); } createElementNS(_ns, t) { return new FEl(t, this); } createTextNode(t) { return new FText(t); }
}
const tick = async (n = 6) => { for (let i = 0; i < n; i++) await new Promise((r) => setTimeout(r, 0)); };

/** A fake backend for fetch: map "METHOD /path?query" -> body | {status}. Records every call. */
function fakeFetch(routes = {}, { network = false } = {}) {
  const calls = [];
  const fn = async (url, init = {}) => {
    const u = new URL(url);
    const key = (init.method || "GET") + " " + u.pathname + u.search;
    calls.push({ key, body: init.body ? JSON.parse(init.body) : null });
    if (network) throw new TypeError("fetch failed");
    const hit = routes[key] ?? routes[(init.method || "GET") + " " + u.pathname];
    if (hit === undefined) return { ok: false, status: 404, json: async () => ({ error: "nope" }) };
    if (hit && hit.__status) return { ok: false, status: hit.__status, json: async () => ({}) };
    return { ok: true, status: 200, json: async () => structuredClone(hit) };
  };
  fn.calls = calls;
  return fn;
}
const NOON = () => new Date(2026, 11, 14, 8, 30);   // 08:30 -> morning
const EVENING = () => new Date(2026, 11, 14, 18, 30);

async function setup({ mode = "mock", fetchImpl, now = NOON, win = null } = {}) {
  const doc = new FDoc();
  const root = doc.createElement("div");
  const api = createInsightsApi({ mode, fetchImpl, baseUrl: "http://backend.test", timeoutMs: 200 });
  const app = createInsightsApp({ api, doc, root, win, now });
  await app.init();
  const $ = (s) => root.querySelector(s);
  const $$ = (s) => root.querySelectorAll(s);
  const click = async (s, i = 0) => { const el = $$(s)[i]; assert.ok(el, "nothing matches " + s); el.click(); await tick(); };
  const text = (s) => { const el = $(s); assert.ok(el, "nothing matches " + s); return el.textContent; };
  return { doc, root, api, app, $, $$, click, text };
}

const LIVE_STATS = {
  period: "7d", tasks_done: 40, done_without_asking: 25, minutes_saved: 120, day_streak: 9, undo_count: 3,
  minutes_method: "Each task counts 3 minutes.",
  held_back: { total: 6, reasons: [{ reason: "payment_already_made", count: 4 }, { reason: "user_typing", count: 2 }] },
  top_routines: [{ routine_id: "invoice-follow-up", title: "Invoice follow-up", runs: 30, mode: "auto" }],
};

// ------------------------------------------------------------------ pure logic
test("sentenceOf writes one plain sentence in the shape Kai asked for", () => {
  const r = cloneRoutine(ROUTINES_SIM[0]);
  assert.equal(r.sentence, "When a customer names a payment date → set a follow-up for the next workday. Ask me first: off.");
  assert.match(sentenceOf(cloneRoutine(ROUTINES_SIM[1])), /Ask me first: on\.$/);
});

test("routine fixtures mirror the real cards (ids, titles) and carry no code or ids in the sentence", () => {
  for (const id of ["invoice-follow-up", "log-new-orders", "purchase-routing"]) {
    const card = JSON.parse(readFileSync(path.join(HERE, "..", "backend", "recall", "routines", id + ".json"), "utf8"));
    const sim = ROUTINES_SIM.find((r) => r.id === id);
    assert.ok(sim, id);
    assert.equal(sim.title.toLowerCase().replace(/[^a-z ]/g, "").split(" ")[0], card.title.toLowerCase().replace(/[^a-z ]/g, "").split(" ")[0]);
  }
  for (const r of ROUTINES_SIM) assert.doesNotMatch(sentenceOf(cloneRoutine(r)), /[{}_]|=>|json/i);
});

test("reasonLabel gives plain wording and a readable fallback", () => {
  assert.equal(reasonLabel("payment_already_made"), "says already paid");
  assert.equal(reasonLabel("user_typing"), "you were typing");
  assert.equal(reasonLabel("some_new_reason"), "some new reason");
  assert.equal(reasonLabel(""), "no reason given");
});

test("simulated stats add up for every period (tasks, minutes, quiet reasons)", () => {
  let prev = 0;
  for (const p of PERIODS) {
    const s = simulatedStats(p.id);
    assert.equal(s.tasks_done, s.top_routines.reduce((a, t) => a + t.runs, 0));
    assert.equal(s.minutes_saved, s.minutes_method.entries.reduce((a, e) => a + e.runs * e.minutes_each, 0));
    assert.equal(s.minutes_saved, s.minutes_method.total);
    assert.equal(s.held_back.total, s.held_back.reasons.reduce((a, r) => a + r.count, 0));
    assert.ok(s.done_without_asking <= s.tasks_done);
    assert.ok(s.tasks_done > prev, "longer periods have more tasks");
    prev = s.tasks_done;
  }
});

test("normalizeStats accepts the #55 shape, tolerates gaps, and rejects non-objects", () => {
  const n = normalizeStats(LIVE_STATS, "7d");
  assert.equal(n.tasks_done, 40); assert.equal(n.held_back.reasons[0].reason, "payment_already_made");
  assert.equal(n.minutes_method.text, "Each task counts 3 minutes.");
  const empty = normalizeStats({}, "today");
  assert.deepEqual([empty.tasks_done, empty.undo_count, empty.held_back.total, empty.top_routines.length], [0, 0, 0, 0]);
  assert.equal(normalizeStats({ tasks_done: -5, minutes_saved: "x" }, "today").tasks_done, 0);
  assert.throws(() => normalizeStats(null, "today")); assert.throws(() => normalizeStats([], "today"));
});

test("minutes-saved method names every part of the sum, or says the backend gave none", () => {
  const t = minutesMethodText(normalizeStats(simulatedStats("today"), "today"));
  assert.match(t, /3 × Invoice follow-up \(3 min each\)/);
  assert.match(t, /= 17 min/);
  assert.match(t, /Waiting time is never counted/);
  assert.match(minutesMethodText(normalizeStats({ minutes_saved: 5 }, "today")), /didn't send its method/);
  assert.match(minutesMethodText(normalizeStats(LIVE_STATS, "7d")), /Each task counts 3 minutes/);
});

test("quiet lines: morning and end-of-day text come from numbers, not invented", () => {
  assert.match(simulatedMorningLine(), /^Good morning\. Yesterday I did 4 tasks, 3 without asking/);
  assert.match(simulatedDaySummary(), /^Today: 6 done, 3 without asking, about 17 min saved/);
});

test("parseEdit understands scope, exclusion and ask-first sentences, and explains what it doesn't understand", () => {
  assert.deepEqual(parseEdit("also do this for part payments").ops, [{ op: "add_scope", tag: "part_payment" }]);
  assert.deepEqual(parseEdit("Ask me first: on").ops, [{ op: "ask_first", value: true }]);
  assert.deepEqual(parseEdit("ask me first: off").ops, [{ op: "ask_first", value: false }]);
  assert.deepEqual(parseEdit("stop asking me").ops, [{ op: "ask_first", value: false }]);
  assert.deepEqual(parseEdit("also for part payments but not for disputes").ops, [{ op: "add_scope", tag: "part_payment" }, { op: "remove_scope", tag: "dispute" }]);
  for (const bad of ["", "   ", "make it better", "also do this for bananas"]) { const r = parseEdit(bad); assert.equal(r.ok, false); assert.ok(r.error.length > 10); }
  assert.equal(matchTag("Partial payment").id, "part_payment");
});

test("previewEdit: 'also do this for part payments' shows a diff and would have changed 2 of the last 10 cases", () => {
  const r = cloneRoutine(ROUTINES_SIM[0]);
  assert.equal(recentCases("invoice-follow-up").length, 10);
  const p = previewEdit(r, "also do this for part payments");
  assert.equal(p.ok, true);
  assert.equal(p.before, r.sentence);
  assert.match(p.after, /\(also for part payments\)/);
  assert.deepEqual(p.changes, ["Also covers: part payments"]);
  assert.equal(p.impact.changed, 2); assert.equal(p.impact.of, 10);
  assert.deepEqual(p.impact.case_ids, ["INV-355", "INV-402"]);
  assert.equal(p.impactText, "This would have changed 2 of your last 10 cases.");
  assert.equal(r.sentence, cloneRoutine(ROUTINES_SIM[0]).sentence, "preview never mutates the routine");
});

test("previewEdit: ask-first, exclusion, no-ops and the new-routine safety rule", () => {
  const inv = cloneRoutine(ROUTINES_SIM[0]);
  const on = previewEdit(inv, "ask me first: on");
  assert.equal(on.ok, true); assert.equal(on.impact.changed, 4); assert.deepEqual(on.changes, ["Ask me first: off → on"]);
  assert.match(on.after, /Ask me first: on\.$/);
  assert.equal(previewEdit(inv, "ask me first: off").ok, false, "already off");
  const ex = previewEdit(inv, "not for disputes");
  assert.equal(ex.ok, false, "disputes are not covered yet, so nothing to remove");
  const suggested = cloneRoutine(ROUTINES_SIM[3]);
  const refused = previewEdit(suggested, "ask me first: off");
  assert.equal(refused.ok, false); assert.match(refused.error, /new, so Pip keeps asking first/);
  const orders = previewEdit(cloneRoutine(ROUTINES_SIM[1]), "also do this for missing details");
  assert.equal(orders.impact.changed, 2, "log-new-orders: 2 of its last 10 cases mention missing details");
});

test("applyOps bumps the version, recomputes the sentence and trust", () => {
  const inv = cloneRoutine(ROUTINES_SIM[0]);
  const a = applyOps(inv, [{ op: "ask_first", value: true }, { op: "add_scope", tag: "part_payment" }]);
  assert.equal(a.ok, true);
  assert.equal(a.routine.version, inv.version + 1);
  assert.equal(a.routine.trust, "ask_first");
  assert.match(a.routine.sentence, /\(also for part payments\).*Ask me first: on\./);
});

test("mergeLive maps GET /routines + /learned: pending -> quiet questions, active -> learned items, draft -> new", () => {
  const out = mergeLive(
    [{ id: "invoice-follow-up", title: "Invoice follow-up", version: 3, status: "active", trust: "ask_first", options_count: 6 },
     { id: "weird-new", title: "Weird <b>new</b>", version: 1, status: "draft", trust: "ask_first", options_count: 1 }],
    [{ id: "l1", name: "Replies like this mean quiet", routine_id: "invoice-follow-up", learned_from: "demo-02", status: "active" },
     { id: "l2", name: "Stop drafting reminders for next week replies", routine_id: "invoice-follow-up", learned_from: "2 waves", status: "pending" },
     { id: "l3", name: "gone", routine_id: "invoice-follow-up", learned_from: "x", status: "undone" }]);
  assert.equal(out.routines.length, 2);
  assert.match(out.routines[0].sentence, /^When a customer names a payment date → .* Ask me first: on\.$/);
  assert.deepEqual(out.routines[0].learned.map((l) => l.id), ["l1"]);
  assert.equal(out.questions.length, 1); assert.equal(out.questions[0].id, "l2");
  assert.equal(out.routines[1].suggested, true);
  assert.match(out.routines[1].sentence, /Ask me first: on\.$/);
});

// ------------------------------------------------------------------ API layer
test("api mock mode never calls fetch and labels everything simulated", async () => {
  const f = fakeFetch({});
  const api = createInsightsApi({ mode: "mock", fetchImpl: f });
  const s = await api.stats("7d");
  assert.equal(s.source, "mock"); assert.equal(s.data.period, "7d");
  assert.equal((await api.morningLine()).source, "mock");
  assert.equal(f.calls.length, 0);
});

test("api live success uses the backend numbers; contract-valid outcome + undo requests", async () => {
  const f = fakeFetch({
    "GET /api/v1/stats?period=7d": LIVE_STATS, "GET /api/v1/morning-line": { line: "Good morning from the backend." },
    "POST /api/v1/outcome": { ok: true }, "POST /api/v1/undo": { run_id: "r", status: "undone", case_id: "x", executor_mode: "mock", steps: [] },
  });
  const api = createInsightsApi({ mode: "live", fetchImpl: f, baseUrl: "http://backend.test" });
  const s = await api.stats("7d");
  assert.equal(s.source, "live"); assert.equal(s.data.tasks_done, 40);
  assert.equal((await api.morningLine()).data, "Good morning from the backend.");
  await api.confirmLearning({ id: "L-9" }); await api.undoLearning({ id: "L-9" }); await api.undoDone({ undo_token: "tok-1" });
  const outs = f.calls.filter((c) => c.key === "POST /api/v1/outcome");
  assert.deepEqual(outs.map((c) => c.body.kind), ["confirm_learning", "undo_learning"]);
  for (const c of outs) { assert.deepEqual(validateDef(SCHEMAS, "OutcomeEvent", c.body), []); assert.equal(c.body.session_id, SESSION_ID); assert.equal(c.body.learned_id, "L-9"); }
  const undo = f.calls.find((c) => c.key === "POST /api/v1/undo");
  assert.deepEqual(validateDef(SCHEMAS, "UndoRequest", undo.body), []);
});

test("api live mode surfaces errors; it never silently swaps in demo numbers", async () => {
  const api = createInsightsApi({ mode: "live", fetchImpl: fakeFetch({}, { network: true }) });
  await assert.rejects(() => api.stats("today"));
  const api404 = createInsightsApi({ mode: "live", fetchImpl: fakeFetch({}) });
  await assert.rejects(() => api404.stats("today"), /HTTP 404/);
});

test("api auto: a down backend falls back (labelled) and stops retrying; a missing endpoint falls back only for that feature", async () => {
  const down = fakeFetch({}, { network: true });
  const a = createInsightsApi({ mode: "auto", fetchImpl: down });
  assert.equal((await a.stats("today")).source, "mock");
  assert.equal((await a.routines()).source, "mock");
  assert.equal(down.calls.length, 1, "sticky: one failed attempt, then offline");

  const partial = fakeFetch({ "GET /api/v1/stats?period=today": LIVE_STATS });
  const b = createInsightsApi({ mode: "auto", fetchImpl: partial });
  assert.equal((await b.stats("today")).source, "live");
  assert.equal((await b.morningLine()).source, "mock", "no morning-line endpoint yet");
  assert.equal((await b.stats("today")).source, "live", "stats stays live afterwards");
});

// ------------------------------------------------------------------ DOM: Insights
test("Insights renders the four big numbers, period switcher and a simulated label offline", async () => {
  const t = await setup();
  assert.equal(t.$('[data-t="tab"][data-tab="insights"]').getAttribute("aria-selected"), "true");
  assert.deepEqual(t.$$('[data-t="period"]').map((b) => b.textContent), ["Today", "7 days", "30 days"]);
  assert.equal(t.$('[data-t="period"][data-period="today"]').getAttribute("aria-pressed"), "true");
  const labels = t.$$('[data-t="stat"]').map((s) => s.getAttribute("data-stat"));
  assert.deepEqual(labels, ["tasks_done", "done_without_asking", "minutes_saved", "day_streak"]);
  const vals = Object.fromEntries(t.$$('[data-t="stat"]').map((s) => [s.getAttribute("data-stat"), s.querySelector('[data-t="num"]').textContent]));
  assert.deepEqual(vals, { tasks_done: "6", done_without_asking: "3", minutes_saved: "17", day_streak: "5" });
  assert.match(t.text('[data-t="insights"]'), /Done without asking/);
  assert.equal(t.$('[data-t="source"]').getAttribute("data-source"), "mock");
  assert.match(t.text('[data-t="source"]'), /Simulated demo data/);
});

test("switching Today / 7 days / 30 days reloads stats(period)", async () => {
  const f = fakeFetch({ "GET /api/v1/stats?period=today": { ...LIVE_STATS, period: "today", tasks_done: 2 }, "GET /api/v1/stats?period=7d": LIVE_STATS, "GET /api/v1/stats?period=30d": { ...LIVE_STATS, period: "30d", tasks_done: 99 } });
  const t = await setup({ mode: "live", fetchImpl: f });
  const big = () => t.$('[data-stat="tasks_done"] [data-t="num"]').textContent;
  assert.equal(big(), "2");
  await t.click('[data-t="period"][data-period="7d"]');
  assert.equal(big(), "40"); assert.equal(t.$('[data-t="period"][data-period="7d"]').getAttribute("aria-pressed"), "true");
  assert.equal(t.$('[data-t="period"][data-period="today"]').getAttribute("aria-pressed"), "false");
  await t.click('[data-t="period"][data-period="30d"]');
  assert.equal(big(), "99");
  assert.deepEqual(f.calls.filter((c) => c.key.includes("/stats")).map((c) => c.key.split("=")[1]), ["today", "7d", "30d"]);
  assert.equal(t.$('[data-t="source"]').getAttribute("data-source"), "live");
});

test("offline numbers differ per period", async () => {
  const t = await setup();
  await t.click('[data-t="period"][data-period="7d"]');
  assert.equal(t.text('[data-stat="tasks_done"] [data-t="num"]'), "28");
  await t.click('[data-t="period"][data-period="30d"]');
  assert.equal(t.text('[data-stat="minutes_saved"] [data-t="num"]'), "300");
});

test("minutes saved shows how it is counted on hover/focus (tooltip) and on tap", async () => {
  const t = await setup();
  const info = t.$('[data-t="minutes-info"]');
  const tip = t.$('[data-t="minutes-tip"]');
  assert.equal(info.getAttribute("aria-describedby"), tip.getAttribute("id"));
  assert.equal(tip.getAttribute("role"), "tooltip");
  assert.match(tip.textContent, /3 × Invoice follow-up \(3 min each\) \+ 2 × Log new orders \(2 min each\) \+ 1 × Route a purchase request \(4 min each\) = 17 min/);
  assert.equal(t.$('[data-stat="minutes_saved"]').getAttribute("data-open"), null);
  await t.click('[data-t="minutes-info"]');
  assert.equal(t.$('[data-stat="minutes_saved"]').getAttribute("data-open"), "true");
  assert.equal(t.$('[data-t="minutes-info"]').getAttribute("aria-expanded"), "true");
  assert.match(CSS, /\.has-tip:hover \.tip, \.has-tip:focus-within \.tip/);
});

test("trust numbers: undo count, quiet count and the reasons behind it in plain words", async () => {
  const t = await setup();
  await t.click('[data-t="period"][data-period="7d"]');
  assert.equal(t.text('[data-t="undo-count"]'), "2");
  assert.equal(t.text('[data-t="held-total"]'), "7");
  const reasons = t.$$('[data-t="held-reason"]');
  assert.deepEqual(reasons.map((r) => r.getAttribute("data-reason")), ["payment_already_made", "user_typing", "conflict", "reply_not_visible"]);
  assert.match(reasons[0].textContent, /says already paid.*3/);
  assert.match(reasons[1].textContent, /you were typing.*2/);
});

test("top routines show status pills and clicking one opens that routine in the Routines tab", async () => {
  const win = { location: { hash: "" }, history: { replaceState(_a, _b, h) { win.location.hash = h; } }, addEventListener() {} };
  const t = await setup({ win });
  const items = t.$$('[data-t="top-routine"]');
  assert.deepEqual(items.map((i) => i.getAttribute("data-routine")), ["invoice-follow-up", "log-new-orders", "purchase-routing"]);
  assert.deepEqual(t.$$('[data-t="top-routine"] [data-t="mode-pill"]').map((p) => p.textContent), ["does this on its own", "asks first", "asks first"]);
  await t.click('[data-t="top-routine"][data-routine="purchase-routing"]');
  assert.equal(t.$('[data-t="tab"][data-tab="routines"]').getAttribute("aria-selected"), "true");
  assert.ok(t.$('[data-t="routines"]'));
  assert.equal(t.$('[data-t="insights"]'), null);
  const focused = t.$$('[data-t="routine-card"]').filter((c) => c.getAttribute("data-focused") === "true");
  assert.deepEqual(focused.map((c) => c.getAttribute("data-routine")), ["purchase-routing"]);
  assert.equal(focused[0].getAttribute("aria-current"), "true");
  assert.ok(t.doc.scrolled.includes(t.$('[data-t="routine-card"][data-routine="purchase-routing"]')));
  assert.equal(win.location.hash, "#routines/purchase-routing");
  await t.click('[data-t="tab"][data-tab="insights"]');
  assert.equal(win.location.hash, "#insights");
});

test("a deep link #routines/<id> opens that routine on load", async () => {
  const win = { location: { hash: "#routines/log-new-orders" }, history: { replaceState() {} }, addEventListener() {} };
  const t = await setup({ win });
  assert.equal(t.$('[data-t="tab"][data-tab="routines"]').getAttribute("aria-selected"), "true");
  assert.equal(t.$('[data-t="routine-card"][data-focused="true"]').getAttribute("data-routine"), "log-new-orders");
});

test("morning / end-of-day line sits beside Pip, quietly, with a toggle (no dialogs)", async () => {
  const morning = await setup({ now: NOON });
  assert.ok(morning.$('[data-t="pip"]'), "German Shepherd Pip is on the screen");
  assert.equal(morning.$('[data-t="pip"]').getAttribute("data-mascot"), "idle");
  assert.match(morning.text('[data-t="pip-line"]'), /^Good morning\. Yesterday I did 4 tasks/);
  assert.equal(morning.$('[data-t="pip-line"]').getAttribute("data-mode"), "morning");
  await morning.click('[data-t="line-mode"][data-mode="day"]');
  assert.match(morning.text('[data-t="pip-line"]'), /^Today: 6 done, 3 without asking, about 17 min saved/);
  assert.equal(morning.$('[data-t="pip"]').getAttribute("data-mascot"), "done");
  assert.equal(morning.$('[data-t="line-mode"][data-mode="day"]').getAttribute("aria-pressed"), "true");
  const evening = await setup({ now: EVENING });
  assert.equal(evening.$('[data-t="pip-line"]').getAttribute("data-mode"), "day", "after 14:00 the end-of-day line is the default");
  assert.ok(!/\b(alert|confirm|prompt)\(/.test(SRC), "no blocking dialogs");
  assert.ok(!/aria-live["']?\s*[:,]\s*["']assertive|role["']?\s*[:,]\s*["']alert/.test(SRC), "nothing shouts");
});

test("live morning_line() / day_summary() text replaces the simulation and drops the simulated label", async () => {
  const f = fakeFetch({ "GET /api/v1/stats?period=today": LIVE_STATS, "GET /api/v1/morning-line": "Morning! 3 things waiting.", "GET /api/v1/day-summary": { summary: "Good evening: all quiet." }, "GET /api/v1/routines": [], "GET /api/v1/learned": [] });
  const t = await setup({ mode: "live", fetchImpl: f });
  assert.equal(t.text('[data-t="pip-line"]'), "Morning! 3 things waiting.");
  await t.click('[data-t="line-mode"][data-mode="day"]');
  assert.equal(t.text('[data-t="pip-line"]'), "Good evening: all quiet.");
  assert.equal(t.$$('[data-t="pip-line-card"] [data-t="source"]').length, 0);
});

test("a failing backend in live mode shows an honest empty state, not fake numbers", async () => {
  const t = await setup({ mode: "live", fetchImpl: fakeFetch({}, { network: true }) });
  assert.match(t.text('[data-t="stats-error"]'), /backend didn't answer/);
  assert.equal(t.$('[data-t="hero"]'), null);
});

// ------------------------------------------------------------------ DOM: Routines
async function toRoutines(opts) { const t = await setup(opts); await t.click('[data-t="tab"][data-tab="routines"]'); return t; }

test("Routines: every card is one plain sentence; suggested routines say 'new, asks first'", async () => {
  const t = await toRoutines();
  const cards = t.$$('[data-t="routine-card"]');
  assert.equal(cards.length, 4);
  assert.equal(t.text('[data-t="routine-card"][data-routine="invoice-follow-up"] [data-t="sentence"]'), "When a customer names a payment date → set a follow-up for the next workday. Ask me first: off.");
  assert.match(t.text('[data-t="routine-card"][data-routine="log-new-orders"] [data-t="sentence"]'), /Ask me first: on\.$/);
  const sug = t.$('[data-t="routine-card"][data-routine="suggested-chase-shipping"]');
  assert.equal(sug.querySelector('[data-t="badge-new"]').textContent, "new, asks first");
  assert.equal(sug.querySelector('[data-t="mode-pill"]'), null);
  assert.equal(t.$$('[data-t="badge-new"]').length, 1);
  assert.match(t.text('[data-t="routines"]'), /Nothing is sent without your Confirm & Send/);
});

test("sentence edit: type, preview diff + impact, Confirm applies it", async () => {
  const t = await toRoutines();
  const card = '[data-t="routine-card"][data-routine="invoice-follow-up"] ';
  t.$(card + '[data-t="edit-input"]').type("also do this for part payments");
  await t.click(card + '[data-act="preview"]');
  assert.ok(t.$(card + '[data-t="preview"]'));
  assert.match(t.text(card + '[data-t="diff-before"]'), /Now.*When a customer names a payment date → set a follow-up for the next workday\. Ask me first: off\./);
  assert.match(t.text(card + '[data-t="diff-after"]'), /After.*\(also for part payments\)/);
  assert.equal(t.text(card + '[data-t="impact"]'), "This would have changed 2 of your last 10 cases.");
  assert.equal(t.$$(card + '[data-t="change"]').length, 1);
  assert.deepEqual(t.$$(card + '[data-t="preview"] button').map((b) => b.textContent), ["Confirm", "Cancel"]);
  // nothing changed until Confirm
  assert.doesNotMatch(t.text(card + '[data-t="sentence"]'), /part payments/);
  await t.click(card + '[data-act="confirm-edit"]');
  assert.match(t.text(card + '[data-t="sentence"]'), /\(also for part payments\)/);
  assert.equal(t.$(card + '[data-t="preview"]'), null);
  assert.equal(t.text(card + ".ver"), "v4");
  assert.match(t.text('[data-t="notice-visible"]'), /Saved: Invoice follow-up is now version 4/);
  assert.match(t.text('[data-t="notice-visible"]'), /Simulated/);
  assert.equal(t.$(card + '[data-t="edit-input"]').value, "", "the draft is cleared after saving");
});

test("sentence edit: Cancel leaves everything as it was; Enter previews; unreadable sentences get a hint", async () => {
  const t = await toRoutines();
  const card = '[data-t="routine-card"][data-routine="log-new-orders"] ';
  const before = t.text(card + '[data-t="sentence"]');
  const input = t.$(card + '[data-t="edit-input"]');
  input.type("also do this for missing details");
  input.press("Enter"); await tick();
  assert.match(t.text(card + '[data-t="impact"]'), /2 of your last 10/);
  await t.click(card + '[data-act="cancel-edit"]');
  assert.equal(t.$(card + '[data-t="preview"]'), null);
  assert.equal(t.text(card + '[data-t="sentence"]'), before);
  t.$(card + '[data-t="edit-input"]').type("do something smart");
  await t.click(card + '[data-act="preview"]');
  assert.match(t.text(card + '[data-t="preview-error"]'), /I didn't understand that/);
  assert.equal(t.$(card + '[data-act="confirm-edit"]'), null, "no Confirm for a sentence Pip can't read");
});

test("ask-first can be turned on/off by sentence and the status pill (and Insights) follow", async () => {
  const t = await toRoutines();
  const card = '[data-t="routine-card"][data-routine="invoice-follow-up"] ';
  t.$(card + '[data-t="edit-input"]').type("ask me first: on");
  await t.click(card + '[data-act="preview"]');
  assert.equal(t.text(card + '[data-t="impact"]'), "This would have changed 4 of your last 10 cases.");
  await t.click(card + '[data-act="confirm-edit"]');
  assert.equal(t.text(card + '[data-t="mode-pill"]'), "asks first");
  await t.click('[data-t="tab"][data-tab="insights"]');
  assert.deepEqual(t.$$('[data-t="top-routine"] [data-t="mode-pill"]').map((p) => p.textContent), ["asks first", "asks first", "asks first"]);
});

test("a new (suggested) routine refuses to stop asking first", async () => {
  const t = await toRoutines();
  const card = '[data-t="routine-card"][data-routine="suggested-chase-shipping"] ';
  t.$(card + '[data-t="edit-input"]').type("ask me first: off");
  await t.click(card + '[data-act="preview"]');
  assert.match(t.text(card + '[data-t="preview-error"]'), /new, so Pip keeps asking first/);
});

test("learned items: each has a working Undo (outcome undo_learning in live mode)", async () => {
  const f = fakeFetch({
    "GET /api/v1/routines": [{ id: "invoice-follow-up", title: "Invoice follow-up", version: 3, status: "active", trust: "ask_first", options_count: 6 }],
    "GET /api/v1/learned": [{ id: "L-live", name: "Replies like this mean quiet", routine_id: "invoice-follow-up", learned_from: "demo-02", status: "active" }],
    "GET /api/v1/stats?period=today": LIVE_STATS, "POST /api/v1/outcome": { ok: true },
  });
  const t = await toRoutines({ mode: "live", fetchImpl: f });
  const item = '[data-t="learned-item"][data-learned="L-live"] ';
  assert.equal(t.text(item + ".txt"), "Replies like this mean quiet");
  await t.click(item + '[data-act="undo-learned"]');
  const post = f.calls.find((c) => c.key === "POST /api/v1/outcome");
  assert.equal(post.body.kind, "undo_learning"); assert.equal(post.body.learned_id, "L-live");
  assert.deepEqual(validateDef(SCHEMAS, "OutcomeEvent", post.body), []);
  assert.equal(t.$(item).getAttribute("data-status"), "undone");
  assert.equal(t.$(item + '[data-act="undo-learned"]'), null);
  assert.equal(t.text(item + ".was"), "Undone");
  assert.match(t.text('[data-t="notice-visible"]'), /^Undone: Replies like this mean quiet/);
});

test("offline: Undo on a learned item marks it undone and says so quietly", async () => {
  const t = await toRoutines();
  const item = '[data-t="learned-item"][data-learned="L-2"] ';
  assert.equal(t.$$('[data-act="undo-learned"]').length, 3);
  await t.click(item + '[data-act="undo-learned"]');
  assert.equal(t.$(item).getAttribute("data-status"), "undone");
  assert.equal(t.$$('[data-act="undo-learned"]').length, 2);
});

test("Delete asks once, Keep backs out, Yes removes the card and everything tied to it", async () => {
  const t = await toRoutines();
  const card = '[data-t="routine-card"][data-routine="invoice-follow-up"] ';
  await t.click(card + '[data-act="delete"]');
  assert.match(t.text(card + '[data-t="delete-confirm"]'), /Delete “Invoice follow-up”\?/);
  assert.equal(t.$$('[data-t="routine-card"]').length, 4);
  await t.click(card + '[data-act="keep"]');
  assert.equal(t.$(card + '[data-t="delete-confirm"]'), null); assert.equal(t.$$('[data-t="routine-card"]').length, 4);
  await t.click(card + '[data-act="delete"]'); await t.click(card + '[data-act="confirm-delete"]');
  assert.equal(t.$$('[data-t="routine-card"]').length, 3);
  assert.equal(t.$(card), null);
  assert.equal(t.$$('[data-t="question"]').length, 0, "its questions go with it");
  assert.match(t.text('[data-t="notice-visible"]'), /^Deleted: Invoice follow-up\./);
  await t.click('[data-t="tab"][data-tab="insights"]');
  assert.equal(t.$$('[data-t="top-routine"]').length, 3, "Insights still lists past runs of the stats period");
});

test("deleting the suggested routine removes it cleanly", async () => {
  const t = await toRoutines();
  const card = '[data-t="routine-card"][data-routine="suggested-chase-shipping"] ';
  await t.click(card + '[data-act="delete"]'); await t.click(card + '[data-act="confirm-delete"]');
  assert.equal(t.$$('[data-t="badge-new"]').length, 0);
  assert.equal(t.$$('[data-t="routine-card"]').length, 3);
});

test("live delete posts to the backend; a failing backend leaves the card in place", async () => {
  const routes = { "GET /api/v1/routines": [{ id: "a", title: "A", version: 1, status: "active", trust: "ask_first", options_count: 1 }], "GET /api/v1/learned": [], "GET /api/v1/stats?period=today": LIVE_STATS };
  const ok = fakeFetch({ ...routes, "POST /api/v1/routines/a/delete": { ok: true } });
  const t = await toRoutines({ mode: "live", fetchImpl: ok });
  await t.click('[data-act="delete"]'); await t.click('[data-act="confirm-delete"]');
  assert.ok(ok.calls.some((c) => c.key === "POST /api/v1/routines/a/delete"));
  assert.equal(t.$$('[data-t="routine-card"]').length, 0);
  assert.ok(t.$('[data-t="routines-empty"]'));
  const bad = fakeFetch({ ...routes, "POST /api/v1/routines/a/delete": { __status: 500 } });
  const u = await toRoutines({ mode: "live", fetchImpl: bad });
  await u.click('[data-act="delete"]'); await u.click('[data-act="confirm-delete"]');
  assert.equal(u.$$('[data-t="routine-card"]').length, 1, "nothing deleted");
  assert.match(u.text('[data-t="notice-visible"]'), /Nothing was deleted/);
});

test("one quiet list for learning questions: Confirm learns it onto the routine, Dismiss drops it", async () => {
  const t = await toRoutines();
  assert.equal(t.$$('[data-t="questions"]').length, 1, "one list");
  assert.equal(t.$$('[data-t="question"]').length, QUESTIONS_SIM.length);
  assert.match(t.text('[data-t="questions"]'), /No pop-ups: questions wait here until you answer\./);
  assert.deepEqual(t.$$('[data-t="question"]')[0].querySelectorAll("button").map((b) => b.textContent), ["Confirm", "Dismiss"]);
  const learnedBefore = t.$$('[data-t="routine-card"][data-routine="invoice-follow-up"] [data-t="learned-item"]').length;
  await t.click('[data-t="question"][data-question="Q-1"] [data-act="confirm-question"]');
  assert.equal(t.$('[data-t="question"][data-question="Q-1"]'), null);
  const items = t.$$('[data-t="routine-card"][data-routine="invoice-follow-up"] [data-t="learned-item"]');
  assert.equal(items.length, learnedBefore + 1);
  assert.match(items[items.length - 1].textContent, /Stop drafting reminders for “next week” replies/);
  await t.click('[data-t="question"][data-question="Q-2"] [data-act="dismiss-question"]');
  assert.equal(t.$$('[data-t="question"]').length, 0);
  assert.equal(t.$('[data-t="questions"]'), null, "the list disappears when empty");
  assert.equal(t.$$('[data-t="routine-card"][data-routine="invoice-follow-up"] [data-t="learned-item"]').length, learnedBefore + 1, "dismissed ones are not learned");
});

test("live learning questions use outcome confirm_learning / undo_learning", async () => {
  const f = fakeFetch({
    "GET /api/v1/routines": [{ id: "invoice-follow-up", title: "Invoice follow-up", version: 1, status: "active", trust: "ask_first", options_count: 1 }],
    "GET /api/v1/learned": [{ id: "p1", name: "Stop drafting reminders for next week replies", routine_id: "invoice-follow-up", learned_from: "2 waves", status: "pending" }, { id: "p2", name: "Shift follow-ups two days", routine_id: "invoice-follow-up", learned_from: "2 notes", status: "pending" }],
    "GET /api/v1/stats?period=today": LIVE_STATS, "POST /api/v1/outcome": { ok: true },
  });
  const t = await toRoutines({ mode: "live", fetchImpl: f });
  assert.equal(t.$$('[data-t="question"]').length, 2);
  await t.click('[data-t="question"][data-question="p1"] [data-act="confirm-question"]');
  await t.click('[data-t="question"][data-question="p2"] [data-act="dismiss-question"]');
  const kinds = f.calls.filter((c) => c.key === "POST /api/v1/outcome").map((c) => [c.body.kind, c.body.learned_id]);
  assert.deepEqual(kinds, [["confirm_learning", "p1"], ["undo_learning", "p2"]]);
});

test("autonomous Done note: quiet bar 'Done: follow-up Mon 14 Dec · Undo' (not a dialog)", async () => {
  const t = await toRoutines();
  const bar = t.$('[data-t="done-note"]');
  assert.equal(bar.getAttribute("role"), "status"); assert.equal(bar.getAttribute("aria-live"), "polite");
  assert.equal(t.text('[data-t="done-note"] .txt'), "Done: follow-up Mon 14 Dec");
  assert.deepEqual(bar.querySelectorAll("button").map((b) => b.textContent), ["Undo"]);
  assert.match(bar.textContent, /example/, "marked as an example while simulated");
  await t.click('[data-act="undo-done"]');
  assert.equal(t.text('[data-t="done-note"] .txt'), "Undone: follow-up Mon 14 Dec");
  assert.equal(t.$('[data-act="undo-done"]'), null);
});

test("backend text is shown as text, never as markup", async () => {
  const evil = '<img src=x onerror=alert(1)>';
  const f = fakeFetch({ "GET /api/v1/routines": [{ id: "x", title: evil, version: 1, status: "active", trust: "ask_first", options_count: 1 }], "GET /api/v1/learned": [{ id: "l", name: evil, routine_id: "x", learned_from: "", status: "active" }], "GET /api/v1/stats?period=today": { ...LIVE_STATS, top_routines: [{ routine_id: "x", title: evil, runs: 1 }], held_back: { total: 1, reasons: [{ reason: evil, count: 1 }] } } });
  const t = await toRoutines({ mode: "live", fetchImpl: f });
  assert.equal(t.$$("img").length, 0);
  assert.equal(t.text('[data-t="routine-card"] h3'), evil);
  await t.click('[data-t="tab"][data-tab="insights"]');
  assert.equal(t.$$("img").length, 0);
  assert.match(t.text('[data-t="held-reason"]'), /<img src=x onerror=alert\(1\)>/i);
});

// ------------------------------------------------------------------ design system + isolation
test("design system: warm 5-colour palette, zero teal/blue/green, no innerHTML, shares pip.css", () => {
  const hexes = [...new Set((CSS.match(/#[0-9a-f]{6}\b|#[0-9a-f]{3}\b/gi) || []).map((h) => h.toLowerCase()))];
  assert.ok(hexes.length > 5);
  for (const h of hexes) {
    const full = h.length === 4 ? "#" + [...h.slice(1)].map((c) => c + c).join("") : h;
    const [r, g, b] = [1, 3, 5].map((i) => parseInt(full.slice(i, i + 2), 16));
    const max = Math.max(r, g, b), min = Math.min(r, g, b);
    if (max - min < 12) continue; // neutral
    assert.ok(r >= g && g >= b, h + " is not a warm (R>=G>=B) colour");
  }
  for (const needle of ["--pip-honey", "--pip-bronze", "--pip-butter", "--pip-ink", "--pip-bot"]) assert.ok(CSS.includes(needle), needle);
  assert.ok(!/teal|#3dd6b5|cyan/i.test(CSS.replace(/\/\*[\s\S]*?\*\//g, "") + SRC.replace(/\/\/.*$/gm, "") + HTML));
  assert.ok(!/\.innerHTML|insertAdjacentHTML|outerHTML|document\.write/.test(SRC));
  assert.match(HTML, /href="\.\/pip\.css"/); assert.match(HTML, /href="\.\/insights\.css"/); assert.match(HTML, /insights\.mjs/);
  assert.match(CSS, /prefers-reduced-motion/);
  assert.match(CSS, /max-width: 520px/);
});

test("Pip avatar IS the real German Shepherd mascot from pip-ui.mjs (shared shapes + palette, live spring motion attached)", () => {
  const ui = readFileSync(path.join(HERE, "pip-ui.mjs"), "utf8");
  for (const d of ["M3.5 19 C-0.5 9 1.5 -6 8.5 -20 C10.5 -22.5 13.5 -20 14.5 -17 C16.5 -9 21 -1.5 27 6.5 Z", "M8.5 9 C6.5 0 8 -9 10.5 -14.5 C13 -8.5 17 -3 21 2.5 C17 4.5 12.5 7 8.5 9 Z"]) assert.ok(ui.includes(d));
  for (const c of ["#b08734", "#3b2d03", "#6b4e08", "#f4d36b"]) assert.ok(ui.includes(c));
  assert.match(SRC, /import \{ buildMascot \} from "\.\/pip-ui\.mjs"/, "no second copy of the mascot");
  assert.match(SRC, /attachLivePip/, "the spring motion engine is attached to the avatar");
});
