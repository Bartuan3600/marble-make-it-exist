// Pip first-run onboarding + Judge Demo Control Deck — standalone "Soft Ambient Companion" views.
// Pure logic first (createPipDemo: a scripted, clearly-labelled simulation controller that drives the REAL Pip mascot + pill
// from pip-ui.mjs), then a small safe-DOM renderer (createOnboardingApp, textContent and createElement only), then the browser mount.
//
//   View 1  First-run onboarding: 1 where Pip may watch · 2 try the one shortcut ⌥→ · 3 you're ready
//   View 2  Judge Demo Control Deck: four one-click stage scenarios, keys 1–4, Shift+D drawer from anywhere
//
// Nothing here reads real mail: the sample email and the cases are scripted and the pill carries the "Simulated" badge.
import { initialState, MODES, ACCEPT_KEY, choiceLabel, notesView, MAX_NOTES } from "./pill-state.mjs";
import { keyToAction, HIDDEN_MODES } from "./keys.mjs";
import { mountPip } from "./pip-ui.mjs";

// ------------------------------------------------------------------------------------------------ data

export const APPS = Object.freeze([
  { id: "mail", name: "Mail / Outlook", hint: "Replies about invoices, dates and payments", initial: "M" },
  { id: "browser", name: "Chrome / Browser", hint: "Web shops, order pages, online invoices", initial: "C" },
  { id: "sheets", name: "Excel / Numbers", hint: "Payment lists and trackers", initial: "E" },
  { id: "chat", name: "Slack / Teams", hint: "Quick threads with customers and team", initial: "S" },
  { id: "invoice", name: "Invoice Desk", hint: "Your invoice and purchase workspace", initial: "I" },
]);
export const DEFAULT_APPS = Object.freeze(["mail", "browser", "invoice"]);
export const PRIVACY_LINE = "Password fields & private windows are always skipped · nothing leaves your machine without approval";
export const STEPS = Object.freeze([
  { id: 1, label: "Where Pip may watch" },
  { id: 2, label: "Your one shortcut" },
  { id: 3, label: "You're ready" },
]);
export const TRUST_DEFAULTS = Object.freeze([
  { id: "ask", pill: "Ask me first", text: "Every new routine starts in ask-first mode. Pip never acts on its own until you say so." },
  { id: "undo", pill: "One-click Undo", text: "Anything Pip did can be taken back from the quiet bar above Pip." },
  { id: "quiet", pill: "Quiet when unsure", text: "If Pip is not sure, or you are typing, it stays silent and logs why." },
]);
export const LINKS = Object.freeze([
  { id: "insights", label: "Insights & Routines", href: "insights.html" },
  { id: "builder", label: "Routine Builder", href: "builder.html" },
  { id: "pipdemo", label: "Pip demo", href: "pip-demo.html" },
]);
export const EMAIL_SNIPPET = Object.freeze({
  app: "Mail / Outlook", from: "Sarah · Northwind GmbH", subject: "Re: Invoice INV-204",
  body: "Hi team, we'll wire INV-204 next Monday — Sarah", highlight: "next Monday",
});

/** The four stage scenarios. Everything a speaker needs sits in one record: cue line, desk, what Pip does. */
export const SCENARIOS = Object.freeze([
  {
    id: "followup", n: 1, key: "1", title: "Standard follow-up", case_id: "INV-204", outcome: "offer",
    cue: "A customer promised Monday. Watch the pill — one key approves.",
    expect: "Pip offers “Follow up Mon 14 Dec?” → ⌥→ → Salto + “Done: follow-up Mon 14 Dec · Undo”.",
    trust: "Ask me first",
    desk: { app: "Mail / Outlook", header: "INV-204 · Sarah, Northwind GmbH", body: "Hi team, we'll wire INV-204 next Monday — Sarah", highlight: "next Monday", alternatives: [] },
    proposal: { kind: "offer", case_id: "INV-204", pill_text: "Follow up Mon 14 Dec?", what: "Set a follow-up for Mon 14 Dec", why: "Sarah promised payment next Monday.", evidence_quote: "we'll wire INV-204 next Monday", source_summary: "Reply from Sarah · INV-204", receipt_text: "follow-up Mon 14 Dec" },
  },
  {
    id: "quiet", n: 2, key: "2", title: "Silence is a feature", case_id: "INV-209", outcome: "quiet",
    cue: "Now the best part: nothing happens. Pip read “already paid” and stayed out of your way.",
    expect: "No pill, no pop-up. A calm note fades in: “held back: says already paid”.",
    trust: "Quiet when sure it's paid",
    reason: "payment_already_made", quietNote: "held back: says already paid",
    desk: { app: "Mail / Outlook", header: "INV-209 · Already paid", body: "We already paid this on Tuesday. Thanks — Tom", highlight: "already paid this on Tuesday", alternatives: [] },
  },
  {
    id: "question", n: 3, key: "3", title: "Medium-confidence question", case_id: "INV-301", outcome: "question",
    cue: "When Pip is only fairly sure, it asks. You pick — nothing runs on a guess.",
    expect: "Pip asks “Draft polite reminder?” with alternatives: Wait until Friday · Skip.",
    trust: "Ask me first",
    desk: { app: "Mail / Outlook", header: "INV-301 · Ambiguous reply", body: "Thanks for the reminder. We'll see what finance says — maybe later this week?", highlight: "maybe later this week", alternatives: ["Draft polite reminder?", "Wait until Friday", "Skip"] },
    proposal: {
      kind: "question", case_id: "INV-301", pill_text: "Draft polite reminder?", what: "Draft a polite reminder (not sent)", why: "The reply names no firm date.",
      evidence_quote: "maybe later this week", source_summary: "Reply · INV-301", requires_send_confirmation: true, receipt_text: "drafted polite reminder (not sent)",
      alternatives: ["Wait until Friday", "Skip"],
      alt_outcomes: [{ receipt_text: "reminder set for Fri 18 Dec" }, { skip: true, note: "Skipped INV-301" }],
    },
  },
  {
    id: "auto", n: 4, key: "4", title: "Auto-run + 1-click Undo", case_id: "P-104", outcome: "auto",
    cue: "A routine you trusted runs by itself — and one click takes it back.",
    expect: "No question. “Done without asking: routed P-104 to Finance · Undo” → Undo reverts cleanly.",
    trust: "Auto — you trusted it",
    desk: { app: "Invoice Desk", header: "P-104 · Office chairs ×4 · €1,240", body: "Purchase request from Facilities · vendor active · budget ok · routine “Route purchases to Finance”", highlight: "", alternatives: [] },
    proposal: { kind: "offer", case_id: "P-104", pill_text: "Routing P-104…", what: "Route P-104 to Finance", why: "Trusted routine: purchases under €2,000 go to Finance.", evidence_quote: "", source_summary: "Routine · Route purchases to Finance", receipt_text: "routed P-104 to Finance" },
  },
]);
export const scenarioById = (id) => SCENARIOS.find((s) => s.id === id) || null;
/** Step 2 replays scenario 1 under its own id so the two views never confuse each other's status. */
export const TRY_SCENARIO = Object.freeze({ ...SCENARIOS[0], id: "try" });

