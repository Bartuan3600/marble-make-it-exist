// Tests for the Pip New Routine builder + Trust Log. Run: node --test desktop/test_builder.mjs
// Pure logic (sentence reading, simulator, routine card, timeline) and the DOM renderer (driven through a tiny fake DOM, no browser needed).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

import {
  TODAY_ISO, EXISTING_IDS, SURFACES, ACTIONS, TRUST_LEVELS, PRESETS, FILTERS, TIMELINE_SIM, NAV_LINKS, MASCOT_FOR,
  nextWorkday, isWorkday, dateLabel, findDate, parseSentence, specFromSentence, applyPatch, defaultSpec, loadPreset, titleFor, sentenceOfSpec,
  simulate, pillView, offerText, expandPhrases, buildRoutineCard, validateCard, cardToJson, fileNameOf, routineId, slugify,
  cloneTimeline, filterEntries, summarize, undoEntry, dayGroups, sortTimeline, reasonLabel, lookVector, buildMascotDock, salto,
  createBuilderApp,
} from "./builder.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, "..");
const read = (f) => readFileSync(path.join(HERE, f), "utf8");
const SRC = read("builder.mjs"), CSS = read("builder.css"), HTML = read("builder.html");

// ------------------------------------------------------------------ tiny fake DOM (same approach as test_insights.mjs)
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
  press(key, extra = {}) { this.fire("keydown", { key, ...extra }); }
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
  querySelectorAll(sel) {
    const chain = sel.trim().split(/\s+/);
    return this.all().filter((el) => {
      if (!el.matches(chain[chain.length - 1])) return false;
      let anc = el.parent, i = chain.length - 2;
      while (i >= 0) { while (anc && !(anc.nodeType === 1 && anc.matches(chain[i]))) anc = anc.parent; if (!anc) return false; anc = anc.parent; i--; }
      return true;
    });
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
}
class FDoc {
  constructor() { this.activeElement = null; }
  createElement(t) { return new FEl(t, this); } createElementNS(_ns, t) { return new FEl(t, this); } createTextNode(t) { return new FText(t); }
}
const tick = async (n = 4) => { for (let i = 0; i < n; i++) await new Promise((r) => setTimeout(r, 0)); };

function fakeWin(extra = {}) {
  const timers = [], clip = [], urls = [], revoked = [];
  const win = {
    navigator: { clipboard: { writeText: async (t) => { clip.push(t); } } },
    Blob: class { constructor(parts, opts) { this.parts = parts; this.type = opts && opts.type; } },
    URL: { createObjectURL: (b) => { urls.push(b); return "blob:fake/" + urls.length; }, revokeObjectURL: (u) => revoked.push(u) },
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; }, clearTimeout() {},
    matchMedia: () => ({ matches: false }),
    alert() { throw new Error("alert() must never be used"); }, confirm() { throw new Error("confirm() must never be used"); }, prompt() { throw new Error("prompt() must never be used"); },
    ...extra,
  };
  return { win, timers, clip, urls, revoked };
}
function setup({ api = "mock", extra } = {}) {
  const doc = new FDoc(), root = doc.createElement("div"), fw = fakeWin(extra);
  const app = createBuilderApp({ doc, root, win: fw.win, params: new URLSearchParams("api=" + api) }).init();
  const $ = (s) => root.querySelector(s), $$ = (s) => root.querySelectorAll(s);
  const click = async (s, i = 0) => { const el = $$(s)[i]; assert.ok(el, "nothing matches " + s); el.click(); await tick(); };
  const text = (s) => { const el = $(s); assert.ok(el, "nothing matches " + s); return el.textContent; };
  const json = () => JSON.parse($('[data-t="json"]').textContent);
  return { doc, root, app, $, $$, click, text, json, ...fw };
}
const MAIL = () => loadPreset("mail-invoice-follow-up").spec;
const SENTENCE = "When in Outlook or Slack a customer mentions a payment date, schedule a follow-up for the next workday \u2014 ask me first";

