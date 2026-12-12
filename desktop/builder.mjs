// Pip "New Routine" builder + "Trust Log" timeline (standalone, Soft Ambient Companion).
// Pure logic first (no DOM, unit-tested in test_builder.mjs), safe DOM renderer at the bottom (createElement/textContent only).
// Output is a real schema_version 1 routine card (backend/recall/routines/README.md, validated by backend/recall/cards.py):
// always status "draft" + confirmed_by_user false. Nothing here runs, sends or saves a file on its own.
// Data: this screen has no backend route yet, so the timeline is a labelled simulation (?api=mock) and the card is built locally.

export const TODAY_ISO = "2026-12-11"; // scripted demo day (PIP_TODAY style), a Friday
export const EXISTING_IDS = Object.freeze(["invoice-follow-up", "log-new-orders", "purchase-routing"]);
export const SESSION_ID = "builder-ui";

// ---------------------------------------------------------------------------------------------
// Catalogue: apps (surfaces), actions, trust levels, presets
// ---------------------------------------------------------------------------------------------
export const SURFACES = Object.freeze([
  { id: "mail", label: "Mail", surface: "desktop", apps: ["Mail", "Outlook"] },
  { id: "browser", label: "Browser", surface: "browser", apps: [] },
  { id: "slack", label: "Slack", surface: "desktop", apps: ["Slack"] },
  { id: "excel", label: "Excel / Numbers", surface: "desktop", apps: ["Excel", "Numbers"] },
  { id: "any", label: "Any Desktop App", surface: "desktop", apps: [] },
]);
export const ACTIONS = Object.freeze([
  { id: "schedule_followup", label: "Schedule follow-up", plain: "set a follow-up for the next workday", undoable: true },
  { id: "draft_reply", label: "Draft reply (confirm before send)", plain: "prepare a reply draft (you confirm before anything is sent)", undoable: false },
  { id: "route_queue", label: "Route to queue", plain: "send it to a review queue", undoable: true },
  { id: "log_row", label: "Log row", plain: "mark the row as logged", undoable: true },
]);
export const TRUST_LEVELS = Object.freeze([
  { id: "ask_first", label: "Ask me first" },
  { id: "auto_when_sure", label: "Auto when sure (undoable only)" },
]);
export const KEYWORD_SUGGESTIONS = Object.freeze(["payment date", "follow up", "INV-"]);
export const GUARD_SUGGESTIONS = Object.freeze(["already paid"]);

// Words that stand for a whole family of phrases (same phrases the shipped invoice card uses).
const EXPAND = {
  "payment date": ["payment date", "will pay", "we'll pay", "pay on", "pay by", "wire", "transfer", "settle", "scheduled for", "booked for"],
  "follow up": ["follow up", "follow-up", "following up"],
  "already paid": ["already paid", "we paid", "we've paid", "we have paid", "has been paid", "was paid", "paid in full", "payment was sent", "already settled"],
  "already logged": ["already logged", "logged already", "was logged"],
  "already resolved": ["already resolved", "is resolved", "was resolved", "already fixed"],
};
const GUARD_NEVER_IF = { "already paid": ["not paid", "haven't paid", "have not paid", "not yet paid", "hasn't been paid"] };

export const PRESETS = Object.freeze([
  { id: "mail-invoice-follow-up", label: "Outlook / Mail invoice follow-up",
    sentence: "When in Outlook or Mail a customer mentions a payment date, schedule a follow-up for the next workday, ask me first, unless they say already paid",
    title: "Follow up when a customer names a payment date", surfaces: ["mail"], keywords: ["payment date", "follow up", "INV-"], guards: ["already paid"],
    action: "schedule_followup", queue: "Review", trust: "ask_first", sample: "We'll wire it next Tuesday", sampleApp: "mail" },
  { id: "slack-urgent-vendor", label: "Slack urgent vendor ping",
    sentence: "When in Slack a vendor writes urgent or asap, route it to the Vendor desk queue, ask me first, unless it is already resolved",
    title: "Route urgent vendor pings to the Vendor desk", surfaces: ["slack"], keywords: ["urgent", "asap", "vendor"], guards: ["already resolved"],
    action: "route_queue", queue: "Vendor desk", trust: "ask_first", sample: "URGENT: vendor says P-104 ships late", sampleApp: "slack" },
  { id: "excel-order-logger", label: "Excel / Sheets order logger",
    sentence: "When in Excel or Numbers a new order row shows an order number like O-1042, log the row, ask me first, unless it is already logged",
    title: "Log new order rows", surfaces: ["excel"], keywords: ["new order", "O-"], guards: ["already logged"],
    action: "log_row", queue: "Logged", trust: "ask_first", sample: "O-1042 new order, Acme GmbH, qty 12", sampleApp: "excel" },
]);

const REASONS = {
  payment_already_made: "says already paid", user_typing: "you were typing", over_budget: "above budget threshold",
  no_option_fits: "no exact day", conflict: "two rules disagreed",
};
export function reasonLabel(key) {
  const k = String(key ?? "").trim();
  if (!k) return "no reason given";
  return REASONS[k] || k.replace(/[_-]+/g, " ").toLowerCase();
}

const uniq = (xs) => [...new Set(xs)];
const clean = (s) => String(s ?? "").replace(/[\u2018\u2019]/g, "'").replace(/[\u201C\u201D]/g, '"');
const cap = (s) => (s ? s[0].toUpperCase() + s.slice(1) : s);
const clip = (s, n) => (s.length > n ? s.slice(0, n - 1).trimEnd() + "\u2026" : s);

// ---------------------------------------------------------------------------------------------
// Dates (UTC math; follow-ups skip weekends, 24-26 Dec, 31 Dec and 1 Jan like the engine)
// ---------------------------------------------------------------------------------------------
const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
const MONTH_LABEL = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const WEEKDAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
const WD_LABEL = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const pad = (n) => String(n).padStart(2, "0");
export const isoOf = (d) => d.getUTCFullYear() + "-" + pad(d.getUTCMonth() + 1) + "-" + pad(d.getUTCDate());
export function parseIso(iso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso));
  if (!m) throw new Error("bad date " + iso);
  return new Date(Date.UTC(+m[1], +m[2] - 1, +m[3]));
}
export function addDays(iso, n) { const d = parseIso(iso); d.setUTCDate(d.getUTCDate() + n); return isoOf(d); }
export function isWorkday(iso) {
  const d = parseIso(iso), wd = d.getUTCDay(), m = d.getUTCMonth() + 1, day = d.getUTCDate();
  if (wd === 0 || wd === 6) return false;
  if (m === 12 && day >= 24 && day <= 26) return false;
  if (m === 12 && day === 31) return false;
  if (m === 1 && day === 1) return false;
  return true;
}
export function nextWorkday(iso, n = 1) {
  let d = iso, left = Math.max(1, n);
  while (left > 0) { d = addDays(d, 1); if (isWorkday(d)) left--; }
  return d;
}
export function dateLabel(iso) { const d = parseIso(iso); return WD_LABEL[d.getUTCDay()] + " " + d.getUTCDate() + " " + MONTH_LABEL[d.getUTCMonth()]; }

/** First concrete day named in a text: "18 December", "Dec 18", "tomorrow", "next Tuesday", "Friday", "in 3 days". null when none. */
export function findDate(text, todayIso = TODAY_ISO) {
  const t = clean(text).toLowerCase();
  const today = parseIso(todayIso), year = today.getUTCFullYear();
  // Same rule as the engine: a day far in the past means next year; a day that does not exist is no date.
  const dayIn = (month, day, raw) => {
    let d = new Date(Date.UTC(year, month, day));
    if ((today - d) / 86400000 > 183) d = new Date(Date.UTC(year + 1, month, day));
    return d.getUTCMonth() === month ? { iso: isoOf(d), raw } : null;
  };
  const mon = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*";
  let m = new RegExp("\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?" + mon + "\\b").exec(t);
  if (m) return dayIn(MONTHS.indexOf(m[2]), +m[1], m[0]);
  m = new RegExp("\\b" + mon + "\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b").exec(t);
  if (m) return dayIn(MONTHS.indexOf(m[1]), +m[2], m[0]);
  if (/\bday after tomorrow\b/.test(t)) return { iso: addDays(todayIso, 2), raw: "the day after tomorrow" };
  if (/\btomorrow\b/.test(t)) return { iso: addDays(todayIso, 1), raw: "tomorrow" };
  m = /\bin\s+(\d{1,2})\s+(day|days|week|weeks)\b/.exec(t);
  if (m) return { iso: addDays(todayIso, +m[1] * (m[2].startsWith("week") ? 7 : 1)), raw: m[0] };
  m = new RegExp("\\b(?:(?:next|this|on)\\s+)?(" + WEEKDAYS.join("|") + ")\\b").exec(t);
  if (m) {
    const ahead = ((WEEKDAYS.indexOf(m[1]) - today.getUTCDay() + 7) % 7) || 7;
    return { iso: addDays(todayIso, ahead), raw: m[0] };
  }
  return null;
}

// ---------------------------------------------------------------------------------------------
// Spec (what the controls hold) + plain-sentence reading
// ---------------------------------------------------------------------------------------------
export function defaultSpec() {
  return { title: "", titleTouched: false, surfaces: ["mail"], keywords: [], guards: [], action: "schedule_followup", queue: "Review", trust: "ask_first" };
}
export function loadPreset(id) {
  const p = PRESETS.find((x) => x.id === id);
  if (!p) return null;
  return { spec: { title: p.title, titleTouched: true, surfaces: [...p.surfaces], keywords: [...p.keywords], guards: [...p.guards], action: p.action, queue: p.queue, trust: p.trust },
    sentence: p.sentence, sample: p.sample, sampleApp: p.sampleApp };
}