export const scopeLabel = (n) => "Watching " + n + " app" + (n === 1 ? "" : "s") + " · 100% local";

// ------------------------------------------------------------------------------------------------ controller

/**
 * Scripted Pip controller with the same surface mountPip() (pip-ui.mjs) expects, so the real mascot, pill, quiet notes and
 * motion engine are shown 1:1. State shape = pill-state initialState() + { apps, saltos, scenarioId, lastEvent }.
 */
export function createPipDemo(opts = {}) {
  const schedule = opts.schedule || ((fn, ms) => setTimeout(fn, ms));
  const cancel = opts.cancel || ((t) => clearTimeout(t));
  const now = opts.now || (() => Date.now());
  const T = { wakeMs: 900, noticeMs: 450, autoMs: 1100, doneMs: 2600, transientMs: 2200, quietMs: 7000, noteMs: 15000, ...(opts.timings || {}) };
  let s = { ...initialState(), simulated: true, apps: [...(opts.apps || DEFAULT_APPS)], saltos: 0, lastEvent: null, scenarioId: null, offeredAt: 0 };
  const subs = new Set();
  const listeners = new Set();
  const timers = new Set();
  let idleTimer = null;
  let seq = 0;
  const nid = (p) => p + "-" + ++seq;

  const set = (patch) => { s = { ...s, ...patch }; for (const fn of [...subs]) fn(s); };
  const idleMode = () => (s.watching ? MODES.WATCHING : MODES.OFF);
  const later = (ms, fn) => { const id = schedule(() => { timers.delete(id); fn(); }, ms); timers.add(id); return id; };
  const clearTimers = () => { for (const t of timers) cancel(t); timers.clear(); cancelIdle(); };
  const cancelIdle = () => { if (idleTimer !== null) { cancel(idleTimer); idleTimer = null; } };
  const idleLater = (ms, fn) => { cancelIdle(); idleTimer = schedule(() => { idleTimer = null; fn(); }, ms); };
  const fire = (type, detail = {}, patch = {}) => {
    const ev = { type, ...detail, at: now() };
    set({ ...patch, lastEvent: ev });
    for (const fn of [...listeners]) fn(ev);
    return ev;
  };
  const addHistory = (kind, text, case_id) => [...s.history, { id: nid("h"), kind, text, case_id: case_id || "", ts: now() }].slice(-100);
  const withNote = (note) => [...s.notes.filter((n) => n.id !== note.id), note].slice(-MAX_NOTES);
  const dropNote = (id) => set({ notes: s.notes.filter((n) => n.id !== id) });

  function backToIdle() {
    cancelIdle();
    set({ mode: idleMode(), proposal: null, receipt: null, detailsOpen: false, noteEditing: false, altIndex: -1, note: null, progress: null, elapsedMs: 0, sent: false });
  }
  function transient(mode, note) {
    set({ mode, note, proposal: null, receipt: null, detailsOpen: false, progress: null, altIndex: -1 });
    idleLater(T.transientMs, backToIdle);
  }
  /** Jump-Flip Salto: the motion engine launches on a Watch OFF→ON edge, so approve pulses the edge for one synchronous tick. */
  function salto() {
    const mode = s.mode;
    set({ watching: false, mode });
    set({ watching: true, mode, saltos: s.saltos + 1 });
  }
  function reset() {
    clearTimers();
    fire("reset", {}, { mode: idleMode(), proposal: null, receipt: null, detailsOpen: false, noteEditing: false, altIndex: -1, note: null, progress: null, elapsedMs: 0, notes: [], scenarioId: null });
  }
  function setWatching(on) {
    on = Boolean(on);
    if (on === s.watching) return;
    clearTimers();
    if (on) fire("watch_on", {}, { watching: true, mode: MODES.WATCHING, saltos: s.saltos + 1, proposal: null, receipt: null, note: null });
    else fire("watch_off", {}, { watching: false, mode: MODES.OFF, proposal: null, receipt: null, note: null, notes: [], detailsOpen: false, altIndex: -1, progress: null });
  }
  function setApps(ids) {
    const known = new Set(APPS.map((a) => a.id));
    const next = APPS.map((a) => a.id).filter((id) => (ids || []).includes(id) && known.has(id));
    fire("scope", { apps: next }, { apps: next });
  }
  function offer(proposal, meta = {}) {
    if (!s.watching) return { silent: "watch_off" };
    cancelIdle();
    set({ mode: MODES.OFFER, proposal: { ...proposal }, receipt: null, detailsOpen: false, altIndex: -1, note: null, progress: null, offeredAt: now() });
    fire("offered", { caseId: proposal.case_id, scenarioId: meta.scenarioId || s.scenarioId });
    return { offered: true };
  }
  function complete(p, receiptText, { auto = false, choice = null } = {}) {
    const id = nid("note");
    const text = (auto ? "Done without asking: " : "Done: ") + receiptText;
    const elapsedMs = Math.max(1000, now() - (s.offeredAt || now()));
    cancelIdle();
    set({
      mode: MODES.DONE, proposal: p, receipt: { case_id: p.case_id, receipt_text: receiptText }, elapsedMs, detailsOpen: false, altIndex: -1, progress: null,
      notes: withNote({ id, kind: "done", text, undo_token: "undo-" + id, case_id: p.case_id }),
      history: addHistory(auto ? "auto" : "accepted", text, p.case_id),
    });
    fire(auto ? "auto_done" : choice === null ? "approved" : "chose", { caseId: p.case_id, noteId: id, text, choice });
    if (!auto) salto();
    later(T.noteMs, () => dropNote(id));
    idleLater(T.doneMs, backToIdle);
    return id;
  }
  function accept() {
    if (s.mode !== MODES.OFFER && s.mode !== MODES.ASKING) return false;
    const p = s.proposal;
    if (!p) return false;
    if (p.kind === "question" && s.altIndex >= 0) return choose(s.altIndex);
    complete(p, p.receipt_text || p.what);
    return true;
  }
  function choose(index) {
    if (s.mode !== MODES.OFFER || !s.proposal) return false;
    const p = s.proposal;
    if (index < 0) return accept_default(p);
    const alt = (p.alternatives || [])[index];
    if (alt === undefined) return false;
    const out = (p.alt_outcomes || [])[index] || {};
    if (out.skip) {
      set({ history: addHistory("skipped", out.note || "Skipped " + p.case_id, p.case_id), wavedOff: [...s.wavedOff, p.case_id] });
      fire("skipped", { caseId: p.case_id, choice: index });
      transient(MODES.WAVED_OFF, out.note || "Skipped " + p.case_id);
      return true;
    }
    complete(p, out.receipt_text || choiceLabel(alt), { choice: index });
    return true;
  }
  function accept_default(p) { complete(p, p.receipt_text || p.what, { choice: -1 }); return true; }
  function waveOff() {
    if (s.mode !== MODES.OFFER && s.mode !== MODES.ASKING) return false;
    const p = s.proposal || {};
    set({ history: addHistory("waved_off", "waved off: " + (p.pill_text || p.what || ""), p.case_id), wavedOff: [...s.wavedOff, p.case_id] });
    fire("dismissed", { caseId: p.case_id });
    transient(MODES.WAVED_OFF, "Okay, not now");
    return true;
  }
  function undoNote(id) {
    const n = s.notes.find((x) => x.id === id && x.undo_token);
    if (!n) return false;
    set({ notes: s.notes.filter((x) => x.id !== id), history: addHistory("undone", "undone: " + n.text, n.case_id) });
    fire("undone", { caseId: n.case_id, noteId: id, text: n.text });
    transient(MODES.UNDONE, "Undone: " + n.text.replace(/^Done( without asking)?: /, ""));
    return true;
  }
  function undo() {
    const last = [...s.notes].reverse().find((n) => n.undo_token);
    return last ? undoNote(last.id) : false;
  }
  function stayQuiet(scn) {
    const id = nid("quiet");
    set({
      silentCount: s.silentCount + 1, lastSilentReason: scn.reason,
      notes: withNote({ id, kind: "quiet", text: scn.quietNote, case_id: scn.case_id }),
      history: addHistory("quiet", scn.quietNote, scn.case_id),
    });
    fire("quiet", { caseId: scn.case_id, reason: scn.reason, noteId: id });
    later(T.quietMs, () => dropNote(id));
  }
  function runAuto(scn) {
    cancelIdle();
    set({ mode: MODES.RUNNING, proposal: { ...scn.proposal }, receipt: null, progress: { label: "Routing " + scn.case_id + "…" }, offeredAt: now(), detailsOpen: false });
    fire("running", { caseId: scn.case_id });
    later(T.autoMs, () => complete(scn.proposal, scn.proposal.receipt_text, { auto: true }));
  }
  function runScenario(scn) {
    reset();
    set({ scenarioId: scn.id });
    const go = () => {
      if (scn.outcome === "quiet") stayQuiet(scn);
      else if (scn.outcome === "auto") runAuto(scn);
      else offer(scn.proposal, { scenarioId: scn.id });
    };
    if (!s.watching) { setWatching(true); set({ scenarioId: scn.id }); later(T.wakeMs, go); }
    else later(T.noticeMs, go);
  }
  function toggleDetails() { if (s.proposal || s.receipt) set({ detailsOpen: !s.detailsOpen }); }
  function cycleAlternative() {
    const alts = (s.proposal && s.proposal.alternatives) || [];
    if (s.mode !== MODES.OFFER || !alts.length) return false;
    set({ altIndex: s.altIndex + 1 >= alts.length ? -1 : s.altIndex + 1 });
    return true;
  }
  function handleKey(e) {
    const action = keyToAction(e, s);
    if (!action) return false;
    const live = s.mode === MODES.OFFER || s.mode === MODES.ASKING;
    if (action === "accept") return live ? accept() : false;
    if (action === "wave_off") return live ? waveOff() : false;
    if (action === "details") { toggleDetails(); return true; }
    if (action === "other") return cycleAlternative();
    return false;
  }

  return {
    getState: () => s,
    subscribe(fn) { subs.add(fn); return () => subs.delete(fn); },
    onEvent(fn) { listeners.add(fn); return () => listeners.delete(fn); },
    toggleWatching: () => setWatching(!s.watching),
    setWatching, setApps, offer, accept, choose, waveOff, undo, undoNote, stayQuiet, runScenario, reset, handleKey,
    toggleDetails, openDetails() { if (s.proposal || s.receipt) set({ detailsOpen: true }); },
    // surface mountPip() calls; this simulation has no sending, notes, panels or speech
    confirmSend() {}, addNote() {}, togglePanel() {}, closePanel() {}, confirmLearning() {}, undoLearning() {}, deleteRoutine() {},
    startListening() {}, stopListening() {}, speechAvailable: false,
    timings: T,
  };
}

