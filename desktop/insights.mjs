// Pip "Insights" + "Routines" screens (Issue #42, Kai's comments 7636590613 + 7636918151).
// Standalone: pure data/logic first (no DOM, unit-tested in test_insights.mjs), DOM renderer at the bottom.
// Style: Soft Ambient Companion (variant 4) — tokens + German Shepherd Pip come from pip.css.
//
// Data sources (per feature, never silently faked):
//   live      -> the Pip backend answered
//   mock      -> offline simulation, ALWAYS labelled "simulated" in the UI (numbers are demo data, not real activity)
// Endpoints used. Checked against origin/main (2b70bf5): contracts/openapi.yaml lists GET /routines, GET /learned, POST /outcome
// (confirm_learning / undo_learning) and POST /undo, but backend/api/server.py serves none of the routines/learned/stats routes yet
// (they answer 404 "Unknown route") and #55 (stats / morning_line / day_summary) is not merged. So today every call below falls back,
// per feature, to the labelled simulation; the moment a route answers, that feature switches to live data by itself.
//   GET  /api/v1/stats?period=today|7d|30d              stats(period)                      (#55, proposed shape)
//   GET  /api/v1/morning-line, /api/v1/day-summary      morning_line(), day_summary()      (#55, proposed shape)
//   GET  /api/v1/routines, /api/v1/learned              list_routines, pending_learning    (contract)
//   POST /api/v1/routines/{id}/edit {sentence, dry_run} update_routine (dry_run = preview) (proposed)
//   POST /api/v1/routines/{id}/delete                   delete_routine                     (proposed)
//   POST /api/v1/outcome {kind: confirm_learning|undo_learning, learned_id}                (contract)
//   POST /api/v1/undo {undo_token}                                                         (contract)

import { buildMascot } from "./pip-ui.mjs";
import { attachLivePip, mountLivePip } from "./pip-live.mjs";

export const PERIODS = Object.freeze([
  { id: "today", label: "Today" },
  { id: "7d", label: "7 days" },
  { id: "30d", label: "30 days" },
]);
export const DEFAULT_BASE_URL = "http://127.0.0.1:8000";
export const SESSION_ID = "insights-ui";

// ---------------------------------------------------------------------------------------------
// Offline simulation data. Routine ids / titles / trust / learned_from mirror backend/recall/routines/*.json.
// Counts are DEMO numbers (simulated); they are consistent with each other (sums add up) but not real activity.
// invoice-follow-up is shown as "does this on its own" (ask first: off) as the demo state Kai described.
// ---------------------------------------------------------------------------------------------
const MINUTES_EACH = { "invoice-follow-up": 3, "log-new-orders": 2, "purchase-routing": 4 };
const STATS_SIM = {
  today: { runs: { "invoice-follow-up": [3, 3], "log-new-orders": [2, 0], "purchase-routing": [1, 0] }, undo: 0, held: { payment_already_made: 1, user_typing: 1 } },
  "7d": { runs: { "invoice-follow-up": [14, 11], "log-new-orders": [9, 0], "purchase-routing": [5, 0] }, undo: 2, held: { payment_already_made: 3, user_typing: 2, conflict: 1, reply_not_visible: 1 } },
  "30d": { runs: { "invoice-follow-up": [52, 41], "log-new-orders": [38, 0], "purchase-routing": [17, 0] }, undo: 5, held: { payment_already_made: 9, user_typing: 6, no_option_fits: 3, conflict: 2, reply_not_visible: 1 } },
};
const STREAK_SIM = 5;
const YESTERDAY_SIM = { tasks: 4, auto: 3, held: 1 };
const TITLES = { "invoice-follow-up": "Invoice follow-up", "log-new-orders": "Log new orders", "purchase-routing": "Route a purchase request" };

const HELD_LABELS = {
  payment_already_made: "says already paid",
  user_typing: "you were typing",
  conflict: "two rules disagreed",
  no_option_fits: "nothing matched",
  reply_not_visible: "the reply wasn't visible",
  not_a_payment_reply: "no payment promise in the reply",
  waved_off: "you waved it off earlier",
};
/** Human wording for a backend silent_reason / held_back_reason key ("payment_already_made" -> "says already paid"). */
export function reasonLabel(key) {
  const k = String(key ?? "").trim();
  if (!k) return "no reason given";
  if (HELD_LABELS[k]) return HELD_LABELS[k];
  return k.replace(/[_-]+/g, " ").toLowerCase();
}

const num = (v) => (Number.isFinite(Number(v)) && Number(v) >= 0 ? Math.round(Number(v)) : 0);
const plural = (n, one, many) => n + " " + (n === 1 ? one : many);

/** Offline stats(period) in the same shape the UI expects from #55. Marked simulated by the API layer. */
export function simulatedStats(period) {
  const sim = STATS_SIM[period] || STATS_SIM.today;
  const entries = Object.entries(sim.runs).map(([id, [runs, auto]]) => ({ routine_id: id, title: TITLES[id] || id, runs, auto_runs: auto, minutes_each: MINUTES_EACH[id] || 3 }));
  const tasks = entries.reduce((a, e) => a + e.runs, 0);
  const auto = entries.reduce((a, e) => a + e.auto_runs, 0);
  const minutes = entries.reduce((a, e) => a + e.runs * e.minutes_each, 0);
  const heldReasons = Object.entries(sim.held).map(([reason, count]) => ({ reason, count }));
  return {
    period, tasks_done: tasks, done_without_asking: auto, minutes_saved: minutes,
    minutes_method: { entries: entries.map((e) => ({ title: e.title, runs: e.runs, minutes_each: e.minutes_each })), total: minutes },
    day_streak: STREAK_SIM, undo_count: sim.undo,
    held_back: { total: heldReasons.reduce((a, r) => a + r.count, 0), reasons: heldReasons },
    top_routines: entries.map((e) => ({ routine_id: e.routine_id, title: e.title, runs: e.runs, mode: e.auto_runs > 0 && e.auto_runs === e.runs ? "auto" : "ask_first" })).sort((a, b) => b.runs - a.runs),
  };
}