// ------------------------------------------------------------------ sentence reading
test("parseSentence reads apps, trigger, action and trust from the example sentence", () => {
  const r = parseSentence(SENTENCE);
  assert.equal(r.ok, true);
  assert.deepEqual(r.patch.surfaces, ["mail", "slack"]);
  assert.deepEqual(r.patch.keywords, ["payment date"]);
  assert.equal(r.patch.action, "schedule_followup");
  assert.equal(r.patch.trust, "ask_first");
  assert.ok(r.understood.some((u) => /Slack/.test(u)));
});
test("parseSentence reads a guard after unless / don't / except", () => {
  assert.deepEqual(parseSentence("When in Mail a customer mentions a payment date, schedule a follow-up, unless they say already paid").patch.guards, ["already paid"]);
  assert.deepEqual(parseSentence("In Slack urgent vendor pings: route them to the Vendor desk queue, don't act if they say already resolved or fixed").patch.guards, ["already resolved", "fixed"]);
});
test("parseSentence picks Auto when sure only when the person says so", () => {
  assert.equal(parseSentence("In Excel log new order rows automatically").patch.trust, "auto_when_sure");
  assert.equal(parseSentence("In Excel log new order rows, ask me first").patch.trust, "ask_first");
  assert.equal(parseSentence("In Excel log new order rows").patch.trust, undefined);
});
test("parseSentence reads the queue name, case id prefixes and any-app", () => {
  const r = parseSentence("In any app, when INV- shows up, route it to the Finance queue");
  assert.deepEqual(r.patch.surfaces, ["any"]);
  assert.equal(r.patch.action, "route_queue");
  assert.equal(r.patch.queue, "Finance");
  assert.ok(r.patch.keywords.includes("INV-"));
});
test("parseSentence says what is wrong instead of guessing", () => {
  assert.equal(parseSentence("").ok, false);
  assert.match(parseSentence("   ").error, /Type one sentence/);
  assert.match(parseSentence("hmm, whatever you think").error, /couldn't find an app/);
});
test("specFromSentence fills a title unless the person typed one", () => {
  const a = specFromSentence(SENTENCE);
  assert.match(a.spec.title, /^Follow up when payment date/);
  const b = specFromSentence(SENTENCE, { ...defaultSpec(), title: "My own name", titleTouched: true });
  assert.equal(b.spec.title, "My own name");
  assert.equal(titleFor({ ...defaultSpec(), keywords: [] }), "My new routine");
});
test("the three starter presets load and read back to the same routine", () => {
  assert.deepEqual(PRESETS.map((p) => p.id), ["mail-invoice-follow-up", "slack-urgent-vendor", "excel-order-logger"]);
  assert.match(PRESETS.map((p) => p.label).join("|"), /Outlook.*Slack.*Excel/);
  for (const p of PRESETS) {
    const l = loadPreset(p.id), r = parseSentence(p.sentence);
    assert.equal(r.ok, true, p.id);
    assert.equal(r.patch.action, l.spec.action, p.id);
    assert.deepEqual(r.patch.surfaces, l.spec.surfaces, p.id);
    assert.deepEqual(r.patch.guards, l.spec.guards, p.id);
    assert.equal(l.spec.trust, "ask_first");
    assert.ok(l.sample.length > 3);
  }
  assert.equal(loadPreset("nope"), null);
});
test("sentenceOfSpec writes one plain sentence ending in the Ask me first flag", () => {
  const s = sentenceOfSpec(MAIL());
  assert.match(s, /^When in Mail a message mentions payment date, follow up or INV- \(unless it says already paid\) \u2192 set a follow-up for the next workday\. Ask me first: on\.$/);
  assert.match(sentenceOfSpec({ ...MAIL(), trust: "auto_when_sure" }), /Ask me first: off\.$/);
});

// ------------------------------------------------------------------ dates
test("nextWorkday skips weekends and the 24-26 Dec, 31 Dec and 1 Jan breaks", () => {
  assert.equal(nextWorkday("2026-12-11"), "2026-12-14");
  assert.equal(nextWorkday("2026-12-18"), "2026-12-21");
  assert.equal(nextWorkday("2026-12-23"), "2026-12-28");
  assert.equal(nextWorkday("2026-12-30"), "2027-01-04");
  assert.equal(isWorkday("2026-12-25"), false);
  assert.equal(dateLabel("2026-12-14"), "Mon 14 Dec");
});
test("findDate reads explicit days, tomorrow, weekdays and 'in N days'", () => {
  assert.equal(findDate("We will pay on 18 December").iso, "2026-12-18");
  assert.equal(findDate("Payment on Dec 21st").iso, "2026-12-21");
  assert.equal(findDate("We'll wire it next Tuesday").iso, "2026-12-15");
  assert.equal(findDate("tomorrow morning").iso, "2026-12-12");
  assert.equal(findDate("the day after tomorrow").iso, "2026-12-13");
  assert.equal(findDate("on 4 January").iso, "2027-01-04", "early next year is not in the past");
  assert.equal(findDate("on 30 February"), null);
  assert.equal(findDate("in 2 weeks").iso, "2026-12-25");
  assert.equal(findDate("We paid yesterday"), null);
});

// ------------------------------------------------------------------ live simulator
test("simulator: a named day makes Pip offer a follow-up on the next workday", () => {
  const s = simulate(MAIL(), "We'll wire it next Tuesday", { app: "mail" });
  assert.equal(s.kind, "offer");
  assert.equal(s.text, "Follow up Wed 16 Dec");
  assert.equal(s.mode, "ask");
  assert.match(s.why, /Tue 15 Dec/);
});
test("simulator: 'already paid' is held back with the guard named", () => {
  const s = simulate(MAIL(), "We already paid this yesterday", { app: "mail" });
  assert.equal(s.kind, "held_back");
  assert.equal(s.guard, "already paid");
  assert.equal(s.note, "matches guard \u201Calready paid\u201D");
});
test("simulator: a negated guard ('not paid yet') does not hold Pip back", () => {
  const s = simulate(MAIL(), "We have not paid yet, we will pay on 18 December.", { app: "mail" });
  assert.equal(s.kind, "offer");
  assert.equal(s.followup.iso, "2026-12-21");
});
test("simulator: quiet cases come with a plain reason", () => {
  assert.equal(simulate(MAIL(), "   ").kind, "idle");
  assert.equal(simulate({ ...MAIL(), keywords: [] }, "hello").reason, "no_trigger_words");
  assert.equal(simulate(MAIL(), "Hello, thanks for your message").reason, "no_trigger_match");
  assert.equal(simulate(MAIL(), "INV-204 follow up please").reason, "no_date_found");
  assert.equal(simulate(MAIL(), "We will pay on 3 December", { app: "mail" }).reason, "date_in_past");
  assert.equal(simulate(MAIL(), "We'll wire it next Tuesday", { app: "slack" }).reason, "app_not_watched");
  assert.equal(simulate({ ...MAIL(), surfaces: ["any"] }, "We'll wire it next Tuesday", { app: "slack" }).kind, "offer");
});
test("simulator: Auto when sure shows a Done note with Undo, but drafts never run alone", () => {
  const auto = simulate({ ...MAIL(), trust: "auto_when_sure" }, "We'll wire it next Tuesday");
  assert.equal(auto.mode, "auto");
  const v = pillView({ ...MAIL(), trust: "auto_when_sure" }, auto);
  assert.equal(v.tone, "done"); assert.match(v.text, /^Done: Follow up Wed 16 Dec$/); assert.deepEqual(v.buttons.map((b) => b.id), ["undo"]);
  const draft = simulate({ ...MAIL(), action: "draft_reply", trust: "auto_when_sure" }, "INV-204 follow up please");
  assert.equal(draft.mode, "ask");
  assert.equal(draft.text, "Draft reply INV-204");
  assert.equal(pillView({ ...MAIL(), action: "draft_reply" }, draft).buttons[0].label, "Open draft");
});
test("simulator: route and log offers name the queue and the case", () => {
  const slack = loadPreset("slack-urgent-vendor").spec, excel = loadPreset("excel-order-logger").spec;
  assert.equal(simulate(slack, "URGENT: vendor says P-104 ships late", { app: "slack" }).text, "Vendor desk for P-104");
  assert.equal(simulate(excel, "O-1042 new order, Acme GmbH", { app: "excel" }).text, "Mark O-1042 logged");
  assert.equal(simulate(excel, "O-1042 new order, already logged", { app: "excel" }).kind, "held_back");
  assert.ok(offerText({ ...slack, queue: "A".repeat(80) }, { caseId: "P-104" }).length <= 48);
});
test("pillView: preview, offer, quiet, ran and waved-off states", () => {
  const spec = MAIL();
  const p = pillView(spec, null);
  assert.deepEqual([p.tone, p.text, p.hint, p.badge], ["preview", "Follow up Mon 14 Dec", "\u2325\u2192", "Asks first"]);
  const offer = simulate(spec, "We'll wire it next Tuesday");
  assert.equal(pillView(spec, offer).tone, "offer");
  assert.equal(pillView(spec, offer, "ran").text, "Done: Follow up Wed 16 Dec");
  assert.equal(pillView(spec, offer, "dismissed").buttons.length, 0);
  const held = pillView(spec, simulate(spec, "already paid"));
  assert.equal(held.tone, "quiet"); assert.match(held.text, /^Staying quiet: matches guard \u201Calready paid\u201D$/);
  assert.equal(pillView({ ...spec, trust: "auto_when_sure" }, null).tone, "preview");
});
test("expandPhrases keeps the word and adds the phrases the shipped card uses", () => {
  assert.ok(expandPhrases("payment date").includes("will pay"));
  assert.deepEqual(expandPhrases("Urgent"), ["urgent"]);
});

// ------------------------------------------------------------------ routines/*.json card
test("card is a schema_version 1 draft with every field the README lists", () => {
  const c = buildRoutineCard(MAIL());
  for (const k of ["schema_version", "id", "version", "title", "status", "confirmed_by_user", "trust", "where", "options"]) assert.ok(k in c, k);
  assert.equal(c.schema_version, 1); assert.equal(c.version, 1); assert.equal(c.status, "draft"); assert.equal(c.confirmed_by_user, false); assert.equal(c.trust, "ask_first");
  assert.deepEqual(c.where.surfaces, ["desktop"]); assert.deepEqual(c.where.signals.apps, ["Mail", "Outlook"]);
  assert.equal(c.where.case_id_pattern, "\\bINV-\\d+\\b");
  assert.ok(c.options.at(-1).catch_all && c.options.at(-1).action.type === "none");
  assert.ok(c.options.every((o) => o.catch_all || o.cues));
  assert.deepEqual(JSON.parse(cardToJson(c)), c);
  assert.equal(fileNameOf(c), c.id + ".json");
  assert.deepEqual(validateCard(c), []);
});
test("the guard becomes a never_if on the main option AND a higher-precedence stay-quiet option", () => {
  const c = buildRoutineCard(MAIL());
  const main = c.options.find((o) => o.id === "follow_up_on_date"), stop = c.options.find((o) => o.id === "stay_quiet");
  assert.ok(main.cues.never_if.includes("already paid"));
  assert.ok(stop.precedence > main.precedence);
  assert.equal(stop.action.type, "none"); assert.equal(stop.action.silent_reason, "guard_already_paid");
  assert.ok(main.cues.any.includes("will pay"));
  assert.deepEqual(main.cues.facts, [{ fact: "payment_date", is: "present" }]);
  assert.equal(buildRoutineCard({ ...MAIL(), guards: [] }).options.some((o) => o.id === "stay_quiet"), false);
});
test("Auto when sure stays ask_first in the draft file (cards.py needs confirmed_by_user for auto) and says so in notes", () => {
  const c = buildRoutineCard({ ...MAIL(), trust: "auto_when_sure" });
  assert.equal(c.trust, "ask_first"); assert.equal(c.confirmed_by_user, false);
  assert.match(c.notes, /auto_when_sure/);
  assert.deepEqual(validateCard(c), []);
  assert.ok(validateCard({ ...c, trust: "auto_when_sure" }).some((e) => /auto_when_sure needs confirmed_by_user/.test(e)));
});
test("every preset x action x trust x guard x app mix builds a valid card", () => {
  let n = 0;
  for (const p of PRESETS) for (const a of ACTIONS) for (const t of TRUST_LEVELS) for (const g of [true, false]) for (const surfaces of [["browser"], ["mail", "slack"], ["any"]]) {
    const l = loadPreset(p.id), c = buildRoutineCard({ ...l.spec, action: a.id, trust: t.id, guards: g ? l.spec.guards : [], surfaces });
    assert.deepEqual(validateCard(c), [], p.id + "/" + a.id); n++;
  }
  assert.equal(n, 3 * 4 * 2 * 2 * 3);
});
test("validateCard catches broken cards the way cards.py would", () => {
  const ok = () => structuredClone(buildRoutineCard(MAIL()));
  assert.ok(validateCard({ ...ok(), status: "active" }).some((e) => /must be confirmed/.test(e)));
  assert.ok(validateCard({ ...ok(), schema_version: 2 }).length);
  const noCatch = ok(); noCatch.options.pop(); assert.ok(validateCard(noCatch).some((e) => /catch-all/.test(e)));
  const badPill = ok(); badPill.options[1].pill = "x".repeat(60); assert.ok(validateCard(badPill).some((e) => /48/.test(e)));
  const draft = buildRoutineCard({ ...MAIL(), action: "draft_reply" }); draft.limits.confirm_before_sending = false;
  assert.ok(validateCard(draft).some((e) => /confirm_before_sending/.test(e)));
  assert.ok(validateCard({ ...ok(), extra: 1 }).some((e) => /unknown field/.test(e)));
});
test("routine ids are slugs, never collide with shipped cards, and match the real routines folder", () => {
  assert.equal(slugify("Follow up: Fern & Co!"), "follow-up-fern-co");
  assert.ok(slugify("a ".repeat(60)).length <= 48);
  assert.equal(routineId({ title: "Invoice follow-up" }), "invoice-follow-up-custom");
  assert.equal(routineId({ title: "" }), "custom-routine");
  const files = readdirSync(path.join(REPO, "backend", "recall", "routines")).filter((f) => f.endsWith(".json")).map((f) => f.replace(/\.json$/, ""));
  for (const id of EXISTING_IDS) assert.ok(files.includes(id), id);
});
test("the same cards pass the real validate_card in Python when python3 is available", (t) => {
  const py = spawnSync("python3", ["--version"]);
  if (py.status !== 0) return t.skip("python3 not installed");
  const cards = [];
  for (const p of PRESETS) for (const a of ACTIONS) cards.push(buildRoutineCard({ ...loadPreset(p.id).spec, action: a.id }));
  const code = "import json,sys\nfrom backend.recall.cards import validate_card\nfor c in json.load(sys.stdin): validate_card(c)\nprint('ok')";
  const r = spawnSync("python3", ["-c", code], { cwd: REPO, input: JSON.stringify(cards), encoding: "utf8" });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ok/);
});