/** What the standby pill under the dock says while Pip has nothing to offer (so the pill bar is always visibly docked). */
export function standbyView(s) {
  const visible = HIDDEN_MODES.includes(s.mode);
  const n = (s.apps || []).length;
  if (!s.watching) return { visible, text: "Pip is resting", hint: "Watch OFF", badge: "Simulated" };
  return { visible, text: "Watching " + n + " app" + (n === 1 ? "" : "s"), hint: ACCEPT_KEY + " ready", badge: "Simulated" };
}

/** Quiet status line under a scenario (pure): what the speaker should expect Pip to be doing right now. */
export function deckStatus(scn, s) {
  const ev = s.scenarioId === scn.id ? s.lastEvent : null;
  if (!ev) return { phase: "ready", text: "Ready — press ▶ Run or key " + scn.key + "." };
  switch (ev.type) {
    case "reset": case "watch_on": return { phase: "reading", text: "Pip is reading the screen…" };
    case "offered": return scn.outcome === "question"
      ? { phase: "asking", text: "Pip asks — click an answer, or press ⌥→ for the first." }
      : { phase: "offered", text: "Pip offers — ⌥→ approves, Esc dismisses." };
    case "running": return { phase: "running", text: "Running the trusted routine…" };
    case "approved": case "chose": return { phase: "done", text: "Approved — Pip did it. “Undo” is one click away." };
    case "auto_done": return { phase: "done", text: "Done without asking — “Undo” is one click away." };
    case "quiet": return { phase: "quiet", text: "Pip stayed quiet — " + scn.quietNote + ". Nothing to dismiss." };
    case "undone": return { phase: "undone", text: "Undone — everything is back as it was." };
    case "dismissed": return { phase: "dismissed", text: "Dismissed — Pip won't ask again about this one." };
    case "skipped": return { phase: "dismissed", text: "Skipped — nothing was changed." };
    default: return { phase: "ready", text: "Ready." };
  }
}