/** Turns a backend stats payload (or the simulation) into one safe, complete shape. Throws on non-objects. */
export function normalizeStats(raw, period) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new Error("stats: expected an object");
  const m = raw.minutes_method ?? raw.minutes_saved_method ?? null;
  let method = null;
  if (typeof m === "string" && m.trim()) method = { text: m.trim(), entries: [] };
  else if (m && typeof m === "object") {
    const entries = (Array.isArray(m.entries) ? m.entries : []).map((e) => ({ title: String(e.title ?? e.routine ?? "Task"), runs: num(e.runs), minutes_each: Number(e.minutes_each) > 0 ? Number(e.minutes_each) : 0 }));
    method = { text: typeof m.text === "string" ? m.text : "", entries };
  }
  const held = raw.held_back && typeof raw.held_back === "object" ? raw.held_back : {};
  const reasons = (Array.isArray(held.reasons) ? held.reasons : []).map((r) => ({ reason: String(r.reason ?? r.key ?? ""), count: num(r.count) })).filter((r) => r.count > 0).sort((a, b) => b.count - a.count);
  const heldTotal = Number.isFinite(Number(held.total)) ? num(held.total) : reasons.reduce((a, r) => a + r.count, 0);
  const top = (Array.isArray(raw.top_routines) ? raw.top_routines : []).map((t) => ({
    routine_id: String(t.routine_id ?? t.id ?? ""), title: String(t.title ?? t.routine_id ?? "Routine"), runs: num(t.runs),
    mode: t.mode === "auto" || t.mode === "auto_when_sure" || t.trust === "auto_when_sure" ? "auto" : "ask_first",
  })).filter((t) => t.routine_id);
  return {
    period: raw.period || period,
    tasks_done: num(raw.tasks_done), done_without_asking: num(raw.done_without_asking), minutes_saved: num(raw.minutes_saved),
    minutes_method: method, day_streak: num(raw.day_streak), undo_count: num(raw.undo_count),
    held_back: { total: heldTotal, reasons }, top_routines: top,
  };
}

/** Text shown in the "minutes saved" hover/focus tooltip. */
export function minutesMethodText(stats) {
  const m = stats.minutes_method;
  if (!m || (!m.text && !m.entries.length)) return "How this is counted: the backend didn't send its method for this number.";
  const parts = [];
  if (m.entries.length) {
    parts.push("How this is counted: " + m.entries.map((e) => e.runs + " × " + e.title + " (" + e.minutes_each + " min each)").join(" + ") + " = " + stats.minutes_saved + " min.");
    parts.push("“min” is Pip's default estimate of how long you would take by hand. Waiting time is never counted.");
  }
  if (m.text) parts.push(m.text);
  return parts.join(" ");
}

export function simulatedMorningLine() {
  const y = YESTERDAY_SIM;
  return "Good morning. Yesterday I did " + plural(y.tasks, "task", "tasks") + ", " + y.auto + " without asking, and stayed quiet " + y.held + (y.held === 1 ? " time" : " times") + ".";
}
export function simulatedDaySummary() {
  const s = simulatedStats("today");
  return "Today: " + s.tasks_done + " done, " + s.done_without_asking + " without asking, about " + s.minutes_saved + " min saved. Undo pressed " + s.undo_count + "×; I stayed quiet " + s.held_back.total + "×.";
}
function lineFrom(raw) {
  const t = typeof raw === "string" ? raw : raw && typeof raw === "object" ? raw.line ?? raw.text ?? raw.summary : null;
  if (typeof t !== "string" || !t.trim()) throw new Error("line: empty");
  return t.trim().slice(0, 400);
}

// ---------------------------------------------------------------------------------------------
// Routines: plain sentences, sentence edits, impact on the last 10 cases (all pure + tested)
// ---------------------------------------------------------------------------------------------
const CASES_SIM = {
  "invoice-follow-up": [["INV-204", "names_date"], ["INV-317", "names_date"], ["INV-342", "already_paid"], ["INV-355", "part_payment"], ["INV-322", "asks_copy"], ["INV-388", "names_date"], ["INV-402", "part_payment"], ["INV-118", "no_timing"], ["INV-410", "dispute"], ["INV-950", "names_date"]],
  "log-new-orders": [["O-1041", "new_order"], ["O-1042", "new_order"], ["O-1043", "already_logged"], ["O-1044", "new_order"], ["O-1045", "missing_details"], ["O-1046", "new_order"], ["O-1047", "new_order"], ["O-1048", "missing_details"], ["O-1049", "already_logged"], ["O-1050", "new_order"]],
  "purchase-routing": [["P-101", "purchase"], ["P-102", "inactive_vendor"], ["P-103", "over_budget"], ["P-104", "inactive_vendor"], ["P-105", "purchase"], ["P-106", "purchase"], ["P-107", "over_budget"], ["P-108", "purchase"], ["P-109", "purchase"], ["P-110", "purchase"]],
  "suggested-chase-shipping": [["INV-501", "shipping_fee"], ["INV-502", "shipping_fee"], ["INV-503", "names_date"], ["INV-504", "no_timing"], ["INV-505", "shipping_fee"], ["INV-506", "already_paid"], ["INV-507", "names_date"], ["INV-508", "no_timing"], ["INV-509", "dispute"], ["INV-510", "names_date"]],
};
const TAGS = [
  { id: "part_payment", label: "part payments", re: /\b(part(ial)? payments?|part[- ]paid|instal+ments?|installments?)\b/i },
  { id: "dispute", label: "disputed invoices", re: /\b(disputes?|disputed|complaints?)\b/i },
  { id: "no_timing", label: "replies with no date", re: /\b(no date|without (a )?date|no timing)\b/i },
  { id: "vague_timing", label: "replies with a vague date", re: /\b(vague|next week|next month|no exact)\b/i },
  { id: "missing_details", label: "orders with missing details", re: /\b(missing details?|incomplete)\b/i },
  { id: "over_budget", label: "over-budget requests", re: /\b(over[- ]budget|above budget|too expensive)\b/i },
  { id: "inactive_vendor", label: "inactive vendors", re: /\b(inactive vendors?)\b/i },
  { id: "shipping_fee", label: "shipping fees", re: /\b(shipping|postage|freight)\b/i },
];
/** The kinds of cases a typed sentence can name. */
export function matchTag(text) { return TAGS.find((t) => t.re.test(String(text || ""))) || null; }
export const TAG_LABELS = Object.freeze(Object.fromEntries(TAGS.map((t) => [t.id, t.label])));

export const ROUTINES_SIM = Object.freeze([
  { id: "invoice-follow-up", title: "Invoice follow-up", version: 3, status: "active", trust: "auto_when_sure", suggested: false,
    rule: { trigger: "a customer names a payment date", action: "set a follow-up for the next workday", covers: ["names_date"], extras: [], excludes: [], askFirst: false },
    learned: [
      { id: "L-1", text: "Replies like “we paid this on Tuesday” mean: stay quiet", status: "active" },
      { id: "L-2", text: "Mention the late fee in reminder drafts", status: "active" },
    ] },
  { id: "log-new-orders", title: "Log new orders", version: 1, status: "active", trust: "ask_first", suggested: false,
    rule: { trigger: "a new order email arrives", action: "mark it as logged in the order sheet", covers: ["new_order"], extras: [], excludes: [], askFirst: true }, learned: [] },
  { id: "purchase-routing", title: "Route a purchase request", version: 2, status: "active", trust: "ask_first", suggested: false,
    rule: { trigger: "a purchase request comes in", action: "send it to the right review queue", covers: ["purchase", "over_budget", "inactive_vendor"], extras: [], excludes: [], askFirst: true },
    learned: [{ id: "L-3", text: "Inactive preferred vendors go to vendor review", status: "active" }] },
  { id: "suggested-chase-shipping", title: "Chase unpaid shipping fees", version: 1, status: "draft", trust: "ask_first", suggested: true,
    rule: { trigger: "a customer reply mentions unpaid shipping", action: "draft a reminder (you confirm before anything is sent)", covers: ["shipping_fee"], extras: [], excludes: [], askFirst: true }, learned: [] },
]);
export const QUESTIONS_SIM = Object.freeze([
  { id: "Q-1", routine_id: "invoice-follow-up", text: "Stop drafting reminders for “next week” replies?", detail: "You waved off the last 2 drafts for replies like this." },
  { id: "Q-2", routine_id: "invoice-follow-up", text: "Always shift follow-ups two days later?", detail: "You added “two days later” to the last 2 follow-ups." },
]);
export const DONE_NOTE_SIM = Object.freeze({ text: "Done: follow-up Mon 14 Dec", undo_token: "sim-undo-1", simulated: true });