const APP_WORDS = [
  ["mail", /\b(outlook|mail|e-?mail|gmail|inbox)\b/i], ["slack", /\bslack\b/i],
  ["excel", /\b(excel|numbers|sheets?|spreadsheets?)\b/i], ["browser", /\b(browser|chrome|safari|firefox|website|web ?page|web app)\b/i],
];
const ANY_APP = /\b(any (?:desktop )?app|every app|all apps|anywhere)\b/i;
const ACTION_WORDS = [
  ["draft_reply", /\b(draft|reply|respond|write back)\b/i],
  ["schedule_followup", /\b(schedule|follow[- ]?up|remind)\b/i],
  ["route_queue", /\b(route|forward|queue|escalate|send (?:it )?to)\b/i],
  ["log_row", /\b(log|record|add (?:a )?row|enter the row)\b/i],
];
const GUARD_RE = /(?:unless|except(?: when| if)?|not if|not when|never if|never when|don'?t(?: act| do it| do this)?(?: if| when)?|skip(?: it)?(?: if| when)?|stay quiet (?:if|when)|ignore(?: it)? (?:if|when))\s+(?:(?:they|he|she|it|the customer|someone|the vendor|a vendor|the message|there)\s+)?(?:says?|said|mentions?|mentioned|writes?|is|was|has been|shows?)?\s*(?:that\s+)?(.+?)(?=\s*(?:[,;.\u2014\u2013\u2192]|$|\band\s+(?:ask|schedule|draft)\b|\bask me\b))/i;
const KNOWN_TRIGGERS = ["payment date", "invoice", "overdue", "urgent", "asap", "new order", "purchase request"];
const ID_PREFIX_RE = /\b([A-Z]{1,4})-(?:\d+|(?=[\s,.;)]|$))/g;