// ------------------------------------------------------------------------------------------------ safe DOM renderer

function h(doc, tag, attrs, ...kids) {
  const n = doc.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === false || v === null || v === undefined) continue;
    if (k === "class") n.className = v;
    else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
    else n.setAttribute(k, v === true ? "" : String(v));
  }
  for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) n.append(kid);
  return n;
}
const isTyping = (t) => Boolean(t && ((t.tagName && /^(input|textarea|select)$/i.test(t.tagName)) || t.isContentEditable));

export function createOnboardingApp({ doc, root, win = null, controller, schedule, cancel, initial = {}, noticeMs = 2500 } = {}) {
  if (!doc || !root || !controller) throw new Error("createOnboardingApp: doc, root and controller are required");
  const sched = schedule || ((fn, ms) => setTimeout(fn, ms));
  const unsched = cancel || ((t) => clearTimeout(t));
  const st = {
    view: initial.view === "deck" ? "deck" : "onboarding",
    step: Math.min(3, Math.max(1, Number(initial.step) || 1)),
    drawer: false, selected: initial.scenario && scenarioById(initial.scenario) ? initial.scenario : "followup",
    armed: false, noticeTimer: null, enter: true, focusAfter: "",
  };
  const unsubs = [];

  const state = () => controller.getState();
  const mailOn = () => state().apps.includes("mail");
  const h_ = (tag, attrs, ...kids) => h(doc, tag, attrs, ...kids);
  const btn = (cls, t, label, onclick, extra = {}) => h_("button", { type: "button", class: cls, "data-t": t, onclick, ...extra }, label);

  // ---------------- step 2 helpers
  function tryPhase() {
    const s = state();
    if (s.scenarioId === "try" && s.lastEvent) {
      switch (s.lastEvent.type) {
        case "offered": return "offered";
        case "approved": case "chose": return "approved";
        case "undone": return "undone";
        case "dismissed": case "skipped": return "dismissed";
        default: return "reading";
      }
    }
    return st.armed ? "reading" : "idle";
  }
  function disarm() { if (st.noticeTimer !== null) { unsched(st.noticeTimer); st.noticeTimer = null; } st.armed = false; }
  function armNotice() {
    disarm();
    const s = state();
    if (st.view !== "onboarding" || st.step !== 2 || !s.watching || !mailOn() || tryPhase() !== "idle") return false;
    st.armed = true;
    st.noticeTimer = sched(() => { st.noticeTimer = null; st.armed = false; startTry(); }, noticeMs);
    render();
    return true;
  }
  function startTry() {
    disarm();
    if (!mailOn()) return false;
    controller.runScenario(TRY_SCENARIO);
    render();
    return true;
  }
  function resetTry() { disarm(); controller.reset(); render(); armNotice(); }

  // ---------------- navigation
  function setView(view) {
    if (view !== "onboarding" && view !== "deck") return;
    disarm();
    st.view = view; st.enter = true;
    render();
    if (view === "onboarding") armNotice();
  }
  function setStep(n) {
    const next = Math.min(3, Math.max(1, n));
    disarm();
    st.step = next; st.enter = true;
    render();
    if (next === 2) armNotice();
  }
  function toggleApp(id) {
    const cur = state().apps;
    controller.setApps(cur.includes(id) ? cur.filter((x) => x !== id) : [...cur, id]);
    render();
    if (st.step === 2) armNotice();
  }
  function toggleWatch() { controller.toggleWatching(); render(); if (st.step === 2) armNotice(); }
  function setDrawer(open) {
    st.drawer = Boolean(open);
    st.focusAfter = st.drawer ? "drawer-scenario:" + st.selected : "drawer-toggle:";
    render();
  }
  function runScenario(id) {
    const scn = scenarioById(id);
    if (!scn) return false;
    disarm();
    st.selected = id;
    controller.runScenario(scn);
    render();
    return true;
  }

  // ---------------- pieces
  function top() {
    const s = state();
    const tab = (id, label) => btn("tab", "tab-" + id, label, () => setView(id), { role: "tab", "aria-selected": String(st.view === id) });
    return h_("header", { class: "top ob-top" },
      h_("div", { class: "brand" }, h_("span", { class: "dotlogo", "aria-hidden": "true" }), h_("b", null, "Pip"), h_("span", { class: "muted ob-tag" }, "Welcome & Judge Deck")),
      h_("div", { class: "tabs", role: "tablist", "aria-label": "Views" }, tab("onboarding", "First run"), tab("deck", "Judge deck")),
      h_("div", { class: "ob-top-right" },
        h_("span", { class: "ob-chip" + (s.watching ? " on" : ""), "data-t": "watch-chip" }, s.watching ? "Watch ON · " + s.apps.length + " app" + (s.apps.length === 1 ? "" : "s") : "Watch OFF"),
        btn("btn ghost ob-drawer-toggle", "drawer-toggle", "Judge deck ⇧D", () => setDrawer(!st.drawer), { "aria-expanded": String(st.drawer), "aria-controls": "ob-drawer" })));
  }

  function stepper() {
    const items = STEPS.map((p) => h_("li", null, btn("ob-step", "step-" + p.id, [
      h_("span", { class: "num", "aria-hidden": "true" }, st.step > p.id ? "✓" : String(p.id)),
      h_("span", { class: "lab" }, p.label),
    ], () => setStep(p.id), { "aria-current": st.step === p.id ? "step" : false, "data-done": String(st.step > p.id) })));
    const fill = h_("i", { style: "width:" + Math.round((st.step / STEPS.length) * 100) + "%" });
    return h_("nav", { class: "ob-stepper", "aria-label": "Setup steps" }, h_("ol", { class: "ob-steps" }, items), h_("div", { class: "ob-progress", "aria-hidden": "true" }, fill));
  }

  function step1() {
    const s = state();
    const cards = APPS.map((a) => {
      const on = s.apps.includes(a.id);
      return btn("ob-app", "app", [
        h_("span", { class: "ob-ico", "aria-hidden": "true" }, a.initial),
        h_("span", { class: "ob-app-text" }, h_("b", null, a.name), h_("span", { class: "muted" }, a.hint)),
        h_("span", { class: "ob-switch", "aria-hidden": "true" }),
        h_("span", { class: "sr-only" }, on ? "Pip may watch " + a.name : "Pip may not watch " + a.name),
      ], () => toggleApp(a.id), { role: "switch", "aria-checked": String(on), "data-app": a.id });
    });
    return h_("div", { class: "ob-step-body" },
      h_("section", { class: "card ob-card" },
        h_("div", { class: "lbl" }, "Step 1 · Choose where Pip may watch"),
        h_("h2", null, "Pip only looks where you say"),
        h_("div", { class: "ob-apps", "data-t": "apps" }, cards),
        h_("p", { class: "ob-count", "data-t": "scope-count", "aria-live": "polite" }, scopeLabel(s.apps.length))),
      h_("div", { class: "cols ob-cols" },
        h_("section", { class: "card ob-card ob-privacy-card" },
          h_("div", { class: "lbl" }, "Privacy, in one line"),
          h_("p", { class: "ob-privacy", "data-t": "privacy" }, PRIVACY_LINE),
          h_("div", { class: "ob-chips" }, ["100% local", "Passwords skipped", "Ask before acting"].map((t) => h_("span", { class: "pill new" }, t)))),
        h_("section", { class: "card ob-card ob-watch-card" },
          h_("div", { class: "lbl" }, "Wake Pip up"),
          h_("p", { class: "muted" }, "Flip it: Pip springs up with a Salto. Flip it off and Pip sinks slowly back down."),
          h_("button", { type: "button", class: "ob-bigswitch", role: "switch", "aria-checked": String(s.watching), "data-t": "watch-switch", onclick: toggleWatch },
            h_("span", { class: "ob-bigtrack", "aria-hidden": "true" }), h_("b", null, "Pip · Watch " + (s.watching ? "ON" : "OFF"))))));
  }

  function emailCard() {
    const e = EMAIL_SNIPPET;
    const i = e.body.indexOf(e.highlight);
    const body = i < 0 ? [e.body] : [e.body.slice(0, i), h_("mark", null, e.highlight), e.body.slice(i + e.highlight.length)];
    return h_("article", { class: "ob-mail", "data-t": "email", "aria-label": "Sample email" },
      h_("div", { class: "ob-mail-head" }, h_("span", { class: "pill ask" }, e.app), h_("span", { class: "muted" }, e.from)),
      h_("h3", null, e.subject),
      h_("p", { class: "ob-mail-body" }, body));
  }

  function step2() {
    const s = state();
    const phase = tryPhase();
    const gate = !s.watching ? "off" : !mailOn() ? "nomail" : "";
    const text = {
      idle: gate === "off" ? "Watch is off, so Pip is resting. Press “Let Pip notice” and it wakes up."
        : gate === "nomail" ? "Mail / Outlook is off, so Pip won't read this email. Allow it to try the shortcut."
        : "Pip is about to read this email…",
      reading: "Pip is reading… it will notice in a moment.",
      offered: "Pip noticed a date. Press ⌥→ (Alt + →) to approve, or Esc to dismiss.",
      approved: "Done — follow-up set for Mon 14 Dec. Not right? Hit Undo in the bar above Pip.",
      undone: "Undone — nothing was changed. You can always take it back.",
      dismissed: "Dismissed. Pip won't ask again about this one.",
    }[phase];
    const actions = [];
    if (phase === "offered") {
      actions.push(btn("btn primary", "approve", "Approve  ⌥→", () => { controller.accept(); render(); }));
      actions.push(btn("btn", "dismiss", "Not now  Esc", () => { controller.waveOff(); render(); }));
    } else if (phase === "approved" || phase === "undone" || phase === "dismissed") {
      actions.push(btn("btn", "try-again", "Try again", resetTry));
    } else {
      actions.push(btn("btn primary", "notice-now", "Let Pip notice", startTryWake, gate === "nomail" ? { disabled: true } : {}));
      if (gate === "nomail") actions.push(btn("btn", "allow-mail", "Allow Mail / Outlook", () => { controller.setApps([...s.apps, "mail"]); render(); armNotice(); }));
    }
    return h_("div", { class: "ob-step-body" },
      h_("div", { class: "cols ob-cols" },
        h_("section", { class: "card ob-card" }, h_("div", { class: "lbl" }, "Step 2 · Try your one shortcut"), h_("h2", null, "Read this email — Pip will notice"), emailCard()),
        h_("section", { class: "card ob-card ob-try" },
          h_("div", { class: "lbl" }, "The one shortcut"),
          h_("p", { class: "ob-keys" }, h_("kbd", null, "⌥"), h_("kbd", null, "→"), h_("span", { class: "muted" }, " Alt + Right Arrow approves what Pip offers")),
          h_("p", { class: "ob-status", "data-t": "try-status", "data-phase": phase, "aria-live": "polite" }, text),
          h_("div", { class: "actions" }, actions),
          h_("p", { class: "muted ob-fine" }, "Scripted sample — no real mail is read. Pip is the animated one at the bottom of the window."))));
  }
  function startTryWake() { if (!state().watching) controller.setWatching(true); startTry(); }

  function step3() {
    const s = state();
    const names = APPS.filter((a) => s.apps.includes(a.id));
    return h_("div", { class: "ob-step-body" },
      h_("div", { class: "cols ob-cols" },
        h_("section", { class: "card ob-card" },
          h_("div", { class: "lbl" }, "Step 3 · You're ready"),
          h_("h2", null, "Pip may watch"),
          names.length
            ? h_("ul", { class: "ob-allowed", "data-t": "allowed" }, names.map((a) => h_("li", null, h_("span", { class: "ob-ico sm", "aria-hidden": "true" }, a.initial), a.name)))
            : h_("p", { class: "muted", "data-t": "allowed-none" }, "No apps yet — Pip will wait until you allow one."),
          h_("p", { class: "ob-count", "aria-live": "polite" }, scopeLabel(names.length) + (s.watching ? " · Watch ON" : " · Watch OFF"))),
        h_("section", { class: "card ob-card" },
          h_("div", { class: "lbl" }, "Trust defaults"),
          h_("ul", { class: "ob-trust", "data-t": "trust" }, TRUST_DEFAULTS.map((t) => h_("li", null, h_("span", { class: "pill ask" }, t.pill), h_("span", { class: "muted" }, t.text)))))),
      h_("section", { class: "card ob-card" },
        h_("div", { class: "lbl" }, "Where to next"),
        h_("div", { class: "actions ob-links", "data-t": "links" },
          LINKS.map((l) => h_("a", { class: "btn", href: l.href, "data-t": "link-" + l.id }, l.label)),
          btn("btn primary", "open-deck", "Open Judge Demo Deck", () => setView("deck")))));
  }

  function onboardingView() {
    const body = st.step === 1 ? step1() : st.step === 2 ? step2() : step3();
    return h_("section", { class: "screen" + (st.enter ? " enter" : ""), "data-t": "view-onboarding" },
      h_("div", { class: "screen-head" }, h_("div", null,
        h_("h1", null, "Welcome — let's set Pip up"), h_("p", { class: "sub" }, "Three calm steps. Pip is the shepherd at the bottom — try the real thing while you set it up."))),
      stepper(), body,
      h_("div", { class: "ob-nav" },
        st.step > 1 ? btn("btn ghost", "back", "Back", () => setStep(st.step - 1)) : h_("span"),
        st.step < 3 ? btn("btn primary", "next", st.step === 1 ? "Continue" : "Continue", () => setStep(st.step + 1)) : btn("btn primary", "finish", "Finish setup", () => setView("deck"))));
  }

  function desk(scn) {
    const d = scn.desk;
    const i = d.highlight ? d.body.indexOf(d.highlight) : -1;
    const body = i < 0 ? [d.body] : [d.body.slice(0, i), h_("mark", null, d.highlight), d.body.slice(i + d.highlight.length)];
    return h_("article", { class: "ob-mail ob-desk", "data-t": "desk", "data-scenario": scn.id },
      h_("div", { class: "ob-mail-head" }, h_("span", { class: "pill ask" }, d.app), h_("span", { class: "pill new" }, scn.trust)),
      h_("h3", null, d.header), h_("p", { class: "ob-mail-body" }, body),
      d.alternatives.length ? h_("div", { class: "ob-alts", "data-t": "alts" }, h_("span", { class: "muted" }, "Pip will ask: "), d.alternatives.map((a) => h_("span", { class: "pill new" }, a))) : null);
  }

  function deckView() {
    const s = state();
    const scn = scenarioById(st.selected) || SCENARIOS[0];
    const status = deckStatus(scn, s);
    const quiet = s.history.filter((x) => x.kind === "quiet");
    return h_("section", { class: "screen" + (st.enter ? " enter" : ""), "data-t": "view-deck" },
      h_("div", { class: "screen-head" }, h_("div", null,
        h_("h1", null, "Judge Demo Control Deck"),
        h_("p", { class: "sub" }, "Four one-click stage scenarios for the 3-minute pitch. Pip, the pill and the quiet bar are the real ones."))),
      h_("p", { class: "ob-keyline" }, h_("kbd", null, "1"), "–", h_("kbd", null, "4"), " scenario · ", h_("kbd", null, "⌥→"), " approve · ", h_("kbd", null, "Esc"), " dismiss · ", h_("kbd", null, "Shift"), "+", h_("kbd", null, "D"), " drawer"),
      h_("div", { class: "ob-scenarios", role: "group", "aria-label": "Stage scenarios" }, SCENARIOS.map((c) => btn("ob-scn", "scenario", [
        h_("span", { class: "num", "aria-hidden": "true" }, String(c.n)), h_("span", { class: "ob-scn-text" }, h_("b", null, c.title), h_("span", { class: "muted" }, c.case_id)),
      ], () => runScenario(c.id), { "aria-pressed": String(st.selected === c.id), "data-scenario": c.id, "aria-keyshortcuts": c.key }))),
      h_("div", { class: "cols ob-cols" },
        h_("section", { class: "card ob-card ob-stage" },
          h_("div", { class: "lbl" }, "Scenario " + scn.n + " · " + scn.case_id),
          h_("p", { class: "ob-cue", "data-t": "cue" }, h_("span", { class: "muted" }, "Say: "), "“" + scn.cue + "”"),
          desk(scn),
          h_("p", { class: "ob-expect muted", "data-t": "expect" }, scn.expect),
          h_("p", { class: "ob-status", "data-t": "deck-status", "data-phase": status.phase, "aria-live": "polite" }, status.text),
          h_("div", { class: "actions" }, btn("btn primary", "run", "▶ Run scenario " + scn.n, () => runScenario(scn.id)), btn("btn ghost", "reset-desk", "Reset desk", () => { controller.reset(); render(); }))),
        h_("section", { class: "card ob-card" },
          h_("div", { class: "lbl" }, "Quiet log · what Pip chose not to say"),
          quiet.length
            ? h_("ul", { class: "ob-quietlog", "data-t": "quiet-log" }, quiet.slice(-5).reverse().map((q) => h_("li", null, h_("b", null, q.case_id), h_("span", { class: "muted" }, q.text))))
            : h_("p", { class: "muted", "data-t": "quiet-empty" }, "Nothing held back yet. Run scenario 2 to see Pip stay quiet."))));
  }

  function drawer() {
    const s = state();
    const scn = scenarioById(st.selected) || SCENARIOS[0];
    const status = deckStatus(scn, s);
    const d = h_("aside", { class: "ob-drawer", id: "ob-drawer", "data-t": "drawer", role: "dialog", "aria-label": "Judge deck drawer", hidden: !st.drawer },
      h_("div", { class: "ob-drawer-head" }, h_("b", null, "Judge deck"), h_("span", { class: "muted" }, "Shift+D"), btn("btn ghost", "drawer-close", "Close", () => setDrawer(false))),
      h_("div", { class: "ob-drawer-list" }, SCENARIOS.map((c) => btn("ob-dscn", "drawer-scenario", [h_("kbd", null, c.key), h_("span", null, c.title)], () => runScenario(c.id), { "aria-pressed": String(st.selected === c.id), "data-scenario": c.id }))),
      h_("p", { class: "ob-cue sm", "data-t": "drawer-cue" }, "“" + scn.cue + "”"),
      h_("p", { class: "ob-quote muted", "data-t": "drawer-desk" }, scn.case_id + " · " + scn.desk.body),
      h_("p", { class: "ob-status sm", "data-t": "drawer-status", "data-phase": status.phase, "aria-live": "polite" }, status.text));
    return d;
  }

  // ---------------- render
  function render() {
    const active = doc.activeElement;
    let focusKey = st.focusAfter;
    if (!focusKey && active && active.getAttribute && active.getAttribute("data-t")) focusKey = active.getAttribute("data-t") + ":" + (active.getAttribute("data-app") || active.getAttribute("data-scenario") || "");
    st.focusAfter = "";
    root.replaceChildren(top(), h_("main", { class: "page ob-main", id: "ob-main" }, st.view === "deck" ? deckView() : onboardingView()), drawer());
    st.enter = false;
    if (focusKey) {
      const [t, id] = focusKey.split(":");
      const hit = Array.from(root.querySelectorAll("[data-t=" + t + "]")).find((n) => !id || n.getAttribute("data-app") === id || n.getAttribute("data-scenario") === id);
      if (hit && hit.focus && !(hit.hasAttribute && hit.hasAttribute("hidden"))) hit.focus();
    }
  }

  function handleKey(e) {
    if (!e || isTyping(e.target) || e.ctrlKey || e.metaKey) return false;
    const done = () => { if (e.preventDefault) e.preventDefault(); return true; };
    if (e.shiftKey && !e.altKey && (e.key === "D" || e.key === "d")) { setDrawer(!st.drawer); return done(); }
    if (!e.altKey && !e.shiftKey && /^[1-4]$/.test(e.key || "") && (st.view === "deck" || st.drawer)) return runScenario(SCENARIOS[Number(e.key) - 1].id) && done();
    const live = state().mode === MODES.OFFER || state().mode === MODES.ASKING;
    if (e.key === "Escape" && !e.altKey) {
      if (live) { const r = controller.handleKey(e); render(); return r && done(); }
      if (st.drawer) { setDrawer(false); return done(); }
      return false;
    }
    if (e.altKey) { const r = controller.handleKey(e); if (r) { render(); return done(); } }
    return false;
  }

  function init() {
    let lastKey = "";
    const sig = () => { const s = state(); return [s.watching, s.mode, s.apps.join(","), s.notes.length, s.history.length, s.lastEvent && s.lastEvent.type].join("|"); };
    lastKey = sig();
    unsubs.push(controller.subscribe(() => { const k = sig(); if (k !== lastKey) { lastKey = k; render(); } }));
    render();
    armNotice();
    return app;
  }
  function destroy() { disarm(); for (const u of unsubs.splice(0)) u(); }

  const app = {
    init, destroy, render, handleKey, setView, setStep, toggleApp, toggleWatch, setDrawer, runScenario, startTry, armNotice, tryPhase,
    get view() { return st.view; }, get step() { return st.step; }, get drawerOpen() { return st.drawer; }, get selected() { return st.selected; },
  };
  return app;
}