const listJoin = (xs) => (xs.length <= 1 ? xs.join("") : xs.slice(0, -1).join(", ") + " and " + xs[xs.length - 1]);
/** The routine as ONE plain sentence for non-technical users. */
export function sentenceOf(r) {
  const x = r.rule;
  const scope = [];
  if (x.extras.length) scope.push("also for " + listJoin(x.extras.map((t) => TAG_LABELS[t] || t)));
  if (x.excludes.length) scope.push("not for " + listJoin(x.excludes.map((t) => TAG_LABELS[t] || t)));
  return "When " + x.trigger + (scope.length ? " (" + scope.join(", ") + ")" : "") + " → " + x.action + ". Ask me first: " + (x.askFirst ? "on" : "off") + ".";
}
/** Every simulation routine gets its sentence + a fresh copy. */
export function cloneRoutine(r) { const c = structuredClone(r); c.sentence = sentenceOf(c); return c; }

function coveredTags(rule) { return new Set([...rule.covers, ...rule.extras].filter((t) => !rule.excludes.includes(t))); }
function covers(rule, c) { const s = coveredTags(rule); return c.tags.some((t) => s.has(t)) && !c.tags.some((t) => rule.excludes.includes(t)); }
export function recentCases(routineId) { return (CASES_SIM[routineId] || []).map(([id, ...tags]) => ({ id, tags })); }

/** Reads a typed sentence. Returns {ok:true, ops} or {ok:false, error}. Never executes anything. */
export function parseEdit(sentence) {
  const s = String(sentence || "").trim().replace(/\s+/g, " ");
  if (!s) return { ok: false, error: "Type one sentence first, for example “also do this for part payments”." };
  const ops = [];
  let main = s, neg = "";
  const cut = s.search(/,?\s*(?:but\s+)?\b(?:not|except|skip|exclude)\b/i);
  if (cut >= 0) { main = s.slice(0, cut); neg = s.slice(cut).replace(/^,?\s*(?:but\s+)?(?:not|except|skip|exclude)\s*(?:for|when|on)?\s*/i, ""); }
  const off = /ask me first\s*[:=]?\s*off\b|(?:stop|no need to|without)\s+ask(?:ing)?(?:\s+me)?\b|don'?t ask me\b/i;
  const on = /ask me first\s*[:=]?\s*on\b|(?:always\s+)?ask me (?:first|before)\b/i;
  if (off.test(s)) ops.push({ op: "ask_first", value: false });
  else if (on.test(s)) ops.push({ op: "ask_first", value: true });
  const add = main.match(/\b(?:also|and)\s+(?:do this\s+)?(?:for|when|on|with)\s+(.+)$/i);
  if (add) {
    const tag = matchTag(add[1]);
    if (!tag) return { ok: false, error: "I couldn't tell which cases you mean by “" + add[1].trim() + "”. Try “part payments”, “disputed invoices” or “inactive vendors”." };
    ops.push({ op: "add_scope", tag: tag.id });
  }
  if (neg) {
    const tag = matchTag(neg);
    if (!tag) return { ok: false, error: "I couldn't tell which cases to leave out (“" + neg.trim() + "”). Try “not for disputed invoices”." };
    ops.push({ op: "remove_scope", tag: tag.id });
  }
  if (!ops.length) return { ok: false, error: "I didn't understand that. Try “also do this for part payments”, “not for disputed invoices” or “ask me first: off”." };
  return { ok: true, ops };
}

/** Pure: applies ops to a routine copy. Returns {ok, routine} or {ok:false, error}. */
export function applyOps(routine, ops) {
  const r = structuredClone(routine);
  const x = r.rule;
  for (const o of ops) {
    if (o.op === "ask_first") {
      if (!o.value && r.suggested) return { ok: false, error: "This routine is new, so Pip keeps asking first. Ask again once it has run a few times." };
      if (x.askFirst === o.value) return { ok: false, error: "Nothing to change: “Ask me first” is already " + (o.value ? "on" : "off") + "." };
      x.askFirst = o.value;
      r.trust = o.value ? "ask_first" : "auto_when_sure";
    } else if (o.op === "add_scope") {
      if (coveredTags(x).has(o.tag)) return { ok: false, error: "Nothing to change: this routine already covers " + (TAG_LABELS[o.tag] || o.tag) + "." };
      x.excludes = x.excludes.filter((t) => t !== o.tag);
      if (!x.covers.includes(o.tag) && !x.extras.includes(o.tag)) x.extras.push(o.tag);
    } else if (o.op === "remove_scope") {
      if (!coveredTags(x).has(o.tag)) return { ok: false, error: "Nothing to change: this routine doesn't cover " + (TAG_LABELS[o.tag] || o.tag) + " yet." };
      x.extras = x.extras.filter((t) => t !== o.tag);
      if (!x.excludes.includes(o.tag)) x.excludes.push(o.tag);
    }
  }
  r.version = (r.version || 1) + 1;
  r.sentence = sentenceOf(r);
  return { ok: true, routine: r };
}

/** Offline preview: parse -> diff -> how many of the last 10 cases would have gone differently. */
export function previewEdit(routine, sentence) {
  const parsed = parseEdit(sentence);
  if (!parsed.ok) return parsed;
  const applied = applyOps(routine, parsed.ops);
  if (!applied.ok) return applied;
  const cases = recentCases(routine.id);
  const changed = cases.filter((c) => {
    const before = covers(routine.rule, c), after = covers(applied.routine.rule, c);
    if (before !== after) return true;
    return before && routine.rule.askFirst !== applied.routine.rule.askFirst; // same case, but now runs without (or with) asking
  });
  const changes = parsed.ops.map((o) => o.op === "ask_first" ? "Ask me first: " + (routine.rule.askFirst ? "on" : "off") + " → " + (o.value ? "on" : "off")
    : o.op === "add_scope" ? "Also covers: " + (TAG_LABELS[o.tag] || o.tag) : "No longer covers: " + (TAG_LABELS[o.tag] || o.tag));
  const impact = { changed: changed.length, of: cases.length, case_ids: changed.map((c) => c.id) };
  return { ok: true, ops: parsed.ops, before: routine.sentence || sentenceOf(routine), after: applied.routine.sentence, changes, impact, impactText: impactText(impact), routine: applied.routine };
}
export function impactText(i) { return "This would have changed " + i.changed + " of your last " + i.of + " cases."; }