// ------------------------------------------------------------------ Trust Log
test("timeline mixes acted and stayed-quiet moments, newest first", () => {
  const list = cloneTimeline();
  assert.ok(list.length >= 9);
  assert.ok(list.some((e) => e.kind === "acted") && list.some((e) => e.kind === "quiet"));
  const titles = list.map((e) => e.title).join("\n");
  for (const t of ["Follow-up scheduled Mon 14 Dec for INV-204", "Draft saved for INV-118", "Purchase P-104 routed to Finance", "INV-209 \u2014 stayed quiet: customer said \u201Calready paid\u201D", "Slack DM \u2014 stayed quiet: you were actively typing", "P-105 \u2014 stayed quiet: amount above budget threshold"]) assert.match(titles, new RegExp(t.replace(/[.*+?^$()|[\]{}\\]/g, "\\$&")));
  const sorted = sortTimeline(list).map((e) => e.at);
  assert.deepEqual(sorted, [...sorted].sort().reverse());
  assert.ok(list.filter((e) => e.kind === "quiet").every((e) => e.reason && reasonLabel(e.reason)));
});
test("filters: All, Acted, Stayed quiet, Undone with live counts", () => {
  const list = cloneTimeline(), s = summarize(list);
  assert.deepEqual(FILTERS.map((f) => f.id), ["all", "acted", "quiet", "undone"]);
  assert.equal(filterEntries(list, "all").length, s.all);
  assert.ok(filterEntries(list, "acted").every((e) => e.kind === "acted" && !e.undone));
  assert.ok(filterEntries(list, "quiet").every((e) => e.kind === "quiet"));
  assert.ok(filterEntries(list, "undone").every((e) => e.undone));
  assert.equal(s.acted + s.quiet + s.undone, s.all);
  assert.match(s.text, /acted \u00B7 \d+ stayed quiet \u00B7 \d+ undone/);
});
test("1-click undo moves an entry from Acted to Undone, once, and never for quiet moments", () => {
  const list = cloneTimeline(), before = summarize(list);
  const r = undoEntry(list, "t-07");
  assert.equal(r.ok, true); assert.match(r.message, /^Undone: The follow-up for INV-204/);
  const after = summarize(list);
  assert.equal(after.acted, before.acted - 1); assert.equal(after.undone, before.undone + 1); assert.equal(after.quiet, before.quiet);
  assert.ok(filterEntries(list, "undone").some((e) => e.id === "t-07"));
  assert.equal(undoEntry(list, "t-07").ok, false);
  assert.match(undoEntry(list, "t-06").error, /stayed quiet/);
  assert.equal(undoEntry(list, "zzz").ok, false);
});
test("the simulation data is not mutated by undo (fresh clone per screen)", () => {
  const a = cloneTimeline(); undoEntry(a, "t-01");
  assert.equal(TIMELINE_SIM.find((e) => e.id === "t-01").undone, false);
  assert.equal(cloneTimeline().find((e) => e.id === "t-01").undone, false);
});
test("dayGroups names Today and Yesterday", () => {
  const g = dayGroups(sortTimeline(cloneTimeline()), TODAY_ISO);
  assert.deepEqual(g.map((x) => x.label), ["Today", "Yesterday"]);
  assert.equal(reasonLabel("payment_already_made"), "says already paid");
  assert.equal(reasonLabel(""), "no reason given");
});