const splitList = (s) => s.split(/\s*(?:,|;|\bor\b|\band\b)\s*/i).map((x) => x.replace(/^["'\u201C]|["'\u201D]$/g, "").trim()).filter(Boolean);

/** Reads one plain sentence into a spec patch. Returns {ok, patch, understood[]} or {ok:false, error}. Never executes anything. */
export function parseSentence(sentence) {
  const raw = clean(sentence).trim().replace(/\s+/g, " ");
  if (!raw) return { ok: false, error: "Type one sentence first, for example: " + PRESETS[0].sentence + "." };
  const patch = {}; const understood = [];

  let rest = raw;
  const g = GUARD_RE.exec(raw);
  if (g) {
    const guards = uniq(splitList(g[1]).map((x) => x.toLowerCase()).filter((x) => x.length > 1 && x.length <= 40));
    if (guards.length) { patch.guards = guards; understood.push("Stay quiet if: " + guards.join(", ")); }
    rest = raw.slice(0, g.index);
  }

  const apps = ANY_APP.test(rest) ? ["any"] : APP_WORDS.filter(([, re]) => re.test(rest)).map(([id]) => id);
  if (apps.length) { patch.surfaces = apps; understood.push("Apps: " + apps.map((id) => SURFACES.find((s) => s.id === id).label).join(", ")); }

  const cut = /\s*(?:,|\u2014|\u2013|\u2192|\bthen\b)\s*/.exec(rest);
  const cond = cut ? rest.slice(0, cut.index) : rest;
  const result = cut ? rest.slice(cut.index + cut[0].length) : rest;

  let best = null;
  for (const [id, re] of ACTION_WORDS) { const m = re.exec(result); if (m && (!best || m.index < best.index)) best = { id, index: m.index }; }
  if (best) { patch.action = best.id; understood.push("Action: " + ACTIONS.find((a) => a.id === best.id).label); }
  if (patch.action === "route_queue") {
    const q = /\b(?:to|into)\s+(?:the\s+)?([A-Za-z][\w &/-]{1,28}?)\s+queue\b/i.exec(result);
    if (q) { patch.queue = cap(q[1].trim()); understood.push("Queue: " + patch.queue); }
  }

  const kws = [];
  for (const q of cond.matchAll(/"([^"]{2,40})"/g)) kws.push(q[1].trim());
  const ids = [...raw.matchAll(ID_PREFIX_RE)].map((m) => m[1] + "-");
  kws.push(...ids);
  const trig = /\b(?:mentions?|says?|writes?|names?|asks? for|contains?|includes?|replies? with|shows?)\s+(?:an?\s+|the\s+|some\s+|any\s+)?(.+)$/i.exec(cond);
  if (trig) {
    for (const part of splitList(trig[1].replace(/\s+(?:about|regarding|on|for|in|like)\s+.*$/i, ""))) {
      const p = part.replace(/^(?:an?|the|some|any)\s+/i, "").trim();
      if (p && p.length <= 40 && !/\d/.test(p) && !/-/.test(p)) kws.push(p.toLowerCase());
    }
  }
  const lc = cond.toLowerCase();
  for (const k of KNOWN_TRIGGERS) if (lc.includes(k)) kws.push(k);
  const keywords = uniq(kws.map((k) => (/^[A-Z]{1,4}-$/.test(k) ? k : k.toLowerCase()))).filter(Boolean).slice(0, 8);
  if (keywords.length) { patch.keywords = keywords; understood.push("Trigger: " + keywords.join(", ")); }

  if (/\b(ask me first|ask first|check with me|confirm with me)\b/i.test(raw)) { patch.trust = "ask_first"; understood.push("Ask me first"); }
  else if (/\b(auto(?:matically)?|on its own|on your own|without asking|don'?t ask me)\b/i.test(raw)) { patch.trust = "auto_when_sure"; understood.push("Auto when sure (undoable only)"); }

  if (!understood.length) return { ok: false, error: "I couldn't find an app, trigger or action in that. Try naming an app (Outlook, Slack, Excel), what to look for, and what Pip should do." };
  return { ok: true, patch, understood };
}

export function titleFor(spec) {
  const kw = spec.keywords.find((k) => !/-$/.test(k)) || spec.keywords[0];
  const w = kw ? kw.replace(/-$/, " number") : "";
  if (!w) return "My new routine";
  if (spec.action === "schedule_followup") return clip("Follow up when " + w + " comes up", 60);
  if (spec.action === "draft_reply") return clip("Draft a reply when " + w + " comes up", 60);
  if (spec.action === "route_queue") return clip("Route " + w + " to " + (spec.queue || "Review"), 60);
  return clip("Log rows with " + w, 60);
}
/** Merges a parsed patch into a spec (without touching a title the person typed). */
export function applyPatch(spec, patch) {
  const next = { ...spec, ...patch, surfaces: patch.surfaces ? [...patch.surfaces] : [...spec.surfaces], keywords: patch.keywords ? [...patch.keywords] : [...spec.keywords], guards: patch.guards ? [...patch.guards] : [...spec.guards] };
  if (!next.titleTouched) next.title = titleFor(next);
  return next;
}
export function specFromSentence(sentence, base = defaultSpec()) {
  const parsed = parseSentence(sentence);
  if (!parsed.ok) return parsed;
  return { ok: true, spec: applyPatch(base, parsed.patch), understood: parsed.understood };
}

const listJoin = (xs) => (xs.length <= 1 ? xs.join("") : xs.slice(0, -1).join(", ") + " or " + xs[xs.length - 1]);
/** The routine as ONE plain sentence (same shape as the Routines screen: "When ... -> ... Ask me first: on."). */
export function sentenceOfSpec(spec) {
  const apps = spec.surfaces.map((id) => (SURFACES.find((s) => s.id === id) || { label: id }).label);
  const act = ACTIONS.find((a) => a.id === spec.action) || ACTIONS[0];
  const what = spec.action === "route_queue" ? "send it to the " + (spec.queue || "Review") + " queue" : act.plain;
  const trig = spec.keywords.length ? "a message mentions " + listJoin(spec.keywords) : "a message shows up";
  const guard = spec.guards.length ? " (unless it says " + listJoin(spec.guards) + ")" : "";
  return "When in " + (apps.length ? listJoin(apps) : "a watched app") + " " + trig + guard + " \u2192 " + what + ". Ask me first: " + (spec.trust === "ask_first" ? "on" : "off") + ".";
}

// ---------------------------------------------------------------------------------------------
// Simulator: the same cues the card gets, run on one sample text
// ---------------------------------------------------------------------------------------------
export function expandPhrases(word, table = EXPAND) { const k = clean(word).toLowerCase().trim(); return uniq([k, ...(table[k] || [])]); }
function phraseRe(p) {
  const words = clean(p).toLowerCase().trim().split(/\s+/).map((w) => w.replace(/[.*+?^$()|[\]{}\\]/g, "\\$&"));
  const first = words[0] || "", last = words[words.length - 1] || "";
  return new RegExp((/^[a-z0-9]/i.test(first) ? "(?<![A-Za-z0-9_])" : "") + words.join("\\s+") + (/[a-z0-9]$/i.test(last) ? "(?![A-Za-z0-9_])" : ""), "i");
}
const negatedBefore = (t, idx) => /(?:\bnot|n't|\bnever|\bno)\s+(?:yet\s+|been\s+)?$/i.test(t.slice(Math.max(0, idx - 14), idx));
function findAny(phrases, text, { skipNegated = false } = {}) {
  const t = clean(text);
  for (const p of phrases) { const m = phraseRe(p).exec(t); if (m && !(skipNegated && negatedBefore(t, m.index))) return { phrase: p, index: m.index, hit: m[0] }; }
  return null;
}
export const appAllowed = (spec, appId) => !appId || spec.surfaces.includes("any") || spec.surfaces.includes(appId);
const caseIdIn = (text) => { const m = /\b[A-Z]{1,4}-\d{1,6}\b/.exec(String(text || "")); return m ? m[0] : null; };
export function sampleCaseId(spec) {
  const pre = (spec.keywords.find((k) => /^[A-Z]{1,4}-$/.test(k)) || "").replace(/-$/, "");
  return pre === "O" ? "O-1042" : pre === "P" ? "P-104" : pre ? pre + "-204" : "INV-204";
}

/** Text of the pill for an offer (max 48 characters like the engine). */
export function offerText(spec, { caseId = null, followupLabel = "" } = {}) {
  const q = spec.queue || "Review";
  const t = spec.action === "schedule_followup" ? "Follow up " + followupLabel
    : spec.action === "draft_reply" ? "Draft reply " + (caseId || "")
    : spec.action === "route_queue" ? (caseId ? q + " for " + caseId : "Route to " + q)
    : caseId ? "Mark " + caseId + " logged" : "Log this row";
  return clip(t.trim(), 48);
}

/** Runs one sample text through the routine. kind: idle | offer | held_back | quiet. Never executes anything. */
export function simulate(spec, text, { app = null, today = TODAY_ISO } = {}) {
  const t = clean(text);
  if (!t.trim()) return { kind: "idle" };
  if (!appAllowed(spec, app)) return { kind: "quiet", reason: "app_not_watched", note: "this app isn't one of the apps you picked" };
  for (const g of spec.guards) {
    const hit = findAny(expandPhrases(g), t, { skipNegated: true });
    if (hit) return { kind: "held_back", guard: g, matched: hit.hit, note: "matches guard \u201C" + g + "\u201D" };
  }
  if (!spec.keywords.length) return { kind: "quiet", reason: "no_trigger_words", note: "add at least one trigger word first" };
  let trig = null;
  for (const k of spec.keywords) { const hit = findAny(expandPhrases(k), t); if (hit) { trig = { keyword: k, matched: hit.hit }; break; } }
  if (!trig) return { kind: "quiet", reason: "no_trigger_match", note: "no trigger word found in this text" };
  const caseId = caseIdIn(t);
  const trust = spec.trust;
  const action = ACTIONS.find((a) => a.id === spec.action) || ACTIONS[0];
  let date = null, followup = null;
  if (spec.action === "schedule_followup") {
    date = findDate(t, today);
    if (!date) return { kind: "quiet", reason: "no_date_found", note: "no concrete day to follow up on (Pip would only ask a question)", trigger: trig };
    followup = nextWorkday(date.iso);
    if (followup <= today) return { kind: "quiet", reason: "date_in_past", note: "that day has already passed, so no follow-up is offered", trigger: trig };
  }
  const followupLabel = followup ? dateLabel(followup) : "";
  const text48 = offerText(spec, { caseId, followupLabel });
  const auto = trust === "auto_when_sure" && action.undoable;
  const why = spec.action === "schedule_followup" ? "Message names a day (" + dateLabel(date.iso) + ") \u2192 follow up next workday"
    : "Message matches \u201C" + trig.keyword + "\u201D \u2192 " + action.label.toLowerCase();
  return { kind: "offer", action: spec.action, mode: auto ? "auto" : "ask", trigger: trig, caseId, date: date ? { ...date, label: dateLabel(date.iso) } : null,
    followup: followup ? { iso: followup, label: followupLabel } : null, text: text48, why, undoable: action.undoable };
}

/** What the floating pill shows. view.tone: preview | offer | done | quiet. */
export function pillView(spec, sim, ran = null) {
  if (ran === "dismissed") return { tone: "quiet", text: "Okay, not now. Pip won't ask again for this one.", sub: "", hint: "", badge: "Waved off", buttons: [] };
  if (sim && sim.kind === "offer") {
    if (ran === "ran" || sim.mode === "auto") return { tone: "done", text: "Done: " + sim.text, sub: sim.why, hint: "", badge: sim.mode === "auto" ? "Auto when sure \u00B7 preview" : "Ran once", buttons: sim.undoable ? [{ id: "undo", label: "Undo" }] : [] };
    return { tone: "offer", text: sim.text, sub: sim.why, hint: "\u2325\u2192", badge: "Ask first", buttons: [{ id: "run", label: spec.action === "draft_reply" ? "Open draft" : "Run", primary: true }, { id: "dismiss", label: "Not now" }] };
  }
  if (sim && sim.kind === "held_back") return { tone: "quiet", text: "Staying quiet: " + sim.note, sub: "Pip held back on purpose. Nothing is shown to the customer and nothing runs.", hint: "", badge: "Held back", buttons: [] };
  if (sim && sim.kind === "quiet") return { tone: "quiet", text: "Staying quiet: " + sim.note, sub: "", hint: "", badge: "Quiet", buttons: [] };
  const caseId = sampleCaseId(spec), fl = dateLabel(nextWorkday(TODAY_ISO));
  const text = offerText(spec, { caseId, followupLabel: fl });
  const auto = spec.trust === "auto_when_sure" && (ACTIONS.find((a) => a.id === spec.action) || {}).undoable;
  return auto
    ? { tone: "preview", text: "Done: " + text, sub: "Preview of the finished note after you confirm this routine.", hint: "", badge: "Auto when sure \u00B7 preview", buttons: [{ id: "undo", label: "Undo" }] }
    : { tone: "preview", text, sub: "Preview: how Pip's pill will look.", hint: "\u2325\u2192", badge: "Asks first", buttons: [{ id: "run", label: spec.action === "draft_reply" ? "Open draft" : "Run", primary: true }, { id: "dismiss", label: "Not now" }] };
}

// ---------------------------------------------------------------------------------------------
// The routines/*.json card
// ---------------------------------------------------------------------------------------------
export function slugify(s, max = 48) {
  const full = String(s || "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
  if (full.length <= max) return full;
  const cut = full.slice(0, max), at = cut.lastIndexOf("-");
  return (at > 12 ? cut.slice(0, at) : cut).replace(/-+$/, "");
}
export function routineId(spec) {
  const base = slugify(spec.title) || "custom-routine";
  return EXISTING_IDS.includes(base) ? base + "-custom" : base;
}
const idPrefixOf = (k) => { const m = /^([A-Z]{1,4})-$/.exec(k); return m ? m[1] : null; };
const sampleFor = (p) => (/-$/.test(p) ? p + "204" : p);
const guardSlug = (g) => slugify(g).replace(/-/g, "_") || "guard";

export function buildRoutineCard(spec) {
  const id = routineId(spec);
  const sel = SURFACES.filter((s) => spec.surfaces.includes(s.id));
  const surfaces = uniq(sel.map((s) => s.surface));
  if (!surfaces.length) surfaces.push("desktop");
  const apps = uniq(sel.flatMap((s) => s.apps));
  const kw = spec.keywords.map((k) => k.trim()).filter(Boolean);
  const guards = spec.guards.map((g) => g.trim()).filter(Boolean);
  const schedule = spec.action === "schedule_followup";
  const action = ACTIONS.find((a) => a.id === spec.action) || ACTIONS[0];
  const queue = (spec.queue || "Review").trim() || "Review";
  const title = spec.title.trim() || titleFor(spec);

  const signals = {};
  if (apps.length) signals.apps = apps;
  if (kw.length) signals.text = kw;
  const where = { surfaces, workflow_hint: surfaces.includes("desktop") ? "unknown" : id };
  const pre = kw.map(idPrefixOf).find(Boolean);
  if (pre) where.case_id_pattern = "\\b" + pre + "-\\d+\\b";
  if (Object.keys(signals).length) where.signals = signals;
  where.min_score = 1; // any one app or word is enough to look at the message; the option cues decide the rest

  const anyPhrases = uniq(kw.flatMap((k) => expandPhrases(k)));
  const cues = { any: anyPhrases.length ? anyPhrases : ["re:\\S"] };
  if (guards.length) cues.never_if = uniq(guards.flatMap((g) => expandPhrases(g)));
  if (schedule) cues.facts = [{ fact: "payment_date", is: "present" }];

  const mainId = { schedule_followup: "follow_up_on_date", draft_reply: "draft_reply", route_queue: "route_to_queue", log_row: "log_row" }[spec.action];
  const main = {
    id: mainId, label: clip(action.label.replace(/ \(confirm before send\)$/, ""), 40),
    when: schedule ? "The message names a concrete day; follow up on the next workday after it." : "The message matches one of the trigger words; " + action.plain + ".",
    precedence: 20, origin: "added in the Routine Builder (desktop/builder.html)", safe_when_unsure: true, cues,
    quote_from: schedule ? "payment_date" : "cue",
  };
  if (schedule) {
    main.action = { type: "schedule_followup", date: { next_workday_after: "payment_date" } };
    main.pill = "Follow up {followup_date_label}"; main.what = "Schedule follow-up: {followup_date_label}"; main.ask = "Maybe follow up {followup_date_label}";
    main.why = "Message names a day ({payment_date_label}) \u2192 follow up next workday"; main.does = "set a follow-up for the next workday";
  } else if (spec.action === "draft_reply") {
    main.action = { type: "draft_reminder", template: "Hi {case_title},\n\nThanks for your message about {case_id}. Could you tell us where this stands, so we can note it on our side?\n\nBest regards" };
    main.pill = "Draft reply {case_id}"; main.what = "Reply draft to {case_title}"; main.ask = "Draft a reply for {case_id}?";
    main.why = "Message matches a trigger \u2192 reply draft (you confirm before sending)"; main.does = "prepare a reply draft";
  } else if (spec.action === "route_queue") {
    main.action = { type: "route_purchase", queue };
    main.pill = "{queue} for {case_id}"; main.what = "Route {case_id} \u2192 {queue}"; main.ask = "Route {case_id} to {queue}?";
    main.why = "Message matches a trigger \u2192 route to {queue}"; main.does = "send it to the review queue";
  } else {
    main.action = { type: "route_purchase", queue: "Logged" };
    main.pill = "Mark {case_id} logged"; main.what = "Mark {case_id} \u2192 {queue}"; main.ask = "Mark {case_id} logged?";
    main.why = "Row matches a trigger \u2192 mark it logged"; main.does = "mark the row as logged";
  }
  const firstPhrase = kw[0] || "update";
  const ex = { says: schedule ? cap(sampleFor(firstPhrase)) + ": we will pay on 18 December." : cap(sampleFor(firstPhrase)) + " in this message.", expect: mainId, source: "Routine Builder sample" };
  if (schedule) ex.followup = nextWorkday("2026-12-18");
  main.examples = [ex];

  const options = [];
  if (guards.length) {
    const g0 = guards[0];
    const stop = {
      id: "stay_quiet", label: clip("Stay quiet: " + g0, 40), when: "The message says " + listJoin(guards.map((g) => "\u201C" + g + "\u201D")) + "; Pip stays quiet.",
      precedence: 40, origin: "added in the Routine Builder (desktop/builder.html)",
      cues: { any: uniq(guards.flatMap((g) => expandPhrases(g))) }, quote_from: "cue",
      action: { type: "none", silent_reason: "guard_" + guardSlug(g0) }, why: "matches guard \u201C" + g0 + "\u201D",
      examples: [{ says: cap(sampleFor(firstPhrase)) + ": " + (g0 === "already paid" ? "we already paid this yesterday." : g0 + "."), expect: "stay_quiet", source: "Routine Builder sample" }],
    };
    const never = uniq(guards.flatMap((g) => GUARD_NEVER_IF[clean(g).toLowerCase()] || []));
    if (never.length) stop.cues.never_if = never;
    options.push(stop);
  }
  options.push(main);
  options.push({ id: "none_of_these", label: "None of these", when: "None of the options above fits the message.", precedence: 0, catch_all: true,
    action: { type: "none", silent_reason: "no_option_fits" }, why: "no option fits this message" });

  const nodes = [{ id: "a", label: "Open the message or row" }, { id: "b", label: "Read what it says" }, { id: "c", label: action.label.replace(/ \(confirm before send\)$/, "") }];
  const notes = "Built in the Routine Builder (desktop/builder.html). Draft: a person must check it before it runs." +
    (spec.trust === "auto_when_sure" ? " Requested trust: auto_when_sure. It stays ask_first until a person confirms and activates this card." : "");
  return {
    schema_version: 1, id, version: 1, status: "draft",
    // auto_when_sure needs confirmed_by_user: true (cards.py), so a draft always starts as ask_first; the wish is kept in notes.
    trust: "ask_first", confirmed_by_user: false, learned_from: [], title, words: { item: "message", items: "messages" },
    question: "Does this message call for: " + action.label.toLowerCase() + "?", ask_model: true, notes, where,
    workflow: { nodes, edges: [{ from: "a", to: "b" }, { from: "b", to: "c", condition: mainId }], open_question: "What decides when this routine should act?", read_pause_after_node: "b" },
    facts: schedule ? [{ name: "payment_date", type: "date", description: "The first concrete day named in the message (e.g. 'Friday, 11 December', '18 Dec', 'Tuesday'). Code reads it, the model never does." }] : [],
    options,
    limits: { screen_flag: "reply_visible", text_required: true, hidden_reason: "reply_not_visible", confirm_before_sending: true, required_facts: [], missing_facts_reason: "reply_not_visible" },
    thresholds: { offer: 0.8, ask: 0.5 },
  };
}
export const cardToJson = (card) => JSON.stringify(card, null, 2) + "\n";
export const fileNameOf = (card) => card.id + ".json";

const CARD_KEYS = ["schema_version", "id", "version", "status", "trust", "confirmed_by_user", "learned_from", "title", "question", "ask_model", "where", "workflow", "facts", "options", "limits", "thresholds"];
const CARD_OPTIONAL = ["notes", "case_records", "suggested", "words", "trust_after", "manual_seconds"];
const SLUG = /^[a-z0-9][a-z0-9_-]*$/;
/** Mirror of the important rules in backend/recall/cards.py validate_card. Returns a list of problems ([] = valid). */
export function validateCard(card) {
  const errs = [];
  if (!card || typeof card !== "object" || Array.isArray(card)) return ["card must be an object"];
  for (const k of CARD_KEYS) if (!(k in card)) errs.push("missing required field '" + k + "'");
  for (const k of Object.keys(card)) if (!CARD_KEYS.includes(k) && !CARD_OPTIONAL.includes(k)) errs.push("unknown field '" + k + "'");
  if (card.schema_version !== 1) errs.push("schema_version must be 1");
  if (typeof card.id !== "string" || !SLUG.test(card.id)) errs.push("id must be a slug");
  if (!Number.isInteger(card.version) || card.version < 1) errs.push("version must be a whole number >= 1");
  if (!["active", "draft", "off"].includes(card.status)) errs.push("status must be active, draft or off");
  if (!["ask_first", "auto_when_sure"].includes(card.trust)) errs.push("trust must be ask_first or auto_when_sure");
  if (typeof card.confirmed_by_user !== "boolean") errs.push("confirmed_by_user must be true or false");
  else if (card.status === "active" && !card.confirmed_by_user) errs.push("an active card must be confirmed");
  if (card.trust === "auto_when_sure" && card.confirmed_by_user !== true) errs.push("auto_when_sure needs confirmed_by_user: true");
  if (!String(card.title || "").trim()) errs.push("title is empty");
  if (!String(card.question || "").trim()) errs.push("question is empty");
  const w = card.where || {};
  if (!Array.isArray(w.surfaces) || !w.surfaces.length || w.surfaces.some((s) => !["browser", "desktop"].includes(s))) errs.push("where.surfaces must list browser and/or desktop");
  if (!String(w.workflow_hint || "").trim()) errs.push("where.workflow_hint is empty");
  const opts = Array.isArray(card.options) ? card.options : [];
  if (opts.length < 2) errs.push("options needs a real option and the catch-all");
  const ids = new Set(); let catchAlls = 0;
  const facts = new Set((Array.isArray(card.facts) ? card.facts : []).map((f) => f.name));
  const allowed = new Set(["case_id", "case_title", "label", "queue", "followup_date", "followup_date_label", "past_feedback", ...facts, ...[...facts].map((f) => f + "_label")]);
  const tplOk = (s, where) => { for (const m of String(s).matchAll(/\{([^{}]*)\}/g)) if (!allowed.has(m[1])) errs.push(where + ": unknown placeholder {" + m[1] + "}"); };
  opts.forEach((o, i) => {
    const p = "options[" + i + ":" + o.id + "]";
    if (!SLUG.test(o.id || "")) errs.push(p + ": id must be a slug");
    if (ids.has(o.id)) errs.push(p + ": duplicate id"); ids.add(o.id);
    if (!String(o.label || "").trim() || o.label.length > 40) errs.push(p + ": label must be 1-40 characters");
    if (!Number.isInteger(o.precedence) || o.precedence < 0) errs.push(p + ": precedence must be a whole number >= 0");
    const t = o.action && o.action.type;
    if (!["schedule_followup", "draft_reminder", "route_purchase", "none"].includes(t)) errs.push(p + ": bad action type");
    if (t === "schedule_followup" && !(facts.has(o.action.date && o.action.date.next_workday_after))) errs.push(p + ": follow-up needs a date fact");
    if (t === "draft_reminder" && !String((o.action || {}).template).includes("{case_id}")) errs.push(p + ": draft template must mention {case_id}");
    if (t === "route_purchase" && !String(o.action.queue || "").trim()) errs.push(p + ": route needs a queue");
    if (t === "none" && !SLUG.test(o.action.silent_reason || "")) errs.push(p + ": silent_reason must be a slug");
    if (o.why) tplOk(o.why, p + ".why");
    if (t && t !== "none") for (const k of ["pill", "what", "ask"]) {
      if (!o[k]) errs.push(p + ": missing " + k); else { tplOk(o[k], p + "." + k); if (k !== "what" && o[k].length > 48) errs.push(p + "." + k + ": longer than 48 characters"); }
    }
    if (t === "draft_reminder" && !(card.limits && card.limits.confirm_before_sending === true)) errs.push("limits.confirm_before_sending must be true for drafts");
    if (o.catch_all) { catchAlls++; if (i !== opts.length - 1) errs.push(p + ": catch-all must be last"); if (t !== "none") errs.push(p + ": catch-all must use action none"); }
    else {
      if (!o.cues || !((o.cues.any || []).length || (o.cues.facts || []).length)) errs.push(p + ": needs cues.any or cues.facts");
      if (!Array.isArray(o.examples) || !o.examples.length) errs.push(p + ": needs at least one example");
      if (!(o.learned_from || []).length && !String(o.origin || "").trim()) errs.push(p + ": needs learned_from or origin");
    }
  });
  if (catchAlls !== 1) errs.push("options needs exactly one catch-all");
  for (const o of opts) for (const e of o.examples || []) if (!ids.has(e.expect)) errs.push("example expects unknown option " + e.expect);
  const th = card.thresholds || {};
  if (!(th.offer > 0 && th.offer <= 1 && th.ask > 0 && th.ask < th.offer)) errs.push("thresholds: ask must be lower than offer");
  const nodes = new Set(((card.workflow || {}).nodes || []).map((n) => n.id));
  const used = new Set();
  for (const e of (card.workflow || {}).edges || []) {
    if (!nodes.has(e.from) || !nodes.has(e.to)) errs.push("workflow edge points at an unknown node");
    for (const c of [].concat(e.condition || [])) { if (!ids.has(c)) errs.push("workflow condition " + c + " is not an option id"); used.add(c); }
  }
  for (const o of opts) if (o.action && o.action.type !== "none" && !used.has(o.id)) errs.push("no workflow edge takes option " + o.id);
  return errs;
}

// ---------------------------------------------------------------------------------------------
// Trust Log (timeline): acted + deliberately-quiet moments, filters, 1-click undo (all pure)
// ---------------------------------------------------------------------------------------------
export const FILTERS = Object.freeze([{ id: "all", label: "All" }, { id: "acted", label: "Acted" }, { id: "quiet", label: "Stayed quiet" }, { id: "undone", label: "Undone" }]);
export const TIMELINE_SIM = Object.freeze([
  { id: "t-01", kind: "acted", at: "2026-12-11T11:05", title: "Order O-1042 marked logged", detail: "New row with every field filled in, marked as logged in the order sheet.", routine: "Log new orders", undoNote: "O-1042 is back to \u201Cnew\u201D in the order sheet.", undone: false },
  { id: "t-02", kind: "quiet", at: "2026-12-11T10:42", title: "P-105 \u2014 stayed quiet: amount above budget threshold", detail: "The request is over budget, so Pip left it for you instead of routing it.", routine: "Route a purchase request", reason: "over_budget" },
  { id: "t-03", kind: "acted", at: "2026-12-11T10:20", title: "Purchase P-104 routed to Finance", detail: "Preferred vendor Copper Fern is inactive; sent to Finance for review.", routine: "Route a purchase request", undoNote: "P-104 is back in the Purchase requests list.", undone: false },
  { id: "t-04", kind: "quiet", at: "2026-12-11T10:05", title: "Slack DM \u2014 stayed quiet: you were actively typing", detail: "Pip never interrupts while you type. Nothing was shown.", routine: "Any app", reason: "user_typing" },
  { id: "t-05", kind: "acted", at: "2026-12-11T09:44", title: "Draft saved for INV-118", detail: "Alder Studio gave no date. The reminder draft waits for your Confirm & Send; nothing was sent.", routine: "Invoice follow-up", undoNote: "The draft for INV-118 was deleted. Nothing had been sent.", undone: false },
  { id: "t-06", kind: "quiet", at: "2026-12-11T09:31", title: "INV-209 \u2014 stayed quiet: customer said \u201Calready paid\u201D", detail: "Reply says the invoice was paid, so no follow-up and no reminder.", routine: "Invoice follow-up", reason: "payment_already_made" },
  { id: "t-07", kind: "acted", at: "2026-12-11T09:12", title: "Follow-up scheduled Mon 14 Dec for INV-204", detail: "Fern Workshop wrote \u201CWe will pay this Friday, 11 December.\u201D Follow-up set for the next workday.", routine: "Invoice follow-up", undoNote: "The follow-up for INV-204 was removed from your calendar.", undone: false },
  { id: "t-08", kind: "acted", at: "2026-12-10T16:20", title: "Follow-up scheduled Mon 21 Dec for INV-317", detail: "Heron Print named 18 December. You pressed Undo; the follow-up was removed.", routine: "Invoice follow-up", undoNote: "The follow-up for INV-317 was removed from your calendar.", undone: true },
  { id: "t-09", kind: "quiet", at: "2026-12-10T15:02", title: "INV-335 \u2014 stayed quiet: \u201CFriday after next\u201D isn't an exact day", detail: "Pip can't pin that down, so it asked nobody and did nothing.", routine: "Invoice follow-up", reason: "no_option_fits" },
  { id: "t-10", kind: "quiet", at: "2026-12-10T14:10", title: "Mail thread \u2014 stayed quiet: two rules disagreed", detail: "Two options matched equally, so Pip stayed out of it.", routine: "Any app", reason: "conflict" },
]);
export const cloneTimeline = (list = TIMELINE_SIM) => list.map((e) => ({ ...e }));
export const sortTimeline = (list) => [...list].sort((a, b) => (a.at < b.at ? 1 : a.at > b.at ? -1 : 0));
export function filterEntries(list, filter) {
  const rows = sortTimeline(list);
  if (filter === "acted") return rows.filter((e) => e.kind === "acted" && !e.undone);
  if (filter === "quiet") return rows.filter((e) => e.kind === "quiet");
  if (filter === "undone") return rows.filter((e) => e.kind === "acted" && e.undone);
  return rows;
}
export function summarize(list) {
  const acted = list.filter((e) => e.kind === "acted" && !e.undone).length;
  const undone = list.filter((e) => e.kind === "acted" && e.undone).length;
  const quiet = list.filter((e) => e.kind === "quiet").length;
  return { all: list.length, acted, quiet, undone, text: acted + " acted \u00B7 " + quiet + " stayed quiet \u00B7 " + undone + " undone" };
}
/** Marks one acted entry as undone (in place). Returns {ok, entry, message} or {ok:false, error}. */
export function undoEntry(list, id) {
  const e = list.find((x) => x.id === id);
  if (!e) return { ok: false, error: "Unknown entry." };
  if (e.kind !== "acted") return { ok: false, error: "Pip stayed quiet here, so there is nothing to undo." };
  if (e.undone) return { ok: false, error: "Already undone." };
  e.undone = true;
  return { ok: true, entry: e, message: "Undone: " + e.undoNote };
}
export function dayGroups(list, today = TODAY_ISO) {
  const groups = [];
  for (const e of list) {
    const day = e.at.slice(0, 10);
    let g = groups.find((x) => x.day === day);
    if (!g) { g = { day, label: day === today ? "Today" : day === addDays(today, -1) ? "Yesterday" : dateLabel(day), entries: [] }; groups.push(g); }
    g.entries.push(e);
  }
  return groups;
}

// ---------------------------------------------------------------------------------------------
// Mascot: German Shepherd Pip (same shapes + palette as pip-ui.mjs; the states are painted by pip.css via [data-mascot])
// ---------------------------------------------------------------------------------------------
const SVG_NS = "http://www.w3.org/2000/svg";
function svgEl(doc, tag, attrs = {}, cls = "") {
  const n = doc.createElementNS ? doc.createElementNS(SVG_NS, tag) : doc.createElement(tag);
  if (cls) n.setAttribute("class", cls);
  for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, String(v));
  return n;
}
let mascotSeq = 0;
/** Tab -> mascot state token of pip.css: builder = peek (Lupe over the right eye), log = working (Brille), done = hop. */
export const MASCOT_FOR = Object.freeze({ builder: "peek", log: "working", saved: "done" });

export function buildMascotDock(doc, state = "peek") {
  const uid = "bld-m" + ++mascotSeq;
  const dock = doc.createElement("div"); dock.className = "pip-dock ins-pip bld-pip"; dock.setAttribute("data-mascot", state); dock.setAttribute("data-t", "pip");
  const row = doc.createElement("div"); row.className = "pip-row";
  const mascot = doc.createElement("div"); mascot.className = "pip-mascot"; mascot.setAttribute("role", "img"); mascot.setAttribute("aria-label", "Pip, the German Shepherd"); mascot.setAttribute("data-t", "mascot");

  const ears = svgEl(doc, "svg", { viewBox: "0 0 56 56", "aria-hidden": "true", focusable: "false" }, "pip-ears");
  for (const side of ["l", "r"]) {
    const ear = svgEl(doc, "g", {}, "ear " + side);
    const shape = svgEl(doc, "g", side === "r" ? { transform: "translate(56 0) scale(-1 1)" } : {});
    shape.append(
      svgEl(doc, "path", { d: "M3.5 19 C-0.5 9 1.5 -6 8.5 -20 C10.5 -22.5 13.5 -20 14.5 -17 C16.5 -9 21 -1.5 27 6.5 Z", fill: "#b08734", stroke: "#3b2d03", "stroke-width": 2.4, "stroke-linejoin": "round" }, "ear-out"),
      svgEl(doc, "path", { d: "M8.5 9 C6.5 0 8 -9 10.5 -14.5 C13 -8.5 17 -3 21 2.5 C17 4.5 12.5 7 8.5 9 Z", fill: "#6b4e08" }, "ear-in"),
      svgEl(doc, "path", { d: "M10.5 -4 C10.5 -8 11 -10.5 11.8 -12.5", fill: "none", stroke: "#f4d36b", "stroke-width": 1.3, "stroke-linecap": "round", opacity: ".7" }, "ear-hi"));
    ear.append(shape); ears.append(ear);
  }

  const gear = svgEl(doc, "svg", { viewBox: "0 0 56 56", "aria-hidden": "true", focusable: "false" }, "pip-gear");
  const defs = svgEl(doc, "defs");
  const brass = svgEl(doc, "linearGradient", { id: uid + "-brass", x1: 0, y1: 0, x2: 1, y2: 1 });
  brass.append(svgEl(doc, "stop", { offset: 0, "stop-color": "#f4d36b" }), svgEl(doc, "stop", { offset: ".45", "stop-color": "#d9b04a" }), svgEl(doc, "stop", { offset: 1, "stop-color": "#6b4e08" }));
  const glass = svgEl(doc, "linearGradient", { id: uid + "-glass", x1: 0, y1: 0, x2: 1, y2: 1 });
  glass.append(svgEl(doc, "stop", { offset: 0, "stop-color": "#ffffff", "stop-opacity": ".42" }), svgEl(doc, "stop", { offset: 1, "stop-color": "#f5efa6", "stop-opacity": ".10" }));
  const lensClip = svgEl(doc, "clipPath", { id: uid + "-lens" });
  lensClip.append(svgEl(doc, "circle", { cx: 38, cy: 20, r: 8.6 }));
  defs.append(brass, glass, lensClip);
  const lupe = svgEl(doc, "g", {}, "acc lupe"), lupeIn = svgEl(doc, "g", {}, "acc-in");
  const sheenClip = svgEl(doc, "g", { "clip-path": "url(#" + uid + "-lens)" });
  sheenClip.append(svgEl(doc, "rect", { x: 20, y: 6, width: 5, height: 28, fill: "#ffffff", opacity: ".7", transform: "rotate(28 38 20)" }, "sheen"));
  lupeIn.append(
    svgEl(doc, "line", { x1: 44.5, y1: 26.5, x2: 53, y2: 34.5, stroke: "#3b2d03", "stroke-width": 5.2, "stroke-linecap": "round" }),
    svgEl(doc, "line", { x1: 44.5, y1: 26.5, x2: 53, y2: 34.5, stroke: "url(#" + uid + "-brass)", "stroke-width": 2.6, "stroke-linecap": "round" }, "handle"),
    svgEl(doc, "circle", { cx: 38, cy: 20, r: 9.6, fill: "url(#" + uid + "-glass)", stroke: "#3b2d03", "stroke-width": 5 }),
    svgEl(doc, "circle", { cx: 38, cy: 20, r: 9.6, fill: "none", stroke: "url(#" + uid + "-brass)", "stroke-width": 2.6 }, "rim"),
    sheenClip,
    svgEl(doc, "path", { d: "M32.6 17.2 A6.2 6.2 0 0 1 36.2 13.9", fill: "none", stroke: "#fff", "stroke-width": 1.5, "stroke-linecap": "round", opacity: ".9" }, "glint"));
  lupe.append(lupeIn);
  const brille = svgEl(doc, "g", {}, "acc brille"), brilleIn = svgEl(doc, "g", {}, "acc-in");
  const frame = { fill: "rgba(244,211,107,.26)", stroke: "#3b2d03", "stroke-width": 2.3 };
  brilleIn.append(
    svgEl(doc, "path", { d: "M10.6 19 L3.8 16.6 M45.4 19 L52.2 16.6", fill: "none", stroke: "#3b2d03", "stroke-width": 1.9, "stroke-linecap": "round" }, "temples"),
    svgEl(doc, "path", { d: "M25.6 19.4 Q28 16.9 30.4 19.4", fill: "none", stroke: "#3b2d03", "stroke-width": 2, "stroke-linecap": "round" }, "bridge"),
    svgEl(doc, "circle", { cx: 18, cy: 20, r: 7.8, ...frame }, "lens"), svgEl(doc, "circle", { cx: 38, cy: 20, r: 7.8, ...frame }, "lens"),
    svgEl(doc, "path", { d: "M13.2 17.4 A5.6 5.6 0 0 1 16.6 14.9 M33.2 17.4 A5.6 5.6 0 0 1 36.6 14.9", fill: "none", stroke: "#fff", "stroke-width": 1.4, "stroke-linecap": "round", opacity: ".85" }, "glint"));
  brille.append(brilleIn);
  gear.append(defs, lupe, brille);

  const face = doc.createElement("div"); face.className = "pip-face";
  for (const c of ["eye l", "eye r", "nose"]) { const s = doc.createElement("span"); s.className = c; face.append(s); }
  face.append(gear);
  const body = doc.createElement("div"); body.className = "pip-body";
  body.append(ears, face); mascot.append(body); row.append(mascot); dock.append(row);
  return { dock, mascot };
}

/** Unit vector (-1..1) from Pip's centre towards the pointer; drives --pip-look-x / --pip-look-y (eye tracking). */
export function lookVector(rect, x, y, reach = 220) {
  const cx = rect.left + rect.width / 2, cy = rect.top + rect.height / 2;
  const clamp = (v) => Math.max(-1, Math.min(1, v));
  return { x: clamp((x - cx) / reach), y: clamp((y - cy) / reach) };
}
const setVar = (el, k, v) => { if (el && el.style && typeof el.style.setProperty === "function") el.style.setProperty(k, v); };
/** Jump-flip salto (Web Animations). Respects prefers-reduced-motion. Returns true when it started. */
export function salto(mascot, win) {
  if (!mascot || typeof mascot.animate !== "function") return false;
  if (win && win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches) return false;
  mascot.animate([
    { transform: "translateY(0) rotate(0deg) scale(1,1)" },
    { transform: "translateY(5px) rotate(0deg) scale(1.08,.9)", offset: 0.14 },
    { transform: "translateY(-34px) rotate(190deg) scale(.96,1.06)", offset: 0.5 },
    { transform: "translateY(0) rotate(360deg) scale(1.1,.9)", offset: 0.86 },
    { transform: "translateY(0) rotate(360deg) scale(1,1)" },
  ], { duration: 950, easing: "cubic-bezier(.34,1.2,.64,1)" });
  return true;
}

// ---------------------------------------------------------------------------------------------
// DOM app (safe DOM only: createElement / textContent, never raw markup strings)
// ---------------------------------------------------------------------------------------------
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

export const NAV_LINKS = Object.freeze([["insights.html", "Insights"], ["pip-demo.html", "Pip demo"], ["onboarding.html", "Onboarding"]]);

export function createBuilderApp({ doc, root, win = null, params = null, now = () => new Date() }) {
  const apiMode = params && params.get ? params.get("api") || "mock" : "mock";
  const first = PRESETS[0];
  const state = {
    tab: "builder", spec: { ...defaultSpec(), ...loadPreset(first.id).spec }, sentence: first.sentence, understood: [], sentenceError: "",
    sample: "", sampleApp: first.sampleApp, sim: null, ran: null, kwDraft: "", guardDraft: "", notice: "", strip: "",
    timeline: cloneTimeline(), filter: "all", saved: null, presetId: first.id,
  };
  const app = { state, apiMode };
  const timers = [];
  const later = (fn, ms) => { const t = (win && win.setTimeout ? win.setTimeout.bind(win) : setTimeout)(fn, ms); timers.push(t); return t; };

  // persistent Pip + pill (kept across renders so the animations never restart on a keystroke)
  const { dock, mascot } = buildMascotDock(doc, MASCOT_FOR.builder);
  const pillNode = h(doc, "div", { class: "pip-pill bld-pill", "data-t": "pill", role: "status", "aria-live": "polite" });
  const stage = h(doc, "section", { class: "card bld-stage", "data-t": "stage", "aria-label": "Pip live preview" });
  let lastPillKey = "";

  const card = () => buildRoutineCard(state.spec);
  const mascotState = () => (state.saved ? MASCOT_FOR.saved : MASCOT_FOR[state.tab === "log" ? "log" : "builder"]);

  function currentPill() {
    if (state.tab === "log") {
      const s = summarize(state.timeline);
      if (state.strip) return { tone: "done", text: state.strip, sub: "", hint: "", badge: "Undone", buttons: [] };
      return { tone: "quiet", text: "Reviewing the Trust Log", sub: s.text, hint: "", badge: "Brille on", buttons: [] };
    }
    return pillView(state.spec, state.sim, state.ran);
  }
  function paintPill() {
    const v = currentPill();
    pillNode.setAttribute("data-tone", v.tone);
    pillNode.replaceChildren();
    pillNode.append(h(doc, "span", { class: "pip-text", "data-t": "pill-text", text: v.text }));
    if (v.sub) pillNode.append(h(doc, "span", { class: "pip-sub", "data-t": "pill-sub", text: v.sub }));
    for (const b of v.buttons) pillNode.append(h(doc, "button", { type: "button", class: "pip-btn" + (b.primary ? " primary" : ""), "data-t": "pill-btn", "data-action": b.id, onclick: () => app.pillAction(b.id), text: b.label }));
    if (v.hint) pillNode.append(h(doc, "span", { class: "pip-hint", text: v.hint }));
    if (v.badge) pillNode.append(h(doc, "span", { class: "pip-badge", text: v.badge }));
    const key = v.tone + "|" + v.text;
    if (key !== lastPillKey && pillNode.style) { pillNode.style.animation = "none"; void pillNode.offsetWidth; pillNode.style.animation = ""; }
    lastPillKey = key;
    dock.setAttribute("data-mascot", mascotState());
  }
  function celebrate(message) {
    state.saved = message || "saved";
    salto(mascot, win);
    paintPill();
    later(() => { state.saved = null; paintPill(); }, 1900);
  }

  // ---- actions (all pure state changes + render) ----
  app.showTab = (id) => { state.tab = id === "log" ? "log" : "builder"; state.notice = ""; render(); };
  app.setSentence = (v) => { state.sentence = String(v); };
  function patchSpec(patch) { state.spec = applyPatch(state.spec, patch); state.sim = null; state.ran = null; resim(); }
  function resim() { state.sim = state.sample.trim() ? simulate(state.spec, state.sample, { app: state.sampleApp }) : null; state.ran = null; }
  app.readSentence = () => {
    const r = specFromSentence(state.sentence, state.spec);
    if (!r.ok) { state.sentenceError = r.error; state.understood = []; render(); return r; }
    state.spec = r.spec; state.understood = r.understood; state.sentenceError = ""; state.presetId = ""; state.notice = "Filled the controls from your sentence. Check them below.";
    if (!appAllowed(state.spec, state.sampleApp)) state.sampleApp = state.spec.surfaces[0];
    resim(); render(); return r;
  };
  app.loadPreset = (id) => {
    const p = loadPreset(id); if (!p) return false;
    state.spec = { ...defaultSpec(), ...p.spec }; state.sentence = p.sentence; state.sample = p.sample; state.sampleApp = p.sampleApp;
    state.presetId = id; state.understood = []; state.sentenceError = ""; state.notice = "Loaded the preset \u201C" + PRESETS.find((x) => x.id === id).label + "\u201D.";
    resim(); render(); return true;
  };
  app.toggleSurface = (id) => {
    const on = state.spec.surfaces.includes(id);
    let next = on ? state.spec.surfaces.filter((x) => x !== id) : [...state.spec.surfaces, id];
    if (!next.length) { state.notice = "Keep at least one app selected."; render(); return; }
    patchSpec({ surfaces: next }); if (!appAllowed(state.spec, state.sampleApp)) state.sampleApp = state.spec.surfaces[0]; resim(); render();
  };
  app.toggleKeyword = (k) => { patchSpec({ keywords: state.spec.keywords.includes(k) ? state.spec.keywords.filter((x) => x !== k) : [...state.spec.keywords, k] }); render(); };
  app.toggleGuard = (g) => { patchSpec({ guards: state.spec.guards.includes(g) ? state.spec.guards.filter((x) => x !== g) : [...state.spec.guards, g] }); render(); };
  const addTo = (list, v) => { const w = clean(v).trim().replace(/\s+/g, " ").slice(0, 40); return w && !list.some((x) => x.toLowerCase() === w.toLowerCase()) ? [...list, /^[A-Za-z]{1,4}-$/.test(w) ? w.toUpperCase() : w] : null; };
  app.addKeyword = (v) => { const n = addTo(state.spec.keywords, v); state.kwDraft = ""; if (n) patchSpec({ keywords: n }); render(); };
  app.addGuard = (v) => { const n = addTo(state.spec.guards, v); state.guardDraft = ""; if (n) patchSpec({ guards: n }); render(); };
  app.setAction = (id) => { patchSpec({ action: id }); render(); };
  app.setQueue = (v) => { patchSpec({ queue: String(v).slice(0, 30) }); render(); };
  app.setTrust = (id) => { patchSpec({ trust: id }); render(); };
  app.setTitle = (v) => { state.spec = { ...state.spec, title: String(v), titleTouched: Boolean(String(v).trim()) }; if (!state.spec.titleTouched) state.spec.title = titleFor(state.spec); render(); };
  app.setSample = (v) => { state.sample = String(v); resim(); render(); };
  app.setSampleApp = (id) => { state.sampleApp = id; resim(); render(); };
  app.pillAction = (id) => {
    if (id === "run") { state.ran = "ran"; celebrate(); render(); }
    else if (id === "dismiss") { state.ran = "dismissed"; paintPill(); render(); }
    else if (id === "undo") { state.ran = null; if (state.sim && state.sim.mode === "auto") state.sim = { ...state.sim, mode: "ask" }; state.notice = "Undone. Pip would ask first again."; paintPill(); render(); }
  };

  async function toClipboard(text) {
    const nav = win && win.navigator;
    if (nav && nav.clipboard && nav.clipboard.writeText) { await nav.clipboard.writeText(text); return true; }
    return false;
  }
  app.copyJson = async () => {
    const c = card(), name = fileNameOf(c);
    let ok = false;
    try { ok = await toClipboard(cardToJson(c)); } catch { ok = false; }
    state.notice = ok ? "Copied routines/" + name + " to your clipboard." : "Couldn't reach the clipboard. Select the JSON below and copy it by hand.";
    if (ok) celebrate();
    render(); return ok;
  };
  app.download = () => {
    const c = card(), name = fileNameOf(c);
    const W = win || {};
    if (!W.Blob || !W.URL || !W.URL.createObjectURL) { state.notice = "Downloads aren't available here. Use Copy JSON instead."; render(); return false; }
    const url = W.URL.createObjectURL(new W.Blob([cardToJson(c)], { type: "application/json" }));
    const a = h(doc, "a", { href: url, download: name, class: "sr-only", "data-t": "download-link" });
    root.append(a); a.click(); if (a.remove) a.remove();
    later(() => W.URL.revokeObjectURL && W.URL.revokeObjectURL(url), 1000);
    state.notice = "Downloaded " + name + ". Drop it into backend/recall/routines/ when you're happy with it.";
    celebrate(); render(); return true;
  };
  app.setFilter = (id) => { state.filter = FILTERS.some((f) => f.id === id) ? id : "all"; render(); };
  app.undo = (id) => {
    const r = undoEntry(state.timeline, id);
    state.strip = r.ok ? r.message : ""; state.notice = r.ok ? "" : r.error;
    paintPill(); render(); return r;
  };
  app.dismissStrip = () => { state.strip = ""; paintPill(); render(); };

  // ---- rendering ----
  const chipBtn = (label, pressed, onclick, extra = {}) => h(doc, "button", { type: "button", class: "bld-chip" + (extra.dashed ? " dashed" : ""), "aria-pressed": pressed ? "true" : "false", onclick, ...extra.attrs, text: label });

  function renderStage() {
    stage.replaceChildren(
      h(doc, "div", { class: "bld-stage-pip" }, dock),
      h(doc, "div", { class: "bld-stage-main" },
        h(doc, "div", { class: "lbl", text: state.tab === "log" ? "Pip is checking the Trust Log" : "Live pill preview" }),
        pillNode,
        h(doc, "p", { class: "muted bld-stage-note", text: state.tab === "log" ? "Brille on: Pip looks closely at what it did and what it chose not to do." : "Lupe on: this is exactly how Pip's pill will look for the routine you are building." })));
  }

  function renderQuick() {
    const ta = h(doc, "textarea", { class: "bld-input bld-textarea", rows: 3, "data-t": "sentence", "data-focus": "sentence", id: "bld-sentence", value: state.sentence, "aria-describedby": "bld-sentence-help",
      placeholder: "When in Outlook or Slack a customer mentions a payment date, schedule a follow-up for the next workday, ask me first",
      oninput: (e) => app.setSentence(e.target.value), onkeydown: (e) => { if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) { e.preventDefault(); app.setSentence(e.target.value); app.readSentence(); } } });
    return h(doc, "section", { class: "card bld-card", "data-t": "quick", "aria-labelledby": "bld-quick-h" },
      h(doc, "div", { class: "lbl", text: "Quick mode" }), h(doc, "h2", { id: "bld-quick-h", text: "Say it in one sentence" }),
      h(doc, "label", { class: "sr-only", for: "bld-sentence", text: "Describe the routine in one sentence" }), ta,
      h(doc, "p", { class: "muted", id: "bld-sentence-help", text: "Name the app, what to look for, what Pip should do, and when to stay quiet (\u201Cunless they say already paid\u201D)." }),
      h(doc, "div", { class: "actions" }, h(doc, "button", { type: "button", class: "btn primary", "data-act": "read-sentence", onclick: () => { app.setSentence(ta.value); app.readSentence(); }, text: "Fill the controls" })),
      state.sentenceError ? h(doc, "p", { class: "bld-error", role: "status", "data-t": "sentence-error", text: state.sentenceError }) : null,
      state.understood.length ? h(doc, "ul", { class: "bld-understood", "data-t": "understood", "aria-label": "What Pip understood" }, state.understood.map((u) => h(doc, "li", { text: u }))) : null,
      h(doc, "div", { class: "lbl bld-sub", text: "Or start from a preset" }),
      h(doc, "div", { class: "bld-presets", role: "group", "aria-label": "Starter presets" }, PRESETS.map((p) => h(doc, "button", { type: "button", class: "bld-preset", "data-t": "preset", "data-preset": p.id, "aria-pressed": state.presetId === p.id ? "true" : "false", onclick: () => app.loadPreset(p.id), text: p.label }))));
  }

  function chipEditor({ title, hintText, list, suggestions, toggle, draftKey, add, placeholder, id, kind }) {
    const input = h(doc, "input", { type: "text", class: "bld-input", id, "data-focus": id, "data-t": kind + "-input", value: state[draftKey], placeholder, maxlength: "40", "aria-label": title + ": add your own",
      oninput: (e) => { state[draftKey] = e.target.value; }, onkeydown: (e) => { if (e.key === "Enter") { e.preventDefault(); add(e.target.value); } } });
    return h(doc, "fieldset", { class: "bld-field", "data-t": kind },
      h(doc, "legend", { text: title }), hintText ? h(doc, "p", { class: "muted bld-hint", text: hintText }) : null,
      h(doc, "div", { class: "bld-chips" },
        list.map((k) => chipBtn(k, true, () => toggle(k), { attrs: { "data-t": kind + "-chip", "data-word": k, title: "Click to remove" } })),
        suggestions.filter((s) => !list.includes(s)).map((s) => chipBtn("+ " + s, false, () => toggle(s), { dashed: true, attrs: { "data-t": kind + "-suggest", "data-word": s, title: "Click to add" } }))),
      h(doc, "div", { class: "bld-add" }, input, h(doc, "button", { type: "button", class: "btn ghost", "data-act": "add-" + kind, onclick: () => add(input.value), text: "Add" })));
  }

  function renderControls() {
    const s = state.spec;
    return h(doc, "section", { class: "card bld-card", "data-t": "controls", "aria-labelledby": "bld-ctl-h" },
      h(doc, "div", { class: "lbl", text: "Fine-tune" }), h(doc, "h2", { id: "bld-ctl-h", text: "Apps, triggers and action" }),
      h(doc, "fieldset", { class: "bld-field", "data-t": "surfaces" }, h(doc, "legend", { text: "Where Pip may look" }),
        h(doc, "div", { class: "bld-chips" }, SURFACES.map((x) => chipBtn(x.label, s.surfaces.includes(x.id), () => app.toggleSurface(x.id), { attrs: { "data-t": "surface", "data-surface": x.id } })))),
      chipEditor({ title: "Trigger words", hintText: "Pip acts only when one of these shows up.", list: s.keywords, suggestions: KEYWORD_SUGGESTIONS, toggle: app.toggleKeyword, draftKey: "kwDraft", add: app.addKeyword, placeholder: "e.g. payment date, urgent, O-", id: "bld-kw", kind: "keyword" }),
      chipEditor({ title: "Stay quiet if it says", hintText: "A guard (never_if). Pip holds back and tells you why.", list: s.guards, suggestions: GUARD_SUGGESTIONS, toggle: app.toggleGuard, draftKey: "guardDraft", add: app.addGuard, placeholder: "e.g. already paid", id: "bld-guard", kind: "guard" }),
      h(doc, "fieldset", { class: "bld-field", "data-t": "actions" }, h(doc, "legend", { text: "What Pip does" }),
        h(doc, "div", { class: "seg bld-seg", role: "group", "aria-label": "Action" }, ACTIONS.map((a) => h(doc, "button", { type: "button", class: "seg-btn", "data-t": "action", "data-action": a.id, "aria-pressed": s.action === a.id ? "true" : "false", onclick: () => app.setAction(a.id), text: a.label }))),
        s.action === "route_queue" ? h(doc, "div", { class: "bld-queue" }, h(doc, "label", { class: "bld-label", for: "bld-queue", text: "Queue name" }),
          h(doc, "input", { type: "text", class: "bld-input", id: "bld-queue", "data-focus": "bld-queue", "data-t": "queue-input", value: s.queue, maxlength: "30", placeholder: "Queue name", oninput: (e) => app.setQueue(e.target.value) })) : null,
        s.action === "draft_reply" ? h(doc, "p", { class: "muted bld-hint", text: "Drafts always wait for your Confirm & Send. Pip never sends on its own." }) : null),
      h(doc, "fieldset", { class: "bld-field", "data-t": "trust" }, h(doc, "legend", { text: "How much Pip may do alone" }),
        h(doc, "div", { class: "seg bld-seg", role: "group", "aria-label": "Trust level" }, TRUST_LEVELS.map((t) => h(doc, "button", { type: "button", class: "seg-btn", "data-t": "trust-btn", "data-trust": t.id, "aria-pressed": s.trust === t.id ? "true" : "false", onclick: () => app.setTrust(t.id), text: t.label }))),
        h(doc, "p", { class: "muted bld-hint", text: s.trust === "auto_when_sure" ? "Only undoable actions can run alone (follow-up, route, log). The card is saved as ask_first until you confirm it." : "Default. Pip offers, you press \u2325\u2192 or Run." })),
      h(doc, "div", { class: "bld-field" }, h(doc, "label", { class: "bld-label", for: "bld-title", text: "Routine name" }),
        h(doc, "input", { type: "text", class: "bld-input", id: "bld-title", "data-focus": "bld-title", "data-t": "title-input", value: s.title, maxlength: "70", oninput: (e) => app.setTitle(e.target.value) })));
  }

  function resultBlock() {
    const sim = state.sim;
    if (!sim || sim.kind === "idle") return h(doc, "p", { class: "muted", "data-t": "sim-result", "data-kind": "idle", text: "Type or paste a message to see what Pip would do." });
    if (sim.kind === "offer") return h(doc, "div", { class: "bld-result offer", "data-t": "sim-result", "data-kind": "offer", role: "status" },
      h(doc, "b", { text: "Pip would " + (sim.mode === "auto" ? "do this and tell you: " : "offer: ") + sim.text }), h(doc, "span", { class: "muted", text: sim.why }));
    return h(doc, "div", { class: "bld-result " + (sim.kind === "held_back" ? "held" : "quiet"), "data-t": "sim-result", "data-kind": sim.kind, role: "status" },
      h(doc, "b", { text: sim.kind === "held_back" ? "Held back: " + sim.note : "Stays quiet: " + sim.note }),
      h(doc, "span", { class: "muted", text: sim.kind === "held_back" ? "Pip shows a calm note and does nothing." : "Nothing is shown." }));
  }

  function renderSimulator() {
    const appsSel = SURFACES.filter((x) => state.spec.surfaces.includes(x.id) || state.spec.surfaces.includes("any"));
    const choices = state.spec.surfaces.includes("any") ? SURFACES : appsSel;
    const ta = h(doc, "textarea", { class: "bld-input bld-textarea", rows: 3, "data-t": "sample", "data-focus": "sample", id: "bld-sample", value: state.sample, placeholder: "Paste a message, e.g. We already paid this yesterday",
      oninput: (e) => app.setSample(e.target.value) });
    return h(doc, "section", { class: "card bld-card", "data-t": "simulator", "aria-labelledby": "bld-sim-h" },
      h(doc, "div", { class: "lbl", text: "Test box" }), h(doc, "h2", { id: "bld-sim-h", text: "Try it on a sample message" }),
      h(doc, "div", { class: "seg small bld-seg", role: "group", "aria-label": "The sample comes from" },
        choices.map((x) => h(doc, "button", { type: "button", class: "seg-btn", "data-t": "sample-app", "data-app": x.id, "aria-pressed": state.sampleApp === x.id ? "true" : "false", onclick: () => app.setSampleApp(x.id), text: x.label }))),
      h(doc, "label", { class: "sr-only", for: "bld-sample", text: "Sample message" }), ta,
      h(doc, "div", { class: "bld-chips" }, ["We already paid this yesterday", "We'll wire it next Tuesday", "Hello, thanks for your message"].map((t) => chipBtn(t, state.sample === t, () => { state.sample = t; resim(); render(); }, { dashed: true, attrs: { "data-t": "sample-chip" } }))),
      resultBlock());
  }

  function renderOutput() {
    const c = card(), errs = validateCard(c), json = cardToJson(c), name = fileNameOf(c);
    return h(doc, "section", { class: "card bld-card bld-output", "data-t": "output", "aria-labelledby": "bld-out-h" },
      h(doc, "div", { class: "lbl", text: "routines/" + name }), h(doc, "h2", { id: "bld-out-h", text: "Your routine card" }),
      h(doc, "p", { class: "sentence", "data-t": "spec-sentence", text: sentenceOfSpec(state.spec) }),
      h(doc, "div", { class: "bld-badges" },
        h(doc, "span", { class: "chip " + (errs.length ? "sim" : "live"), "data-t": "schema-badge", text: errs.length ? errs.length + " schema problem(s)" : "schema_version 1 \u00B7 valid" }),
        h(doc, "span", { class: "pill new", text: "status: draft" }), h(doc, "span", { class: "pill ask", text: "confirmed_by_user: false" })),
      errs.length ? h(doc, "ul", { class: "bld-understood", "data-t": "schema-errors" }, errs.map((e) => h(doc, "li", { text: e }))) : null,
      h(doc, "pre", { class: "bld-json", "data-t": "json", tabindex: "0", "aria-label": "Routine card JSON" }, h(doc, "code", { text: json })),
      h(doc, "div", { class: "actions" },
        h(doc, "button", { type: "button", class: "btn primary", "data-act": "copy-json", onclick: () => app.copyJson(), text: "Copy JSON" }),
        h(doc, "button", { type: "button", class: "btn", "data-act": "download", onclick: () => app.download(), text: "Download " + name })),
      h(doc, "p", { class: "muted", text: "Saved as a draft. Pip only uses it after a person checks it (status active + confirmed_by_user true). Nothing is written to your repo from here." }));
  }

  function renderBuilder() {
    return h(doc, "section", { class: "screen", "data-t": "builder", "aria-labelledby": "bld-h" },
      h(doc, "div", { class: "screen-head" }, h(doc, "div", {}, h(doc, "h1", { id: "bld-h", text: "New routine" }),
        h(doc, "p", { class: "sub", text: "Teach Pip a habit in one sentence, fine-tune it, test it, then export a draft card. Nothing runs or sends from this screen." }))),
      h(doc, "div", { class: "bld-grid" }, h(doc, "div", { class: "bld-col" }, renderQuick(), renderControls(), renderSimulator()), h(doc, "div", { class: "bld-col bld-sticky" }, renderOutput())));
  }

  function entryRow(e) {
    const quiet = e.kind === "quiet", undone = Boolean(e.undone);
    return h(doc, "li", { class: "bld-entry " + (quiet ? "quiet" : undone ? "undone" : "acted"), "data-t": "entry", "data-id": e.id, "data-kind": e.kind, "data-undone": undone ? "true" : "false" },
      h(doc, "span", { class: "bld-dot", "aria-hidden": "true" }),
      h(doc, "div", { class: "bld-entry-body" },
        h(doc, "div", { class: "bld-entry-top" }, h(doc, "b", { class: "bld-entry-title", text: e.title }), h(doc, "time", { class: "bld-time", datetime: e.at, text: e.at.slice(11) })),
        h(doc, "p", { class: "muted bld-entry-detail", text: e.detail }),
        h(doc, "div", { class: "bld-entry-meta" },
          h(doc, "span", { class: "pill " + (quiet ? "new" : undone ? "ask" : "auto"), "data-t": "kind-badge", text: quiet ? "Stayed quiet" : undone ? "Undone" : "Acted" }),
          quiet ? h(doc, "span", { class: "chip sim", "data-t": "reason-badge", "data-reason": e.reason, text: reasonLabel(e.reason) }) : null,
          h(doc, "span", { class: "bld-routine", text: e.routine }),
          !quiet && !undone ? h(doc, "button", { type: "button", class: "btn ghost bld-undo", "data-act": "undo", "data-id": e.id, "aria-label": "Undo: " + e.title, onclick: () => app.undo(e.id), text: "Undo" }) : null)));
  }
  function renderLog() {
    const sum = summarize(state.timeline), rows = filterEntries(state.timeline, state.filter), groups = dayGroups(rows);
    return h(doc, "section", { class: "screen", "data-t": "timeline", "aria-labelledby": "log-h" },
      h(doc, "div", { class: "screen-head" }, h(doc, "div", {}, h(doc, "h1", { id: "log-h", text: "Trust Log" }),
        h(doc, "p", { class: "sub", text: "What Pip did, and every time it chose to stay quiet. Undo is one click. No pop-ups, ever." }))),
      h(doc, "div", { class: "bld-sum", "data-t": "summary", role: "group", "aria-label": "Summary" },
        [["acted", "Acted", sum.acted], ["quiet", "Stayed quiet", sum.quiet], ["undone", "Undone", sum.undone]].map(([k, l, n]) => h(doc, "div", { class: "bld-sum-tile", "data-t": "sum", "data-sum": k }, h(doc, "b", { "data-t": "sum-num", text: String(n) }), h(doc, "span", { text: l })))),
      h(doc, "div", { class: "seg bld-seg", role: "group", "aria-label": "Filter the log" },
        FILTERS.map((f) => h(doc, "button", { type: "button", class: "seg-btn", "data-t": "filter", "data-filter": f.id, "aria-pressed": state.filter === f.id ? "true" : "false", onclick: () => app.setFilter(f.id), text: f.label + " (" + sum[f.id === "all" ? "all" : f.id] + ")" }))),
      state.strip ? h(doc, "div", { class: "bld-strip", "data-t": "undo-strip", role: "status", "aria-live": "polite" }, h(doc, "span", { class: "dot", "aria-hidden": "true" }), h(doc, "span", { class: "txt", text: state.strip }),
        h(doc, "button", { type: "button", class: "btn ghost", "data-act": "dismiss-strip", onclick: () => app.dismissStrip(), text: "OK" })) : null,
      rows.length ? h(doc, "div", { class: "bld-days" }, groups.map((g) => h(doc, "section", { class: "bld-day", "data-t": "day", "aria-label": g.label },
        h(doc, "h2", { class: "bld-day-h", text: g.label }), h(doc, "ol", { class: "bld-tl", "data-t": "timeline-list" }, g.entries.map(entryRow)))))
        : h(doc, "div", { class: "card empty", "data-t": "log-empty", role: "status", text: "Nothing here yet for this filter." }));
  }

  function render() {
    const active = doc.activeElement && doc.activeElement.getAttribute ? doc.activeElement.getAttribute("data-focus") : null;
    const caret = active && doc.activeElement.selectionStart != null ? doc.activeElement.selectionStart : null;
    const tabs = h(doc, "div", { class: "tabs", role: "tablist", "aria-label": "Builder screens" },
      [["builder", "New Routine"], ["log", "Trust Log"]].map(([id, label]) => h(doc, "button", { type: "button", role: "tab", class: "tab", "data-t": "tab", "data-tab": id, "aria-selected": state.tab === id ? "true" : "false", onclick: () => app.showTab(id), text: label })));
    const q = "?api=" + encodeURIComponent(apiMode);
    const nav = h(doc, "nav", { class: "bld-nav", "aria-label": "Other Pip screens" }, NAV_LINKS.map(([href, label]) => h(doc, "a", { class: "bld-link", "data-t": "nav-link", href: href + q, text: label })),
      h(doc, "span", { class: "chip sim", "data-t": "api-badge", title: "This screen has no backend route yet, so everything is a labelled simulation.", text: apiMode === "mock" ? "?api=mock \u00B7 simulated" : "?api=" + apiMode + " \u00B7 simulated (no live route yet)" }));
    const header = h(doc, "header", { class: "top" }, h(doc, "div", { class: "brand" }, h(doc, "span", { class: "dotlogo", "aria-hidden": "true" }), h(doc, "b", { text: "Pip" })), tabs, nav);
    const live = h(doc, "div", { class: "sr-only", "data-t": "notice", role: "status", "aria-live": "polite", text: state.notice });
    const visible = state.notice ? h(doc, "div", { class: "notice", "data-t": "notice-visible", text: state.notice }) : null;
    renderStage(); paintPill();
    root.replaceChildren(...[header, stage, visible, h(doc, "main", { class: "page", "data-tab": state.tab }, state.tab === "builder" ? renderBuilder() : renderLog()), live].filter(Boolean));
    if (active) { const n = root.querySelector('[data-focus="' + active + '"]'); if (n && n.focus) { n.focus(); if (caret != null && n.setSelectionRange) { try { n.setSelectionRange(caret, caret); } catch { /* ignore */ } } } }
  }
  app.render = render;

  // eye tracking + breathing live in CSS vars/classes; the pointer only sets two numbers
  let raf = 0, ptr = null;
  function onPointer(e) {
    ptr = { x: e.clientX, y: e.clientY };
    if (raf || !win || !win.requestAnimationFrame) { if (!win || !win.requestAnimationFrame) applyLook(); return; }
    raf = win.requestAnimationFrame(() => { raf = 0; applyLook(); });
  }
  function applyLook() {
    if (!ptr || !mascot.getBoundingClientRect) return;
    if (win && win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const v = lookVector(mascot.getBoundingClientRect(), ptr.x, ptr.y);
    setVar(mascot, "--pip-look-x", v.x.toFixed(3)); setVar(mascot, "--pip-look-y", v.y.toFixed(3));
  }
  app.onPointer = onPointer;
  app.destroy = () => { for (const t of timers) (win && win.clearTimeout ? win.clearTimeout.bind(win) : clearTimeout)(t); if (win && win.removeEventListener) win.removeEventListener("pointermove", onPointer); };
  app.init = () => {
    const p = loadPreset(first.id); state.sample = p.sample; resim();
    if (win && win.addEventListener) win.addEventListener("pointermove", onPointer, { passive: true });
    render(); return app;
  };
  return app;
}

/** Page bootstrap used by builder.html: ?api=mock (default; this screen has no live route yet) */
export function mountBuilder({ doc = document, win = window, root = doc.getElementById("app") } = {}) {
  const params = new URLSearchParams(win.location.search);
  return createBuilderApp({ doc, root, win, params }).init();
}