// ------------------------------------------------------------------------------------------------ browser mount

/**
 * Adds what the shared pip-ui renderer does not paint on its own: a standby pill so the pill bar is always docked (also
 * while Pip is resting or silently watching), and the visible "idle" mascot pose while Watch is ON and nothing is offered.
 */
export function decoratePipDock({ ui, controller, doc = document, win = window }) {
  const dock = ui.dock;
  const row = dock.querySelector(".pip-row");
  const standby = doc.createElement("div");
  standby.className = "pip-pill ob-standby";
  standby.setAttribute("data-t", "standby");
  row.append(standby);
  const paint = (s) => {
    const v = standbyView(s);
    standby.hidden = !v.visible;
    standby.replaceChildren();
    if (!v.visible) return;
    const t = doc.createElement("span"); t.className = "pip-text"; t.textContent = v.text;
    const k = doc.createElement("span"); k.className = "pip-hint"; k.textContent = v.hint;
    const b = doc.createElement("span"); b.className = "pip-badge"; b.textContent = v.badge;
    standby.append(t, k, b);
  };
  const idle = () => {
    const s = controller.getState();
    if (dock.dataset.mascot === "hidden" && s.watching && s.mode === MODES.WATCHING) dock.dataset.mascot = "idle";
  };
  const unsub = controller.subscribe((s) => { paint(s); idle(); });
  const MO = win.MutationObserver;
  const mo = MO ? new MO(idle) : null;
  if (mo) mo.observe(dock, { attributes: true, attributeFilter: ["data-mascot"] });
  paint(controller.getState()); idle();
  return { standby, destroy() { unsub(); if (mo) mo.disconnect(); standby.remove(); } };
}

export async function mountOnboarding({ doc = document, win = window, root = doc.getElementById("app") } = {}) {
  const params = new URLSearchParams(win.location.search);
  const controller = createPipDemo();
  const app = createOnboardingApp({ doc, root, win, controller, initial: { view: params.get("view"), step: params.get("step"), scenario: params.get("scenario") } });
  const ui = mountPip(controller, { doc, win, root: doc.body, listenKeys: false });
  const deco = decoratePipDock({ ui, controller, doc, win });
  win.addEventListener("keydown", (e) => { app.handleKey(e); });
  app.init();
  return { app, controller, ui, deco };
}