// ---------------------------------------------------------------------------------------------
// API layer: live fetch with a labelled offline fallback, per feature
// ---------------------------------------------------------------------------------------------
export function createInsightsApi(opts = {}) {
  const baseUrl = String(opts.baseUrl || DEFAULT_BASE_URL).replace(/\/+$/, "");
  const mode = ["mock", "live", "auto"].includes(opts.mode) ? opts.mode : "auto";
  const fetchImpl = opts.fetchImpl || (typeof fetch === "function" ? fetch.bind(globalThis) : null);
  const timeoutMs = opts.timeoutMs ?? 2500;
  let down = false; // sticky: the backend is unreachable (network error / timeout), stop retrying
  const api = { mode, sources: {}, baseUrl };
  const sim = { routines: ROUTINES_SIM.map(cloneRoutine), questions: QUESTIONS_SIM.map((q) => ({ ...q })), done: { ...DONE_NOTE_SIM } };

  async function http(method, path, body) {
    if (!fetchImpl) throw Object.assign(new Error("fetch unavailable"), { network: true });
    const ctrl = typeof AbortController === "function" ? new AbortController() : null;
    const t = ctrl ? setTimeout(() => ctrl.abort(), timeoutMs) : null;
    try {
      const res = await fetchImpl(baseUrl + path, { method, headers: body ? { "Content-Type": "application/json" } : undefined, body: body ? JSON.stringify(body) : undefined, signal: ctrl ? ctrl.signal : undefined });
      if (!res.ok) throw Object.assign(new Error("HTTP " + res.status + " on " + path), { status: res.status });
      return await res.json();
    } catch (e) {
      if (e && e.status === undefined) e.network = true;
      throw e;
    } finally { if (t) clearTimeout(t); }
  }
  /** feature: name for api.sources. liveFn returns data or throws; simFn returns the simulation. */
  async function route(feature, liveFn, simFn) {
    if (mode !== "mock" && !down) {
      try { const data = await liveFn(); api.sources[feature] = "live"; return { data, source: "live" }; }
      catch (e) {
        if (mode === "live") { api.sources[feature] = "error"; throw e; }
        if (e && e.network) down = true;
      }
    } else if (mode === "live") { throw new Error("Backend unreachable"); }
    api.sources[feature] = "mock";
    return { data: await simFn(), source: "mock" };
  }

  api.stats = (period) => route("stats", async () => normalizeStats(await http("GET", "/api/v1/stats?period=" + encodeURIComponent(period)), period), async () => normalizeStats(simulatedStats(period), period));
  api.morningLine = () => route("morning", async () => lineFrom(await http("GET", "/api/v1/morning-line")), async () => simulatedMorningLine());
  api.daySummary = () => route("day", async () => lineFrom(await http("GET", "/api/v1/day-summary")), async () => simulatedDaySummary());

  api.routines = () => route("routines", async () => {
    const [list, learned] = await Promise.all([http("GET", "/api/v1/routines"), http("GET", "/api/v1/learned").catch(() => [])]);
    return mergeLive(list, Array.isArray(learned) ? learned : []);
  }, async () => ({ routines: sim.routines.map((r) => structuredClone(r)), questions: sim.questions.map((q) => ({ ...q })), done: sim.done ? { ...sim.done } : null }));

  api.preview = (routine, sentence) => route("edit", async () => {
    const out = await http("POST", "/api/v1/routines/" + encodeURIComponent(routine.id) + "/edit", { sentence, dry_run: true });
    return normalizePreview(out, routine);
  }, async () => previewEdit(routine, sentence));

  api.update = (routine, sentence, preview) => route("edit", async () => {
    await http("POST", "/api/v1/routines/" + encodeURIComponent(routine.id) + "/edit", { sentence, dry_run: false });
    return { ok: true, routine: preview.routine };
  }, async () => { const i = sim.routines.findIndex((r) => r.id === routine.id); if (i >= 0) sim.routines[i] = structuredClone(preview.routine); return { ok: true, routine: preview.routine }; });

  api.remove = (routine) => route("delete", async () => { await http("POST", "/api/v1/routines/" + encodeURIComponent(routine.id) + "/delete", {}); return { ok: true }; },
    async () => { sim.routines = sim.routines.filter((r) => r.id !== routine.id); return { ok: true }; });

  const outcome = (kind, item) => ({ session_id: SESSION_ID, case_id: item.case_id || "-", kind, learned_id: item.id });
  api.confirmLearning = (item) => route("learning", async () => { await http("POST", "/api/v1/outcome", outcome("confirm_learning", item)); return { ok: true }; },
    async () => { sim.questions = sim.questions.filter((q) => q.id !== item.id); return { ok: true }; });
  api.undoLearning = (item) => route("learning", async () => { await http("POST", "/api/v1/outcome", outcome("undo_learning", item)); return { ok: true }; },
    async () => { sim.questions = sim.questions.filter((q) => q.id !== item.id); return { ok: true }; });
  api.undoDone = (note) => route("undo", async () => { await http("POST", "/api/v1/undo", { undo_token: note.undo_token }); return { ok: true }; }, async () => ({ ok: true }));
  return api;
}

/** GET /routines + /learned -> the UI shape. Known ids get their plain sentence, unknown ones a generic one. */
export function mergeLive(list, learned) {
  const known = new Map(ROUTINES_SIM.map((r) => [r.id, r]));
  const routines = (Array.isArray(list) ? list : []).filter((c) => c && c.id).map((c) => {
    const base = known.get(c.id);
    const askFirst = c.trust !== "auto_when_sure";
    const rule = base ? { ...structuredClone(base.rule), askFirst } : { trigger: "the “" + c.title + "” situation shows up", action: "do what this routine says", covers: [], extras: [], excludes: [], askFirst };
    const r = { id: String(c.id), title: String(c.title || c.id), version: num(c.version) || 1, status: String(c.status || "active"), trust: String(c.trust || "ask_first"), suggested: c.status === "draft", rule, learned: [] };
    r.sentence = sentenceOf(r);
    return r;
  });
  const questions = [];
  for (const it of learned) {
    if (!it || !it.id) continue;
    const r = routines.find((x) => x.id === it.routine_id);
    if (it.status === "pending") questions.push({ id: String(it.id), routine_id: String(it.routine_id || ""), text: String(it.name || "Learned item") + "?", detail: it.learned_from ? "Learned from " + it.learned_from : "" });
    else if (it.status === "active" && r) r.learned.push({ id: String(it.id), text: String(it.name), status: "active" });
  }
  return { routines, questions, done: null };
}
function normalizePreview(out, routine) {
  if (!out || typeof out !== "object") throw new Error("preview: expected an object");
  if (out.ok === false) return { ok: false, error: String(out.error || "Pip couldn't read that sentence.") };
  const impact = { changed: num(out.impact && out.impact.changed), of: num(out.impact && out.impact.of) || 10, case_ids: [] };
  const local = previewEdit(routine, out.sentence || "");
  return { ok: true, before: String(out.before || routine.sentence), after: String(out.after || ""), changes: Array.isArray(out.changes) ? out.changes.map(String) : [], impact, impactText: impactText(impact), routine: local.ok ? local.routine : routine };
}