// ------------------------------------------------------------------ Pip mascot
test("lookVector points the eyes at the pointer and clamps", () => {
  const rect = { left: 100, top: 100, width: 56, height: 56 };
  assert.deepEqual(lookVector(rect, 128, 128), { x: 0, y: 0 });
  assert.equal(lookVector(rect, 5000, 128).x, 1);
  assert.equal(lookVector(rect, -5000, 5000).x, -1);
  assert.equal(lookVector(rect, 128, 5000).y, 1);
  assert.ok(lookVector(rect, 200, 128).x > 0);
});
test("the mascot has ears, eyes, nose, Lupe and Brille in the approved warm colors", () => {
  const doc = new FDoc(), { dock, mascot } = buildMascotDock(doc, "peek");
  assert.equal(dock.getAttribute("data-mascot"), "peek");
  for (const sel of [".ear.l", ".ear.r", ".eye.l", ".eye.r", ".nose", ".acc.lupe", ".acc.brille"]) assert.ok(dock.querySelector(sel), sel);
  assert.equal(mascot.getAttribute("aria-label"), "Pip, the German Shepherd");
  const fills = new Set(dock.all().flatMap((n) => [n.getAttribute("fill"), n.getAttribute("stroke"), n.getAttribute("stop-color")]).filter((v) => v && v.startsWith("#")));
  for (const f of fills) assert.ok(["#b08734", "#3b2d03", "#6b4e08", "#f4d36b", "#d9b04a", "#ffffff", "#fff", "#f5efa6"].includes(f), f);
  assert.deepEqual(MASCOT_FOR, { builder: "peek", log: "working", saved: "done" });
});
test("salto starts a flip on the mascot, and is skipped for reduced motion", () => {
  const calls = [];
  const m = { animate: (k, o) => { calls.push([k.length, o.duration]); } };
  assert.equal(salto(m, { matchMedia: () => ({ matches: false }) }), true);
  assert.ok(calls[0][0] >= 4);
  assert.equal(salto(m, { matchMedia: () => ({ matches: true }) }), false);
  assert.equal(salto({}, null), false);
});