// ---------------------------------------------------------------------------------------------
// DOM app (safe DOM only: textContent / createElement, never innerHTML)
// ---------------------------------------------------------------------------------------------
/** German Shepherd Pip: the real mascot from pip-ui.mjs (ears, face, Lupe + Brille). pip.css paints the [data-mascot] states;
 *  attachLivePip() (pip-live.mjs) adds the spring motion (eye tracking, ear twitch, salto) in a real browser. */
export function buildPipAvatar(doc, mascotState = "idle") {
  const wrap = doc.createElement("div");
  wrap.className = "pip-dock pip-inline ins-pip";
  wrap.setAttribute("data-mascot", mascotState);
  wrap.setAttribute("data-t", "pip");
  const row = doc.createElement("div"); row.className = "pip-row";
  const mascot = buildMascot(doc); mascot.setAttribute("role", "img"); mascot.setAttribute("aria-label", "Pip, the German Shepherd");
  row.append(mascot); wrap.append(row);
  return wrap;
}

function h(doc, tag, attrs, ...kids) {
  const n = doc.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k === "class") n.className = v;
    else if (k === "text") n.textContent = v;
    else if (k === "value") n.value = v;
    else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
    else n.setAttribute(k, v === true ? "" : String(v));
  }
  for (const kid of kids.flat()) if (kid != null && kid !== false) n.append(typeof kid === "string" ? doc.createTextNode(kid) : kid);
  return n;
}