// ------------------------------------------------------------------ DOM: New Routine tab
test("renders the stage (Pip + pill), the two tabs, the nav links and the ?api=mock badge", () => {
  const { $, $$, text } = setup();
  assert.ok($('[data-t="stage"] [data-t="pip"]'));
  assert.equal($('[data-t="pip"]').getAttribute("data-mascot"), "peek");
  assert.equal(text('[data-t="pill-text"]'), "Follow up Wed 16 Dec"); // the first preset ships with its sample message
  assert.deepEqual($$('[data-t="tab"]').map((t) => t.textContent), ["New Routine", "Trust Log"]);
  assert.equal($('[data-t="tab"][data-tab="builder"]').getAttribute("aria-selected"), "true");
  assert.deepEqual($$('[data-t="nav-link"]').map((a) => a.getAttribute("href")), NAV_LINKS.map(([h]) => h + "?api=mock"));
  assert.deepEqual(NAV_LINKS.map(([h]) => h), ["insights.html", "pip-demo.html", "onboarding.html"]);
  assert.match(text('[data-t="api-badge"]'), /^\?api=mock/);
  assert.equal($$('[data-t="surface"]').length, SURFACES.length);
});
test("with an empty test box the pill previews how the routine will look", async () => {
  const { $, text, root } = setup();
  $('[data-t="sample"]').type(""); await tick();
  assert.equal(text('[data-t="pill-text"]'), "Follow up Mon 14 Dec");
  assert.equal($('[data-t="pill"]').getAttribute("data-tone"), "preview");
  assert.match(text('[data-t="pill-sub"]'), /Preview/);
  assert.ok(root.querySelector('[data-t="pill-btn"][data-action="run"]'));
});
test("preset buttons load the sentence, the controls, the JSON and the pill", async () => {
  const { $, $$, click, text, json } = setup();
  await click('[data-t="preset"][data-preset="slack-urgent-vendor"]');
  assert.match($('[data-t="sentence"]').value, /^When in Slack a vendor writes urgent or asap/);
  assert.equal($('[data-t="surface"][data-surface="slack"]').getAttribute("aria-pressed"), "true");
  assert.equal($('[data-t="surface"][data-surface="mail"]').getAttribute("aria-pressed"), "false");
  assert.equal($('[data-t="action"][data-action="route_queue"]').getAttribute("aria-pressed"), "true");
  assert.equal(json().options.find((o) => o.id === "route_to_queue").action.queue, "Vendor desk");
  assert.equal(text('[data-t="pill-text"]'), "Vendor desk for P-104");
  assert.equal($$('[data-t="preset"]').filter((b) => b.getAttribute("aria-pressed") === "true").length, 1);
  assert.match(text('[data-t="notice-visible"]'), /Loaded the preset/);
});
test("quick mode: typing a sentence and pressing the button fills the controls", async () => {
  const { $, click, json, text } = setup();
  $('[data-t="sentence"]').type(SENTENCE);
  await click('[data-act="read-sentence"]');
  assert.equal($('[data-t="surface"][data-surface="slack"]').getAttribute("aria-pressed"), "true");
  assert.equal($('[data-t="surface"][data-surface="mail"]').getAttribute("aria-pressed"), "true");
  assert.deepEqual(json().where.signals.apps, ["Mail", "Outlook", "Slack"]);
  assert.ok($('[data-t="understood"]'));
  assert.match(text('[data-t="spec-sentence"]'), /mentions payment date/);
  // Ctrl+Enter does the same, and a hopeless sentence shows a calm message, not a popup
  const ta = $('[data-t="sentence"]'); ta.type("whatever"); ta.press("Enter", { ctrlKey: true }); await tick();
  assert.match(text('[data-t="sentence-error"]'), /couldn't find an app/);
});
test("structured controls: app chips, keyword and guard chips, action, queue and trust", async () => {
  const { $, $$, click, json, text } = setup();
  await click('[data-t="surface"][data-surface="browser"]');
  assert.deepEqual(json().where.surfaces, ["desktop", "browser"]);
  await click('[data-t="surface"][data-surface="mail"]');
  await click('[data-t="surface"][data-surface="browser"]'); // last app can't be removed
  assert.match(text('[data-t="notice-visible"]'), /at least one app/);
  assert.equal(json().where.workflow_hint !== undefined, true);
  const word = (sel, w) => $$(sel).find((c) => c.getAttribute("data-word") === w);
  word('[data-t="keyword-chip"]', "payment date").click(); await tick();
  assert.equal(Boolean(word('[data-t="keyword-chip"]', "payment date")), false);
  assert.ok(word('[data-t="keyword-suggest"]', "payment date"));
  word('[data-t="keyword-suggest"]', "payment date").click(); await tick();
  $('[data-t="keyword-input"]').type("urgent"); $('[data-t="keyword-input"]').press("Enter"); await tick();
  assert.ok(json().where.signals.text.includes("urgent"));
  $('[data-t="guard-input"]').type("refunded"); await click('[data-act="add-guard"]');
  assert.ok(json().options.find((o) => o.id === "stay_quiet").cues.any.includes("refunded"));
  await click('[data-t="action"][data-action="route_queue"]');
  $('[data-t="queue-input"]').type("Finance"); await tick();
  assert.equal(json().options.find((o) => o.id === "route_to_queue").action.queue, "Finance");
  assert.equal($$('[data-t="action"]').length, 4);
});
test("trust toggle: Ask me first by default; Auto when sure previews a Done note but saves ask_first", async () => {
  const { $, click, json, text } = setup();
  assert.equal($('[data-t="trust-btn"][data-trust="ask_first"]').getAttribute("aria-pressed"), "true");
  await click('[data-t="trust-btn"][data-trust="auto_when_sure"]');
  assert.match(text('[data-t="pill-text"]'), /^Done: Follow up/);
  assert.equal(json().trust, "ask_first");
  assert.match(json().notes, /auto_when_sure/);
  assert.match($('[data-t="trust"]').textContent, /saved as ask_first until you confirm/);
});
test("test box: 'already paid' shows the calm held-back note on the pill, a wire date shows the offer", async () => {
  const { $, click, text, root } = setup();
  $('[data-t="sample"]').type("We already paid this yesterday"); await tick();
  assert.equal($('[data-t="sim-result"]').getAttribute("data-kind"), "held_back");
  assert.match(text('[data-t="sim-result"]'), /Held back: matches guard \u201Calready paid\u201D/);
  assert.equal($('[data-t="pill"]').getAttribute("data-tone"), "quiet");
  assert.match(text('[data-t="pill-text"]'), /Staying quiet: matches guard/);
  $('[data-t="sample"]').type("We'll wire it next Tuesday"); await tick();
  assert.equal($('[data-t="sim-result"]').getAttribute("data-kind"), "offer");
  assert.equal($('[data-t="pill"]').getAttribute("data-tone"), "offer");
  assert.equal(text('[data-t="pill-text"]'), "Follow up Wed 16 Dec");
  assert.ok(root.querySelector('[data-t="pill-btn"][data-action="run"]'));
  await click('[data-t="sample-chip"]', 0);
  assert.equal($('[data-t="sim-result"]').getAttribute("data-kind"), "held_back");
  await click('[data-t="sample-app"][data-app="mail"]');
});
test("pill buttons: Run turns into Done + Undo and makes Pip hop; Not now is calm", async () => {
  const { $, click, text, timers } = setup();
  const flips = []; $('[data-t="mascot"]').animate = (k) => flips.push(k);
  $('[data-t="sample"]').type("We'll wire it next Tuesday"); await tick();
  await click('[data-t="pill-btn"][data-action="run"]');
  assert.match(text('[data-t="pill-text"]'), /^Done: Follow up Wed 16 Dec$/);
  assert.equal($('[data-t="pip"]').getAttribute("data-mascot"), "done");
  assert.equal(flips.length, 1);
  timers.at(-1).fn(); // the hop ends, back to the Lupe
  assert.equal($('[data-t="pip"]').getAttribute("data-mascot"), "peek");
  await click('[data-t="pill-btn"][data-action="undo"]');
  assert.match(text('[data-t="pill-text"]'), /^Follow up Wed 16 Dec$/);
  await click('[data-t="pill-btn"][data-action="dismiss"]');
  assert.match(text('[data-t="pill-text"]'), /not now/i);
});
test("Copy JSON puts the valid card on the clipboard and Pip does a salto", async () => {
  const { $, click, clip, text } = setup();
  const flips = []; $('[data-t="mascot"]').animate = (k) => flips.push(k);
  await click('[data-act="copy-json"]');
  assert.equal(clip.length, 1);
  const c = JSON.parse(clip[0]);
  assert.equal(c.schema_version, 1); assert.equal(c.status, "draft"); assert.equal(c.confirmed_by_user, false); assert.deepEqual(validateCard(c), []);
  assert.match(text('[data-t="notice-visible"]'), new RegExp("^Copied routines/" + c.id));
  assert.equal(flips.length, 1);
  assert.equal($('[data-t="pip"]').getAttribute("data-mascot"), "done");
});
test("Copy JSON without a clipboard says so, no popup", async () => {
  const { click, text } = setup({ extra: { navigator: {} } });
  await click('[data-act="copy-json"]');
  assert.match(text('[data-t="notice-visible"]'), /Couldn't reach the clipboard/);
});
test("Download <id>.json builds a Blob link named after the routine id", async () => {
  const { $, click, urls, revoked, timers, json, text } = setup();
  const name = json().id + ".json";
  assert.equal($('[data-act="download"]').textContent, "Download " + name);
  await click('[data-act="download"]');
  assert.equal(urls.length, 1);
  assert.equal(JSON.parse(urls[0].parts[0]).id, json().id);
  assert.equal(urls[0].type, "application/json");
  assert.match(text('[data-t="notice-visible"]'), new RegExp("Downloaded " + name));
  timers.filter((t) => t.ms === 1000).forEach((t) => t.fn());
  assert.deepEqual(revoked, ["blob:fake/1"]);
});
test("the JSON panel shows the schema check and the draft flags", () => {
  const { text, $ } = setup();
  assert.match(text('[data-t="schema-badge"]'), /schema_version 1 \u00B7 valid/);
  assert.match($('[data-t="output"]').textContent, /status: draft/);
  assert.match($('[data-t="output"]').textContent, /confirmed_by_user: false/);
  const j = text('[data-t="json"]');
  assert.match(j, /"schema_version": 1/); assert.match(j, /"status": "draft"/);
});

// ------------------------------------------------------------------ DOM: Trust Log tab
test("Trust Log tab: Brille on, all entries, summary counts, no undo on quiet moments", async () => {
  const { $, $$, click, text } = setup();
  await click('[data-t="tab"][data-tab="log"]');
  assert.equal($('[data-t="pip"]').getAttribute("data-mascot"), "working");
  assert.equal($('[data-t="tab"][data-tab="log"]').getAttribute("aria-selected"), "true");
  assert.equal($$('[data-t="entry"]').length, TIMELINE_SIM.length);
  assert.match(text('[data-t="pill-text"]'), /Reviewing the Trust Log/);
  const s = summarize(TIMELINE_SIM);
  assert.deepEqual($$('[data-t="sum-num"]').map((n) => n.textContent), [s.acted, s.quiet, s.undone].map(String));
  const quiet = $$('[data-t="entry"][data-kind="quiet"]');
  assert.ok(quiet.length >= 3);
  for (const q of quiet) { assert.equal(q.querySelectorAll('[data-act="undo"]').length, 0); assert.equal(q.querySelectorAll('[data-t="reason-badge"]').length, 1); }
  assert.match($('[data-t="entry"][data-id="t-06"]').textContent, /says already paid/);
  assert.equal($$('[data-t="day"]').length, 2);
});
test("Trust Log filters show the right rows and live counts", async () => {
  const { $$, click } = setup();
  await click('[data-t="tab"][data-tab="log"]');
  const s = summarize(TIMELINE_SIM);
  assert.deepEqual($$('[data-t="filter"]').map((b) => b.textContent), ["All (" + s.all + ")", "Acted (" + s.acted + ")", "Stayed quiet (" + s.quiet + ")", "Undone (" + s.undone + ")"]);
  await click('[data-t="filter"][data-filter="quiet"]');
  assert.equal($$('[data-t="entry"]').length, s.quiet);
  assert.ok($$('[data-t="entry"]').every((e) => e.getAttribute("data-kind") === "quiet"));
  await click('[data-t="filter"][data-filter="acted"]');
  assert.equal($$('[data-t="entry"]').length, s.acted);
  await click('[data-t="filter"][data-filter="undone"]');
  assert.equal($$('[data-t="entry"]').length, s.undone);
  assert.equal($$('[data-t="filter"]').filter((b) => b.getAttribute("aria-pressed") === "true").length, 1);
});
test("1-click Undo updates the row live and shows a quiet strip (no alert, no confirm)", async () => {
  const { $, $$, click, text } = setup();
  await click('[data-t="tab"][data-tab="log"]');
  const before = $$('[data-act="undo"]').length;
  await click('[data-act="undo"][data-id="t-07"]');
  assert.equal($('[data-t="entry"][data-id="t-07"]').getAttribute("data-undone"), "true");
  assert.equal($('[data-t="entry"][data-id="t-07"]').querySelectorAll('[data-act="undo"]').length, 0);
  assert.equal($$('[data-act="undo"]').length, before - 1);
  const strip = $('[data-t="undo-strip"]');
  assert.equal(strip.getAttribute("role"), "status");
  assert.match(strip.textContent, /Undone: The follow-up for INV-204 was removed/);
  assert.match(text('[data-t="pill-text"]'), /^Undone: The follow-up for INV-204/);
  const s = summarize(TIMELINE_SIM);
  assert.equal($('[data-t="filter"][data-filter="undone"]').textContent, "Undone (" + (s.undone + 1) + ")");
  await click('[data-t="filter"][data-filter="undone"]');
  assert.equal($$('[data-t="entry"]').length, s.undone + 1);
  await click('[data-act="dismiss-strip"]');
  assert.equal($('[data-t="undo-strip"]'), null);
});
test("switching tabs keeps the builder state and the same Pip", async () => {
  const { $, click } = setup();
  const pip = $('[data-t="pip"]');
  $('[data-t="sample"]').type("We already paid this yesterday"); await tick();
  await click('[data-t="tab"][data-tab="log"]');
  assert.equal($('[data-t="pip"]'), pip);
  await click('[data-t="tab"][data-tab="builder"]');
  assert.equal($('[data-t="sample"]').value, "We already paid this yesterday");
  assert.equal($('[data-t="pip"]').getAttribute("data-mascot"), "peek");
});
test("pointer movement sets the eye-tracking variables on Pip", () => {
  const vars = {};
  const { $, app } = setup();
  const m = $('[data-t="mascot"]');
  m.style = { setProperty: (k, v) => { vars[k] = v; } };
  m.getBoundingClientRect = () => ({ left: 0, top: 0, width: 56, height: 56 });
  app.onPointer({ clientX: 128, clientY: 28 });
  assert.ok(Number(vars["--pip-look-x"]) > 0.3);
  assert.equal(Number(vars["--pip-look-y"]), 0);
});
test("accessibility: every button is type=button, every field has a label, tabs and groups are named", () => {
  const { root, $$ } = setup();
  const labels = new Set(root.all().filter((n) => n.tag === "label").map((n) => n.getAttribute("for")));
  for (const b of root.all().filter((n) => n.tag === "button")) assert.equal(b.getAttribute("type"), "button", b.textContent);
  for (const f of root.all().filter((n) => ["input", "textarea"].includes(n.tag))) assert.ok(f.getAttribute("aria-label") || labels.has(f.getAttribute("id")), "unlabelled " + f.tag + " " + f.getAttribute("data-t"));
  assert.equal($$('[role="tablist"]').length, 1);
  for (const g of $$('[role="group"]')) assert.ok(g.getAttribute("aria-label"));
  assert.ok(root.querySelector('[role="status"]'));
});

// ------------------------------------------------------------------ static checks on the 3 files
test("safe DOM only: no raw-markup sinks, no eval, no blocking popups", () => {
  for (const [name, src] of [["builder.mjs", SRC], ["builder.html", HTML], ["builder.css", CSS]]) {
    assert.doesNotMatch(src, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(|new Function\(/, name);
    assert.doesNotMatch(src, /\b(?:window\.)?(?:alert|confirm|prompt)\(/, name);
  }
});
function hueOf(hex) {
  const h = hex.length === 4 ? "#" + [...hex.slice(1)].map((c) => c + c).join("") : hex;
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);
  const mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn;
  if (d < 0.04) return { hue: null, sat: 0 };
  let hue = mx === r ? ((g - b) / d) % 6 : mx === g ? (b - r) / d + 2 : (r - g) / d + 4;
  hue = (hue * 60 + 360) % 360;
  return { hue, sat: d / (1 - Math.abs(mx + mn - 1) || 1) };
}
test("palette: only warm hues (no teal, blue, cyan or green) in CSS, JS and HTML", () => {
  for (const [name, src] of [["builder.css", CSS], ["builder.mjs", SRC], ["builder.html", HTML]]) {
    const hexes = [...new Set(src.match(/#[0-9a-fA-F]{6}\b|#[0-9a-fA-F]{3}\b/g) || [])];
    assert.ok(name === "builder.html" || hexes.length > 3, name + " should use hex colors");
    for (const hex of hexes) { const { hue, sat } = hueOf(hex); if (hue !== null && sat > 0.08) assert.ok(hue <= 70 || hue >= 330, name + " has a cool color " + hex + " (hue " + Math.round(hue) + ")"); }
    for (const m of src.matchAll(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/g)) {
      const hex = "#" + [m[1], m[2], m[3]].map((v) => Number(v).toString(16).padStart(2, "0")).join("");
      const { hue, sat } = hueOf(hex); if (hue !== null && sat > 0.08) assert.ok(hue <= 70 || hue >= 330, name + " rgb " + m[0] + " is cool");
    }
    assert.doesNotMatch(src, /\b(teal|cyan|blue|green|aqua|turquoise|navy|indigo|azure|mint|emerald|violet|purple)\b/i, name);
    assert.doesNotMatch(src, /\bhsla?\(/i, name);
  }
});
test("the five approved colors are all used", () => {
  const all = (CSS + SRC).toLowerCase();
  for (const c of ["#f4d36b", "#b08734", "#6b4e08", "#f5efa6", "#3b2d03"]) assert.ok(all.includes(c) || CSS.includes("var(--pip-"), c);
  assert.match(CSS, /var\(--pip-honey\)/); assert.match(CSS, /var\(--pip-bronze\)/); assert.match(CSS, /var\(--pip-butter\)/); assert.match(CSS, /var\(--pip-ink\)/); assert.match(CSS, /var\(--pip-bot\)/);
});
test("builder.html links the shared Soft Ambient CSS, boots builder.mjs and explains ?api=mock", () => {
  assert.match(HTML, /href="\.\/pip\.css"/); assert.match(HTML, /href="\.\/insights\.css"/); assert.match(HTML, /href="\.\/builder\.css"/);
  assert.match(HTML, /import \{ mountBuilder \} from "\.\/builder\.mjs"/);
  assert.match(HTML, /\?api=mock/); assert.match(HTML, /<noscript>/); assert.match(HTML, /lang="en"/);
  for (const href of ["insights.html", "pip-demo.html", "onboarding.html"]) assert.match(SRC, new RegExp(href.replace(".", "\\.")));
});
test("builder.css respects reduced motion and never sets position fixed on content", () => {
  assert.match(CSS, /prefers-reduced-motion: reduce/);
  assert.doesNotMatch(CSS, /position:\s*fixed/);
});