export function createInsightsApp({ api, doc, root, win = null, now = () => new Date() }) {
  const state = {
    tab: "insights", period: "today", stats: null, statsSource: "mock", loadingStats: false, error: "",
    lineMode: now().getHours() < 14 ? "morning" : "day", lines: {}, tipOpen: false,
    routines: [], questions: [], routinesSource: "mock", done: null, doneUndone: false,
    focusRoutine: null, drafts: {}, previews: {}, deleting: null, notice: "", busy: {},
  };
  const app = { state, api };

  // One persistent, live Pip. Every render() moves it into the screen that shows it, so it never restarts: it keeps tracking the
  // mouse, and its accessory follows the screen: Normal (Insights) · Lupe (Routines) · Brille (an edit preview is open) · happy hop on the end-of-day line.
  let pipNode = null, pipLive = null, pipMood = null;
  const wantMood = () => state.tab === "insights"
    ? (state.lineMode === "day" ? "done" : "idle")
    : (Object.values(state.previews).some((p) => p && p.ok) ? "working" : "peek");
  function pipAvatar() {
    const mood = wantMood();
    if (!pipNode) {
      pipNode = buildPipAvatar(doc, mood);
      if (win && typeof win.requestAnimationFrame === "function" && pipNode.querySelector) {
        const row = pipNode.querySelector(".pip-row"), mascot = pipNode.querySelector(".pip-mascot");
        if (row && mascot) pipLive = attachLivePip({ dock: pipNode, row, mascot, doc, win, restOnSleep: true });
      }
    } else if (mood !== pipMood) {
      pipNode.setAttribute("data-mascot", mood);
      if (pipLive) { pipLive.state(mood); if (mood === "done") pipLive.salto(); }
    }
    pipMood = mood;
    return pipNode;
  }
  // The calm ambient bar: a warm floating pill with its own live Pip, docked at the bottom of every screen. It never disappears; it only changes its words.
  let barNode = null, barLive = null, barText = null, barMood = null;
  const BAR_TEXT = { idle: "Watching · ready", done: "Day wrapped up · nice work", peek: "Looking over your routines", working: "Reviewing a draft with you" };
  function ambientBar() {
    if (!(win && typeof win.requestAnimationFrame === "function")) return null;
    const mood = wantMood();
    if (!barNode) {
      barNode = h(doc, "div", { class: "pip-bar ins-bar", "data-t": "pip-bar" });
      barLive = mountLivePip(barNode, { doc, win, state: mood, watching: true, restOnSleep: true });
      barText = h(doc, "span", { class: "pip-text" });
      barNode.append(h(doc, "div", { class: "pip-pill", role: "status", "aria-live": "polite" }, barText));
    } else if (mood !== barMood) {
      barLive.state(mood);
      if (mood === "done") barLive.salto();
    }
    barMood = mood;
    barText.textContent = BAR_TEXT[mood] || BAR_TEXT.idle;
    return barNode;
  }
  const byId = (id) => state.routines.find((r) => r.id === id);
  const say = (t) => { state.notice = t; };

  function setHash() {
    if (!win || !win.location) return;
    const hash = state.tab === "insights" ? "#insights" : state.focusRoutine ? "#routines/" + state.focusRoutine : "#routines";
    if (win.location.hash !== hash) { try { win.history.replaceState(null, "", hash); } catch { win.location.hash = hash; } }
  }

  async function loadStats() {
    state.loadingStats = true; state.error = "";
    try { const { data, source } = await api.stats(state.period); state.stats = data; state.statsSource = source; }
    catch (e) { state.stats = null; state.error = "Pip's backend didn't answer, so there are no numbers to show yet."; }
    state.loadingStats = false;
  }
  async function loadLine(kind) {
    if (state.lines[kind]) return;
    try { const { data, source } = await (kind === "morning" ? api.morningLine() : api.daySummary()); state.lines[kind] = { text: data, source }; }
    catch { state.lines[kind] = { text: "", source: "error" }; }
  }
  async function loadRoutines() {
    try {
      const { data, source } = await api.routines();
      state.routines = data.routines; state.questions = data.questions; state.done = data.done; state.routinesSource = source;
    } catch { state.routines = []; state.questions = []; state.error = "Pip's backend didn't answer, so routines can't be listed."; }
  }

  app.init = async () => {
    if (win && win.location) {
      const m = /^#(insights|routines)(?:\/(.+))?$/.exec(win.location.hash || "");
      if (m) { state.tab = m[1]; state.focusRoutine = m[2] ? decodeURIComponent(m[2]) : null; }
    }
    await loadStats(); // first call probes the backend: when it is down, the rest goes straight to the labelled simulation
    await Promise.all([loadRoutines(), loadLine(state.lineMode)]);
    render();
    if (win && win.addEventListener) win.addEventListener("hashchange", () => {
      const m = /^#(insights|routines)(?:\/(.+))?$/.exec(win.location.hash || "");
      if (m && (m[1] !== state.tab || (m[2] || null) !== state.focusRoutine)) { state.tab = m[1]; state.focusRoutine = m[2] ? decodeURIComponent(m[2]) : null; render(); }
    });
    return app;
  };

  app.showTab = (tab) => { state.tab = tab; if (tab === "insights") state.focusRoutine = null; setHash(); render(); };
  app.setPeriod = async (period) => {
    if (!PERIODS.some((p) => p.id === period)) return;
    state.period = period; state.tipOpen = false; render();
    await loadStats(); render();
  };
  app.setLineMode = async (mode) => { state.lineMode = mode === "day" ? "day" : "morning"; await loadLine(state.lineMode); render(); };
  app.toggleTip = () => { state.tipOpen = !state.tipOpen; render(); };
  app.openRoutine = (id) => { state.tab = "routines"; state.focusRoutine = id; setHash(); render(); const card = root.querySelector('[data-t="routine-card"][data-routine="' + id + '"]'); if (card && card.scrollIntoView) card.scrollIntoView({ block: "center", behavior: "smooth" }); };

  app.setDraft = (id, text) => { state.drafts[id] = text; };
  app.preview = async (id) => {
    const r = byId(id); if (!r) return;
    state.busy[id] = true; delete state.previews[id]; render();
    try { const { data } = await api.preview(r, state.drafts[id] || ""); state.previews[id] = data; }
    catch { state.previews[id] = { ok: false, error: "Pip's backend didn't answer. Nothing was changed." }; }
    delete state.busy[id]; render();
  };
  app.cancelEdit = (id) => { delete state.previews[id]; render(); };
  app.confirmEdit = async (id) => {
    const r = byId(id), p = state.previews[id]; if (!r || !p || !p.ok) return;
    state.busy[id] = true; render();
    try {
      const { data, source } = await api.update(r, state.drafts[id] || "", p);
      const i = state.routines.findIndex((x) => x.id === id);
      state.routines[i] = data.routine;
      delete state.previews[id]; delete state.drafts[id];
      say("Saved: " + data.routine.title + " is now version " + data.routine.version + "." + (source === "mock" ? " (Simulated: the backend has no edit endpoint yet, so only this screen changed.)" : ""));
    } catch { say("Pip's backend didn't answer. Nothing was changed."); }
    delete state.busy[id]; render();
  };
  app.undoLearned = async (routineId, learnedId) => {
    const r = byId(routineId); const item = r && r.learned.find((l) => l.id === learnedId); if (!item) return;
    try { await api.undoLearning({ id: item.id }); item.status = "undone"; say("Undone: " + item.text); }
    catch { say("Pip's backend didn't answer. Nothing was undone."); }
    render();
  };
  app.confirmQuestion = async (qid) => {
    const q = state.questions.find((x) => x.id === qid); if (!q) return;
    try {
      await api.confirmLearning(q);
      state.questions = state.questions.filter((x) => x.id !== qid);
      const r = byId(q.routine_id);
      if (r) r.learned.push({ id: q.id, text: q.text.replace(/\?$/, ""), status: "active" });
      say("Learned: " + q.text.replace(/\?$/, ""));
    } catch { say("Pip's backend didn't answer. Nothing was learned."); }
    render();
  };
  app.dismissQuestion = async (qid) => {
    const q = state.questions.find((x) => x.id === qid); if (!q) return;
    try { await api.undoLearning(q); state.questions = state.questions.filter((x) => x.id !== qid); say("Dismissed: " + q.text); }
    catch { say("Pip's backend didn't answer. Nothing was dismissed."); }
    render();
  };
  app.askDelete = (id) => { state.deleting = id; render(); };
  app.keepRoutine = () => { state.deleting = null; render(); };
  app.deleteRoutine = async (id) => {
    const r = byId(id); if (!r) return;
    try {
      const { source } = await api.remove(r);
      state.routines = state.routines.filter((x) => x.id !== id);
      state.questions = state.questions.filter((q) => q.routine_id !== id);
      delete state.previews[id]; delete state.drafts[id];
      if (state.focusRoutine === id) state.focusRoutine = null;
      say("Deleted: " + r.title + "." + (source === "mock" ? " (Simulated: only this screen changed.)" : ""));
    } catch { say("Pip's backend didn't answer. Nothing was deleted."); }
    state.deleting = null; render();
  };
  app.undoDone = async () => {
    if (!state.done || state.doneUndone) return;
    try { await api.undoDone(state.done); state.doneUndone = true; say("Undone: " + state.done.text.replace(/^Done:\s*/, "")); }
    catch { say("Pip's backend didn't answer. Nothing was undone."); }
    render();
  };

  // ---------- render ----------
  const statNames = [
    ["tasks_done", "Tasks done", "all the tasks Pip finished"],
    ["done_without_asking", "Done without asking", "finished on its own, no question to you"],
    ["minutes_saved", "Minutes saved", "estimated time you didn't spend"],
    ["day_streak", "Day streak", "days in a row with at least one task"],
  ];
  const sourceChip = (source) => source === "live"
    ? h(doc, "span", { class: "chip live", "data-t": "source", "data-source": "live", text: "Live" })
    : h(doc, "span", { class: "chip sim", "data-t": "source", "data-source": "mock", title: "Offline demo numbers. Not real activity.", text: "Simulated demo data" });

  function renderInsights() {
    const s = state.stats;
    const wrap = h(doc, "section", { class: "screen", "data-t": "insights", "aria-labelledby": "ins-h" });
    wrap.append(h(doc, "div", { class: "screen-head" },
      h(doc, "div", {}, h(doc, "h1", { id: "ins-h", text: "Insights" }), h(doc, "p", { class: "sub", text: "What Pip did for you, and how much it kept to itself." })),
      h(doc, "div", { class: "seg", role: "group", "aria-label": "Period" },
        PERIODS.map((p) => h(doc, "button", { type: "button", class: "seg-btn", "data-t": "period", "data-period": p.id, "aria-pressed": state.period === p.id ? "true" : "false", onclick: () => app.setPeriod(p.id), text: p.label })))));

    // Pip + quiet line (no pop-ups: plain text next to the mascot)
    const line = state.lines[state.lineMode];
    wrap.append(h(doc, "div", { class: "card pip-card-row", "data-t": "pip-line-card" },
      pipAvatar(),
      h(doc, "div", { class: "pip-say" },
        h(doc, "div", { class: "lbl", text: state.lineMode === "day" ? "End of day" : "This morning" }),
        h(doc, "p", { class: "line", "data-t": "pip-line", "data-mode": state.lineMode, text: line && line.text ? line.text : "Pip has nothing to say yet." }),
        line && line.source === "mock" ? sourceChip("mock") : null),
      h(doc, "div", { class: "seg small", role: "group", "aria-label": "Pip's line" },
        [["morning", "Morning"], ["day", "End of day"]].map(([m, label]) => h(doc, "button", { type: "button", class: "seg-btn", "data-t": "line-mode", "data-mode": m, "aria-pressed": state.lineMode === m ? "true" : "false", onclick: () => app.setLineMode(m), text: label })))));

    if (!s) { wrap.append(h(doc, "div", { class: "card empty", "data-t": "stats-error", role: "status", text: state.error || "Loading…" })); return wrap; }

    const tipId = "ins-tip";
    wrap.append(h(doc, "div", { class: "hero", "data-t": "hero", "data-period": s.period }, statNames.map(([key, label, hint]) => {
      const tile = h(doc, "div", { class: "tile" + (key === "minutes_saved" ? " has-tip" : ""), "data-t": "stat", "data-stat": key, "data-open": key === "minutes_saved" && state.tipOpen ? "true" : null },
        h(doc, "div", { class: "num", "data-t": "num", text: String(s[key]) }),
        h(doc, "div", { class: "label", text: label }),
        h(doc, "div", { class: "hint", text: hint }));
      if (key === "minutes_saved") tile.append(
        h(doc, "button", { type: "button", class: "info", "data-t": "minutes-info", "aria-label": "How are minutes saved counted?", "aria-describedby": tipId, "aria-expanded": state.tipOpen ? "true" : "false", onclick: () => app.toggleTip(), text: "i" }),
        h(doc, "div", { class: "tip", id: tipId, role: "tooltip", "data-t": "minutes-tip", text: minutesMethodText(s) }));
      return tile;
    })));

    const trust = h(doc, "div", { class: "card", "data-t": "trust", "aria-labelledby": "trust-h" },
      h(doc, "h2", { id: "trust-h", text: "Trust numbers" }),
      h(doc, "div", { class: "trust-row" }, h(doc, "span", { class: "k", text: "Times you pressed Undo" }), h(doc, "b", { "data-t": "undo-count", text: String(s.undo_count) })),
      h(doc, "div", { class: "trust-row" }, h(doc, "span", { class: "k", text: "Times Pip stayed quiet" }), h(doc, "b", { "data-t": "held-total", text: String(s.held_back.total) })),
      s.held_back.reasons.length
        ? h(doc, "ul", { class: "reasons", "aria-label": "Why Pip stayed quiet" }, s.held_back.reasons.map((r) => h(doc, "li", { "data-t": "held-reason", "data-reason": r.reason },
          h(doc, "span", { class: "r-label", text: reasonLabel(r.reason) }),
          h(doc, "span", { class: "bar", "aria-hidden": "true" }, h(doc, "i", { style: "width:" + Math.max(6, Math.round((r.count / s.held_back.total) * 100)) + "%" })),
          h(doc, "b", { text: String(r.count) }))))
        : h(doc, "p", { class: "muted", text: "Pip hasn't held back in this period." }));

    const top = h(doc, "div", { class: "card", "data-t": "top-routines", "aria-labelledby": "top-h" },
      h(doc, "h2", { id: "top-h", text: "Top routines" }),
      s.top_routines.length ? h(doc, "ul", { class: "top-list" }, s.top_routines.map((t) => {
        const live = byId(t.routine_id);
        const auto = live ? live.trust === "auto_when_sure" : t.mode === "auto";
        return h(doc, "li", {}, h(doc, "button", { type: "button", class: "top-item", "data-t": "top-routine", "data-routine": t.routine_id, onclick: () => app.openRoutine(t.routine_id) },
          h(doc, "span", { class: "t-title", text: t.title }),
          h(doc, "span", { class: "t-runs", text: plural(t.runs, "run", "runs") }),
          h(doc, "span", { class: "pill " + (auto ? "auto" : "ask"), "data-t": "mode-pill", "data-mode": auto ? "auto" : "ask_first", text: auto ? "does this on its own" : "asks first" }),
          h(doc, "span", { class: "go", "aria-hidden": "true", text: "›" })));
      })) : h(doc, "p", { class: "muted", text: "No routine ran in this period." }));
    wrap.append(h(doc, "div", { class: "cols" }, trust, top), h(doc, "div", { class: "foot" }, sourceChip(state.statsSource)));
    return wrap;
  }

  function renderRoutine(r) {
    const focused = state.focusRoutine === r.id;
    const p = state.previews[r.id];
    const auto = r.trust === "auto_when_sure";
    const card = h(doc, "article", { class: "card routine" + (focused ? " focused" : ""), "data-t": "routine-card", "data-routine": r.id, "data-focused": focused ? "true" : "false", "aria-current": focused ? "true" : null, "aria-labelledby": "rt-" + r.id },
      h(doc, "div", { class: "r-head" },
        h(doc, "h3", { id: "rt-" + r.id, text: r.title }),
        r.suggested ? h(doc, "span", { class: "pill new", "data-t": "badge-new", text: "new, asks first" })
          : h(doc, "span", { class: "pill " + (auto ? "auto" : "ask"), "data-t": "mode-pill", "data-mode": auto ? "auto" : "ask_first", text: auto ? "does this on its own" : "asks first" }),
        h(doc, "span", { class: "ver", text: "v" + r.version })),
      h(doc, "p", { class: "sentence", "data-t": "sentence", text: r.sentence || sentenceOf(r) }));

    const learned = r.learned;
    card.append(h(doc, "div", { class: "learned", "data-t": "learned" },
      h(doc, "div", { class: "lbl", text: "What Pip learned" }),
      learned.length ? h(doc, "ul", {}, learned.map((l) => h(doc, "li", { class: l.status === "undone" ? "undone" : "", "data-t": "learned-item", "data-learned": l.id, "data-status": l.status },
        h(doc, "span", { class: "txt", text: l.text }),
        l.status === "undone" ? h(doc, "span", { class: "was", text: "Undone" })
          : h(doc, "button", { type: "button", class: "btn ghost", "data-act": "undo-learned", "aria-label": "Undo: " + l.text, onclick: () => app.undoLearned(r.id, l.id), text: "Undo" }))))
        : h(doc, "p", { class: "muted", text: "Nothing yet. Pip learns when you answer the same way twice." })));

    const input = h(doc, "input", { type: "text", class: "edit-input", "data-t": "edit-input", "data-focus": "edit-" + r.id, "aria-label": "Change “" + r.title + "” by typing one sentence", placeholder: "Change it with one sentence, e.g. “also do this for part payments”", value: state.drafts[r.id] || "",
      oninput: (e) => app.setDraft(r.id, e.target.value), onkeydown: (e) => { if (e.key === "Enter") { e.preventDefault(); app.setDraft(r.id, e.target.value); app.preview(r.id); } } });
    card.append(h(doc, "div", { class: "edit" }, input,
      h(doc, "button", { type: "button", class: "btn", "data-act": "preview", disabled: state.busy[r.id] ? true : null, onclick: () => { app.setDraft(r.id, input.value); app.preview(r.id); }, text: "Preview change" })));

    if (p) card.append(p.ok
      ? h(doc, "div", { class: "preview", "data-t": "preview", role: "region", "aria-label": "Preview of your change" },
        h(doc, "div", { class: "diff before", "data-t": "diff-before" }, h(doc, "span", { class: "tag", text: "Now" }), h(doc, "span", { text: p.before })),
        h(doc, "div", { class: "diff after", "data-t": "diff-after" }, h(doc, "span", { class: "tag", text: "After" }), h(doc, "span", { text: p.after })),
        h(doc, "ul", { class: "changes" }, p.changes.map((c) => h(doc, "li", { "data-t": "change", text: c }))),
        h(doc, "p", { class: "impact", "data-t": "impact", text: p.impactText }),
        h(doc, "div", { class: "actions" },
          h(doc, "button", { type: "button", class: "btn primary", "data-act": "confirm-edit", disabled: state.busy[r.id] ? true : null, onclick: () => app.confirmEdit(r.id), text: "Confirm" }),
          h(doc, "button", { type: "button", class: "btn", "data-act": "cancel-edit", onclick: () => app.cancelEdit(r.id), text: "Cancel" })))
      : h(doc, "div", { class: "preview error", "data-t": "preview-error", role: "status", text: p.error }));

    card.append(state.deleting === r.id
      ? h(doc, "div", { class: "actions danger-row", "data-t": "delete-confirm" },
        h(doc, "span", { class: "ask", text: "Delete “" + r.title + "”? Pip stops doing this." }),
        h(doc, "button", { type: "button", class: "btn primary", "data-act": "confirm-delete", onclick: () => app.deleteRoutine(r.id), text: "Yes, delete" }),
        h(doc, "button", { type: "button", class: "btn", "data-act": "keep", onclick: () => app.keepRoutine(), text: "Keep" }))
      : h(doc, "div", { class: "actions" }, h(doc, "button", { type: "button", class: "btn ghost", "data-act": "delete", onclick: () => app.askDelete(r.id), text: "Delete" })));
    return card;
  }

  function renderRoutines() {
    const wrap = h(doc, "section", { class: "screen", "data-t": "routines", "aria-labelledby": "rt-h" });
    wrap.append(h(doc, "div", { class: "screen-head" }, h(doc, "div", { class: "head-pip" }, pipAvatar(), h(doc, "div", {}, h(doc, "h1", { id: "rt-h", text: "Routines" }),
      h(doc, "p", { class: "sub", text: "Pip's habits in plain sentences. Type one sentence to change one. Nothing is sent without your Confirm & Send." }))), sourceChip(state.routinesSource)));
    if (state.questions.length) wrap.append(h(doc, "div", { class: "card questions", "data-t": "questions", "aria-labelledby": "q-h" },
      h(doc, "h2", { id: "q-h", text: "Pip is wondering" }), h(doc, "p", { class: "muted", text: "No pop-ups: questions wait here until you answer." }),
      h(doc, "ul", {}, state.questions.map((q) => h(doc, "li", { "data-t": "question", "data-question": q.id },
        h(doc, "div", { class: "q-text" }, h(doc, "b", { text: q.text }), q.detail ? h(doc, "span", { class: "muted", text: q.detail }) : null),
        h(doc, "div", { class: "actions" },
          h(doc, "button", { type: "button", class: "btn primary", "data-act": "confirm-question", onclick: () => app.confirmQuestion(q.id), text: "Confirm" }),
          h(doc, "button", { type: "button", class: "btn", "data-act": "dismiss-question", onclick: () => app.dismissQuestion(q.id), text: "Dismiss" })))))));
    if (!state.routines.length) wrap.append(h(doc, "div", { class: "card empty", "data-t": "routines-empty", role: "status", text: state.error || "No routines yet. Pip suggests one after it has watched you do the same thing a few times." }));
    else wrap.append(h(doc, "div", { class: "routine-list" }, state.routines.map(renderRoutine)));
    return wrap;
  }

  function renderDone() {
    if (!state.done) return null;
    const d = state.done;
    const fresh = state.doneShown !== d; // the bar springs up once per new note, not on every re-render
    state.doneShown = d;
    if (fresh && pipLive) pipLive.salto();
    return h(doc, "div", { class: "done-note" + (fresh ? " fresh" : ""), "data-t": "done-note", role: "status", "aria-live": "polite" },
      h(doc, "span", { class: "dot", "aria-hidden": "true" }),
      h(doc, "span", { class: "txt", text: state.doneUndone ? "Undone: " + d.text.replace(/^Done:\s*/, "") : d.text }),
      d.simulated ? h(doc, "span", { class: "chip sim", text: "example" }) : null,
      state.doneUndone ? null : h(doc, "button", { type: "button", class: "btn ghost", "data-act": "undo-done", onclick: () => app.undoDone(), text: "Undo" }));
  }

  function render() {
    const active = doc.activeElement && doc.activeElement.getAttribute ? doc.activeElement.getAttribute("data-focus") : null;
    const caret = active && doc.activeElement.selectionStart != null ? doc.activeElement.selectionStart : null;
    const tabs = h(doc, "nav", { class: "tabs", role: "tablist", "aria-label": "Pip screens" },
      [["insights", "Insights"], ["routines", "Routines"]].map(([id, label]) => h(doc, "button", { type: "button", role: "tab", class: "tab", "data-t": "tab", "data-tab": id, "aria-selected": state.tab === id ? "true" : "false", onclick: () => app.showTab(id), text: label })));
    const header = h(doc, "header", { class: "top" }, h(doc, "div", { class: "brand" }, h(doc, "span", { class: "dotlogo", "aria-hidden": "true" }), h(doc, "b", { text: "Pip" })), tabs);
    const live = h(doc, "div", { class: "sr-only", "data-t": "notice", role: "status", "aria-live": "polite", text: state.notice });
    const visibleNotice = state.notice ? h(doc, "div", { class: "notice", "data-t": "notice-visible", text: state.notice }) : null;
    root.replaceChildren(...[header, h(doc, "main", { class: "page", "data-tab": state.tab }, visibleNotice, state.tab === "insights" ? renderInsights() : renderRoutines()), live, renderDone(), ambientBar()].filter(Boolean));
    if (active) { const n = root.querySelector('[data-focus="' + active + '"]'); if (n && n.focus) { n.focus(); if (caret != null && n.setSelectionRange) { try { n.setSelectionRange(caret, caret); } catch { /* ignore */ } } } }
    if (pipLive) pipLive.invalidate();
    if (state.tab === "routines" && state.focusRoutine) { const c = root.querySelector('[data-t="routine-card"][data-focused="true"]'); if (c && c.scrollIntoView && !state._scrolled) { state._scrolled = state.focusRoutine; c.scrollIntoView({ block: "center" }); } }
  }
  app.render = render;
  return app;
}

/** Page bootstrap used by insights.html: ?api=mock|live|auto &base=http://127.0.0.1:8000 */
export async function mountInsights({ doc = document, win = window, root = doc.getElementById("app") } = {}) {
  const params = new URLSearchParams(win.location.search);
  const api = createInsightsApi({ mode: params.get("api") || "auto", baseUrl: params.get("base") || DEFAULT_BASE_URL });
  const app = createInsightsApp({ api, doc, root, win });
  await app.init();
  return app;
}
