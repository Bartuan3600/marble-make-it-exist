// Pip desktop pill state machine (pure logic, no DOM). Drives docs/kai-ui/README.md:
// off → watching (invisible) → offer → running → asking / confirm_send → done (+Undo) → watching.
// Wave-off (Esc / ⌥←) suppresses that case for the rest of the session.
import { keyToAction, HIDDEN_MODES } from "./keys.mjs";

/** The ONE accept key, everywhere (desktop + browser). ⌥↑ only opens details. */
export const ACCEPT_KEY = "⌥→";

export const MODES = Object.freeze({
  OFF: "off", WATCHING: "watching", OFFER: "offer", RUNNING: "running", ASKING: "asking",
  CONFIRM_SEND: "confirm_send", DONE: "done", WAVED_OFF: "waved_off", UNDONE: "undone", ERROR: "error",
});

/** Mascot visual state per mode (CSS: [data-mascot=...]). */
export const MASCOT_BY_MODE = Object.freeze({
  off: "sleeping", watching: "hidden", offer: "peek", running: "working", asking: "asking",
  confirm_send: "asking", done: "done", waved_off: "sinking", undone: "sinking", error: "sinking",
});
/** Mascot while Pip listens to a spoken note (optional Web Speech input). */
export const LISTENING_MASCOT = "listening";

export const MAX_PILL_WORDS = 6;
const WORKFLOWS = ["invoice-follow-up", "purchase-routing", "unknown"];

/** Strip trailing key hints (we render our own) and keep the pill to ~6 words. */
/**
 * The brain clips pill_text to the contract's 48 chars, which can cut a long case reference ("…"). The pill is
 * allowed to wrap (#60), so show the whole reference again when the clipped prefix is the start of this case_id.
 */
export function restoreClippedCaseId(text, caseId) {
  const t = String(text || "");
  const id = String(caseId || "");
  if (!id || t.includes(id)) return t;
  return t.replace(/(\S+)…/u, (all, prefix) => (prefix.length >= 6 && id.startsWith(prefix) ? id : all));
}

export function shortPill(text, maxWords = MAX_PILL_WORDS) {
  let t = String(text || "").replace(/\s*⌥\S*\s*$/u, "").trim();
  let words = t.split(/\s+/).filter(Boolean);
  if (words.length > maxWords) {
    const sentences = t.split(/(?<=[.!])\s+/).filter(Boolean);
    const last = sentences[sentences.length - 1];
    if (last && last.split(/\s+/).length <= maxWords) return last;
    words = words.slice(0, maxWords);
    return words.join(" ") + "…";
  }
  return t;
}

export function initialState() {
  return {
    mode: MODES.OFF,
    watching: false, // safe opt-in: Pip never watches until the user flips the switch
    proposal: null,
    receipt: null,
    detailsOpen: false,
    noteEditing: false,
    altIndex: -1,
    operatorNote: null,
    progress: null,
    note: null,
    sent: false,
    elapsedMs: 0,
    confirmArmedAt: 0,
    wavedOff: [],
    silentCount: 0,
    lastSilentReason: null,
    apiSource: null,
    ...structuredClone(TRUST_INITIAL),
  };
}

export function buildNoticeEvent(input, { sessionId, surface = "desktop", wavedOff = [] }) {
  const ev = {
    session_id: String(sessionId),
    surface: surface === "browser" ? "browser" : "desktop",
    workflow_hint: WORKFLOWS.includes(input.workflow_hint) ? input.workflow_hint : "unknown",
    case_id: String(input.case_id ?? ""),
    idle_ms: Math.max(0, Math.round(Number(input.idle_ms) || 0)),
    user_typing: Boolean(input.user_typing),
    waved_off_cases: [...wavedOff],
  };
  if (input.case_title != null) ev.case_title = String(input.case_title);
  if (input.visible_text != null) ev.visible_text = String(input.visible_text);
  if (input.reply_visible != null) ev.reply_visible = Boolean(input.reply_visible);
  if (input.facts_visible != null) ev.facts_visible = Boolean(input.facts_visible);
  if (input.user_note != null && String(input.user_note).trim()) ev.user_note = String(input.user_note).trim().slice(0, 280);
  if (input.in_reply_to != null && input.in_reply_to !== "") ev.in_reply_to = String(input.in_reply_to);
  if (input.routine_hint) ev.routine_hint = String(input.routine_hint);
  if (input.app != null) ev.app = String(input.app);
  if (input.window_title != null) ev.window_title = String(input.window_title);
  if (input.screenshot_b64 !== undefined) ev.screenshot_b64 = input.screenshot_b64 === null ? null : String(input.screenshot_b64);
  return ev;
}

/** Map a chosen alternative (⌥↓) onto the ExecutionRequest. */
export function applyAlternative(p, alt, req) {
  if (!alt) return;
  if (p.workflow_id === "purchase-routing") {
    req.operator_answer = alt;
  } else if (/remind|draft/i.test(alt)) {
    req.action_type = "draft_reminder";
  } else if (/follow/i.test(alt)) {
    req.action_type = "schedule_followup";
  }
}

/** "Prepare reminder draft instead" -> "Prepare reminder draft" (a short, clean choice label). */
export function choiceLabel(alt) { return String(alt || "").replace(/\s+instead$/i, "").trim(); }

export function buildExecutionRequest(p, { altIndex = -1, operatorNote = null, operatorAnswer = null } = {}) {
  const req = {
    proposal_id: String(p.proposal_id || p.workflow_id + ":" + p.case_id),
    workflow_id: String(p.workflow_id),
    case_id: String(p.case_id),
    action_type: String(p.action_type),
  };
  const alt = altIndex >= 0 && p.alternatives ? p.alternatives[altIndex] : null;
  applyAlternative(p, alt, req);
  const edited = {};
  if (!alt) for (const g of p.ghost_fields || []) edited[g.field_id] = String(g.value);
  if (operatorNote) edited.operator_note = String(operatorNote);
  if (Object.keys(edited).length) req.edited_values = edited;
  if (operatorAnswer != null) req.operator_answer = String(operatorAnswer);
  return req;
}

/** "Preferred vendor is inactive. Route P-104 to Vendor review?" → "Vendor review" */
export function answerFromQuestion(question, proposal) {
  const m = /\bto\s+([^?.]+)\?\s*$/i.exec(String(question || ""));
  if (m) return m[1].trim();
  const w = /->\s*(.+)$/.exec(String((proposal && proposal.what) || ""));
  return w ? w[1].trim() : "Vendor review";
}

export function createPipController(opts = {}) {
  const api = opts.api;
  if (!api) throw new Error("createPipController: api client required");
  const sessionId = opts.sessionId || "desktop-" + Math.random().toString(36).slice(2, 8);
  const surface = opts.surface || "desktop";
  const schedule = opts.schedule || ((fn, ms) => setTimeout(fn, ms));
  const cancel = opts.cancel || ((t) => clearTimeout(t));
  const now = opts.now || (() => Date.now());
  const noteMs = opts.noteMs ?? 2200;
  const doneMs = opts.doneMs ?? 8000;
  const confirmArmMs = opts.confirmArmMs ?? 400;
  const minIdleMs = opts.minIdleMs ?? 600;

  let s = initialState();
  let lastEvent = null; // the last NoticeEvent that produced the offer on screen (re-sent with user_note)
  let notePending = null;
  const subs = new Set();
  let timer = null;
  let epoch = 0;
  let noticeInFlight = false;

  const set = (patch) => { s = { ...s, ...patch }; for (const fn of subs) fn(s); };
  const trust = createTrustLayer({
    getState: () => s, set, api, sessionId, now, schedule, cancel, noteMs: opts.quietNoteMs ?? 12000, reportOutcomes: opts.reportOutcomes === true,
    speech: opts.speech === undefined ? null : opts.speech,
    onSpeech: (text) => addNote(text),
  });
  const clearTimer = () => { if (timer !== null) { cancel(timer); timer = null; } };
  const later = (ms, fn) => { clearTimer(); timer = schedule(() => { timer = null; fn(); }, ms); };
  const idleMode = () => (s.watching ? MODES.WATCHING : MODES.OFF);

  function backToIdle() {
    clearTimer();
    set({ mode: idleMode(), proposal: null, receipt: null, detailsOpen: false, noteEditing: false, altIndex: -1,
      operatorNote: null, progress: null, note: null, sent: false, elapsedMs: 0, listening: false, noteUnderstood: false });
    lastEvent = null;
    notePending = null;
  }
  function transient(mode, note) {
    set({ mode, note, detailsOpen: false, noteEditing: false, progress: null });
    later(noteMs, backToIdle);
  }
  function silent(reason) {
    set({ silentCount: s.silentCount + 1, lastSilentReason: reason });
    return { silent: reason };
  }

  function setWatching(on) {
    epoch++; // drop any in-flight result
    set({ watching: Boolean(on) });
    backToIdle();
    return s.watching;
  }

  async function notice(input = {}) {
    if (!s.watching) return { skipped: "watch_off" };
    if (s.mode !== MODES.WATCHING || noticeInFlight) return { skipped: "busy" };
    const caseId = String(input.case_id ?? "");
    // Cheap local guards first: no API call (0 tokens) while typing, too soon, or waved off.
    if (input.user_typing) return silent("user_typing");
    if ((Number(input.idle_ms) || 0) < minIdleMs) return silent("idle_below_threshold");
    if (caseId && s.wavedOff.includes(caseId)) return silent("case_waved_off");
    const event = buildNoticeEvent(input, { sessionId, surface, wavedOff: s.wavedOff });
    const my = epoch;
    lastEvent = event;
    noticeInFlight = true;
    let proposal;
    try {
      proposal = await api.notice(event);
    } catch {
      return silent("api_unreachable"); // never pop up an error unprompted; stay quiet
    } finally {
      noticeInFlight = false;
    }
    if (my !== epoch || s.mode !== MODES.WATCHING) return { skipped: "stale" };
    set({ apiSource: api.lastSource || null });
    if (proposal && trust.noteFromProposal(proposal)) return { note: "learned" }; // quiet line, never a pop-up
    if (!proposal || proposal.decision === "stay_silent") {
      trust.recordSilent(proposal); // History only: silence stays silent on screen
      return silent((proposal && proposal.reason_silent) || "stay_silent");
    }
    if (s.wavedOff.includes(String(proposal.case_id))) return silent("case_waved_off");
    set({ mode: MODES.OFFER, proposal, detailsOpen: false, altIndex: -1, operatorNote: null, noteUnderstood: false });
    return { proposal };
  }

  function applyReceipt(r, started) {
    set({ apiSource: api.lastSource || s.apiSource });
    const elapsedMs = Math.max(Number(r.elapsed_ms) || 0, now() - started);
    switch (r.status) {
      case "done":
        set({ mode: MODES.DONE, receipt: r, elapsedMs, progress: null, note: null });
        later(doneMs, backToIdle);
        break;
      case "awaiting_send_confirmation":
        clearTimer();
        set({ mode: MODES.CONFIRM_SEND, receipt: r, elapsedMs, progress: null, confirmArmedAt: now() });
        break;
      case "needs_user_input":
        clearTimer();
        set({ mode: MODES.ASKING, receipt: r, progress: null });
        break;
      case "undone":
        transient(MODES.UNDONE, r.receipt_text || "Reverted");
        break;
      default:
        transient(MODES.ERROR, r.receipt_text || "Run failed");
    }
    return { receipt: r };
  }

  async function run(extra = {}) {
    const p = s.proposal;
    // A note Pip already understood (it changed the offer) must not be applied a second time by the executor.
    const req = buildExecutionRequest(p, { altIndex: s.altIndex, operatorNote: s.noteUnderstood ? null : s.operatorNote, operatorAnswer: extra.operatorAnswer ?? null });
    const my = ++epoch;
    trust.report(extra.operatorAnswer != null ? "answered" : "accepted", p.case_id, { proposal_id: String(p.proposal_id || ""), ...(extra.operatorAnswer != null ? { detail: "yes" } : {}) });
    trust.addHistory("accepted", p.case_id, (extra.operatorAnswer != null ? "answered yes: " : "accepted: ") + shortPill(p.pill_text || p.what));
    const started = now();
    set({ mode: MODES.RUNNING, detailsOpen: false, noteEditing: false, progress: { step: 0, total: 0, label: "Starting…" } });
    let r;
    try {
      r = await api.execute(req, { onProgress: (pr) => { if (my === epoch && s.mode === MODES.RUNNING) set({ progress: pr }); } });
    } catch (err) {
      if (my !== epoch) return { stale: true };
      transient(MODES.ERROR, "Couldn't run " + p.case_id);
      return { error: err };
    }
    if (my !== epoch) return { stale: true };
    return applyReceipt(r, started);
  }

  async function confirmSend(confirmed, editedBody = null) {
    if (s.mode !== MODES.CONFIRM_SEND || !s.receipt) return { ignored: s.mode };
    const req = { run_id: String(s.receipt.run_id), confirmed: confirmed === true, edited_body: editedBody == null ? null : String(editedBody) };
    const my = ++epoch;
    const started = now();
    set({ mode: MODES.RUNNING, progress: { step: 0, total: 0, label: req.confirmed ? "Sending…" : "Keeping draft…" } });
    let r;
    try {
      r = await api.confirmSend(req);
    } catch (err) {
      if (my !== epoch) return { stale: true };
      transient(MODES.ERROR, "Send failed — draft kept");
      return { error: err };
    }
    if (my !== epoch) return { stale: true };
    set({ sent: req.confirmed && r.status === "done" });
    return applyReceipt(r, started);
  }

  function canUndo(st = s) {
    return st.mode === MODES.DONE && Boolean(st.receipt && st.receipt.undo_token) && !st.sent;
  }

  async function undo() {
    if (!canUndo()) return { ignored: s.mode };
    const my = ++epoch;
    const started = now();
    clearTimer();
    trust.report("undone", String(s.receipt.case_id || ""));
    trust.addHistory("undone", String(s.receipt.case_id || ""), "undid: " + (s.receipt.receipt_text || "last action"));
    set({ mode: MODES.RUNNING, progress: { step: 0, total: 0, label: "Undoing…" } });
    let r;
    try {
      r = await api.undo({ undo_token: String(s.receipt.undo_token) });
    } catch (err) {
      if (my !== epoch) return { stale: true };
      transient(MODES.ERROR, "Undo failed");
      return { error: err };
    }
    if (my !== epoch) return { stale: true };
    set({ apiSource: api.lastSource || s.apiSource });
    return applyReceipt(r, started);
  }

  async function acceptRepeat() {
    const p = s.proposal;
    const targets = p.repeat_targets || [];
    trust.report("accepted", p.case_id, { proposal_id: String(p.proposal_id || ""), detail: "repeat" });
    trust.addHistory("accepted", p.case_id, "same for " + targets.length + " more: " + targets.map((t) => t.case_id).join(", "));
    backToIdle();
    // Nothing runs as a batch: the host sends ONE notice per target and each gets its own evidence check and offer.
    try { if (typeof opts.onRepeat === "function") opts.onRepeat(targets, p); } catch { /* host problem, never ours */ }
    trust.pushNote({ kind: "info", text: "OK, checking the other " + targets.length + " one by one", case_id: p.case_id });
    return { repeat: targets };
  }

  async function choose(index) {
    if (s.mode !== MODES.OFFER || !s.proposal) return { ignored: s.mode };
    const alts = s.proposal.alternatives || [];
    const i = Number(index);
    if (!Number.isInteger(i) || i < -1 || i >= alts.length) return { ignored: "no_such_choice" };
    if (notePending) await notePending;
    if (s.mode !== MODES.OFFER) return { ignored: s.mode };
    set({ altIndex: i });
    return run();
  }

  async function accept() {
    switch (s.mode) {
      case MODES.OFFER:
        if (notePending) await notePending; // the note may still be changing this offer
        if (s.mode !== MODES.OFFER) return { ignored: s.mode };
        return s.proposal.kind === "repeat_offer" ? acceptRepeat() : run();
      case MODES.ASKING: return run({ operatorAnswer: answerFromQuestion(s.receipt && s.receipt.mid_run_question, s.proposal) });
      case MODES.CONFIRM_SEND:
        // Keyboard accept must be "armed": a double ⌥→ right after the draft appears never sends.
        if (now() - s.confirmArmedAt < confirmArmMs) return { blocked: "confirm_not_armed" };
        return confirmSend(true);
      case MODES.DONE: backToIdle(); return { dismissed: true };
      default: return { ignored: s.mode };
    }
  }

  async function waveOff() {
    const caseId = String((s.proposal && s.proposal.case_id) || (s.receipt && s.receipt.case_id) || "");
    switch (s.mode) {
      case MODES.OFFER:
      case MODES.ASKING: {
        const wavedOff = caseId && !s.wavedOff.includes(caseId) ? [...s.wavedOff, caseId] : s.wavedOff;
        if (s.mode === MODES.ASKING) trust.report("answered", caseId, { detail: "no" });
        else trust.report("waved_off", caseId, { proposal_id: String((s.proposal && s.proposal.proposal_id) || "") });
        trust.addHistory("waved_off", caseId, "waved off: " + shortPill((s.proposal && (s.proposal.pill_text || s.proposal.what)) || ""));
        epoch++;
        set({ wavedOff });
        transient(MODES.WAVED_OFF, s.mode === MODES.ASKING ? "OK, stopped. Left " + caseId + " for you" : "OK, won't ask for this case again today");
        return { wavedOff: caseId };
      }
      case MODES.CONFIRM_SEND: return confirmSend(false); // Esc = keep as draft, never send
      case MODES.DONE: backToIdle(); return { dismissed: true };
      default: return { ignored: s.mode };
    }
  }

  const DETAIL_MODES = [MODES.OFFER, MODES.ASKING, MODES.CONFIRM_SEND, MODES.DONE, MODES.RUNNING];
  function setDetails(open) {
    if (!DETAIL_MODES.includes(s.mode)) return false;
    if (s.detailsOpen === Boolean(open)) return s.detailsOpen;
    set({ detailsOpen: Boolean(open), noteEditing: open ? s.noteEditing : false });
    return s.detailsOpen;
  }
  function other() {
    const alts = (s.proposal && s.proposal.alternatives) || [];
    if (s.mode !== MODES.OFFER || !alts.length) return null;
    const altIndex = s.altIndex + 1 >= alts.length ? -1 : s.altIndex + 1;
    set({ altIndex, detailsOpen: true });
    return altIndex >= 0 ? alts[altIndex] : null;
  }
  function startNote() {
    if (![MODES.OFFER, MODES.ASKING].includes(s.mode)) return false;
    if (s.noteEditing && trust.speechAvailable) { // second ⌥Space while typing: toggle the optional voice input
      if (s.listening) trust.stopListening(); else trust.startListening();
      return true;
    }
    set({ detailsOpen: true, noteEditing: true });
    return true;
  }
  /**
   * Typed (or spoken) note on the offer on screen (⌥Space). It is sent as user_note with the next notice (in_reply_to =
   * the offer) and the updated offer replaces the old one, so the person sees what Pip understood BEFORE confirming.
   * A note Pip does not understand comes back as a question and is also kept for the executor (edited_values.operator_note).
   */
  function addNote(text) {
    if (![MODES.OFFER, MODES.ASKING].includes(s.mode)) return false;
    const t = String(text || "").trim().slice(0, 280);
    set({ operatorNote: t || null, noteEditing: false, listening: false, noteUnderstood: false });
    if (t && s.mode === MODES.OFFER && lastEvent && s.proposal) notePending = sendNote(t);
    return true;
  }
  async function sendNote(t) {
    const before = s.proposal;
    const my = epoch;
    const event = { ...lastEvent, user_note: t, in_reply_to: String(before.proposal_id || ""), user_typing: false };
    let p;
    try {
      p = await api.notice(event);
    } catch {
      return { failed: true }; // keep the offer; the note still travels with Run as operator_note
    } finally {
      notePending = null;
    }
    if (my !== epoch || s.mode !== MODES.OFFER || s.proposal !== before) return { stale: true };
    set({ apiSource: api.lastSource || s.apiSource });
    if (!p || p.decision === "stay_silent") {
      trust.addHistory("answered", before.case_id, "cancelled by note: " + t);
      trust.report("answered", before.case_id, { proposal_id: String(before.proposal_id || ""), detail: "no" });
      epoch++;
      transient(MODES.WAVED_OFF, "OK, cancelled. Left " + before.case_id + " for you");
      return { cancelled: true };
    }
    set({ proposal: p, altIndex: -1, detailsOpen: true, noteUnderstood: p.kind !== "question" });
    return { proposal: p };
  }

  async function dispatch(action) {
    switch (action) {
      case "accept": return accept();
      case "wave_off": return waveOff();
      case "details": return setDetails(!s.detailsOpen);
      case "other": return other();
      case "note": return startNote();
      default: return null;
    }
  }

  function handleKey(e) {
    const action = keyToAction(e, s);
    if (!action) return null;
    if (typeof e.preventDefault === "function") e.preventDefault();
    // Holding Run must never approve a subsequent send or answer a new question.
    if (e.repeat && action === "accept") return null;
    dispatch(action);
    return action;
  }

  return {
    getState: () => s,
    subscribe(fn) { subs.add(fn); return () => subs.delete(fn); },
    setWatching,
    toggleWatching: () => setWatching(!s.watching),
    notice, accept, waveOff, confirmSend, undo, canUndo,
    openDetails: () => setDetails(true), closeDetails: () => setDetails(false), toggleDetails: () => setDetails(!s.detailsOpen),
    other, choose, startNote, addNote, dispatch, handleKey,
    // quiet notes, History and Routines (trust layer, bottom of this file)
    pushNote: trust.pushNote, noteDone: trust.noteDone, undoNote: trust.undoNote, dismissNote: trust.dismissNote,
    togglePanel: trust.togglePanel, closePanel: trust.closePanel, refreshRoutines: trust.refreshRoutines, deleteRoutine: trust.deleteRoutine,
    confirmLearning: trust.confirmLearning, undoLearning: trust.undoLearning,
    startListening: trust.startListening, stopListening: trust.stopListening, speechAvailable: trust.speechAvailable,
    /** Host hook: show a brain proposal (offer, question, repeat_offer, learned_note) as if a notice had returned it. */
    present(proposal) {
      if (trust.noteFromProposal(proposal)) return { note: "learned" };
      if (proposal.decision === "stay_silent") { trust.recordSilent(proposal); return { silent: proposal.reason_silent || "stay_silent" }; }
      if (s.mode !== MODES.WATCHING) return { skipped: "busy" };
      set({ mode: MODES.OFFER, proposal, detailsOpen: false, altIndex: -1, operatorNote: null, noteUnderstood: false });
      return { proposal };
    },
    get sessionId() { return sessionId; },
  };
}

/** Pure view model of the bottom pill (what the DOM renders). */
export function pillView(s) {
  const mascot = s.listening ? LISTENING_MASCOT : MASCOT_BY_MODE[s.mode] || "hidden";
  const v = { visible: !HIDDEN_MODES.includes(s.mode), mascot, text: "", sub: "", hint: "", badge: "", progress: null, buttons: [], choices: [], fading: false };
  const p = s.proposal;
  const r = s.receipt;
  switch (s.mode) {
    case MODES.OFFER:
      v.text = shortPill(restoreClippedCaseId(p.pill_text || p.what, p.case_id));
      v.hint = ACCEPT_KEY;
      if (p.kind === "repeat_offer") { // "Same for the other 3?"
        v.buttons = [{ id: "accept", label: "Yes, same", primary: true }, { id: "wave_off", label: "No" }];
      } else if (p.kind === "question" && (p.alternatives || []).length) {
        // Medium-sure: the safe option worded as a question, alternatives as clean clickable choices.
        v.choices = [{ index: -1, label: "Yes", primary: true }, ...p.alternatives.map((a, i) => ({ index: i, label: choiceLabel(a) }))];
        v.buttons = [{ id: "wave_off", label: "Not now" }];
      } else {
        v.buttons = [{ id: "accept", label: "Run", primary: true }, { id: "wave_off", label: "Not now" }];
      }
      break;
    case MODES.RUNNING: {
      const pr = s.progress || {};
      v.text = pr.total ? "Step " + pr.step + " of " + pr.total : pr.label || "Working…";
      v.sub = pr.total ? pr.label : "";
      v.progress = pr.total ? pr.step / pr.total : null;
      v.hint = "agent · " + ((p && p.case_id) || (r && r.case_id) || "");
      break;
    }
    case MODES.ASKING:
      v.text = shortPill((r && r.mid_run_question) || (p && p.pill_text) || "Continue?");
      v.hint = ACCEPT_KEY + " yes · ⌥← no";
      v.buttons = [{ id: "accept", label: "Yes", primary: true }, { id: "wave_off", label: "No" }];
      break;
    case MODES.CONFIRM_SEND:
      v.text = "Draft ready · send?";
      v.sub = (r && r.confirm_send_prompt) || "";
      v.hint = "Esc keeps draft";
      v.buttons = [{ id: "confirm_send", label: "Confirm & Send", primary: true }, { id: "keep_draft", label: "Keep draft" }];
      break;
    case MODES.DONE:
      v.text = "Done · " + Math.max(1, Math.round((s.elapsedMs || 0) / 1000)) + " s";
      v.sub = (r && r.receipt_text) || "";
      if (r && r.undo_token && !s.sent) v.buttons = [{ id: "undo", label: "Undo" }];
      break;
    case MODES.WAVED_OFF:
    case MODES.UNDONE:
    case MODES.ERROR:
      v.text = s.note || "";
      v.fading = true;
      break;
    default:
      break;
  }
  // Simulated outcomes are always labelled in the visible pill (mock replay / offline fallback).
  if (v.visible && (s.simulated || s.apiSource === "mock" || (r && r.mock_mode === true))) v.badge = "Simulated";
  return v;
}

/** Pure view model of the 3-part details card (What · Why + quote · Source). */
export function cardView(s) {
  const p = s.proposal;
  const r = s.receipt;
  const open = Boolean(s.detailsOpen && (p || r));
  if (!open) return { open: false };
  const alts = (p && p.alternatives) || [];
  const chosenAlt = s.altIndex >= 0 ? alts[s.altIndex] : null;
  const what = [];
  if (chosenAlt) what.push(chosenAlt);
  else if (p && p.what) what.push(p.what);
  if (!chosenAlt && p) for (const g of p.ghost_fields || []) {
    const val = String(g.value).replace(/\s+/g, " ");
    what.push(g.label + ": " + (val.length > 80 ? val.slice(0, 79) + "…" : val));
  }
  const source = [];
  if (p && p.source_summary) source.push(p.source_summary);
  if (p && p.requires_send_confirmation) source.push("Draft only, not sent");
  if (r && r.mock_mode) source.push("mock replay");
  if (p && p.kind === "repeat_offer" && (p.repeat_targets || []).length) what.push("Cases: " + p.repeat_targets.map((t) => t.label || t.case_id).join(", "));
  if (s.mode === MODES.OFFER && alts.length && p.kind !== "repeat_offer") source.push("⌥↓ other");
  return {
    open: true,
    what,
    why: (p && p.why) || "",
    quote: (p && p.evidence_quote) || "",
    source: source.join(" · "),
    note: s.operatorNote || "",
    noteEditing: Boolean(s.noteEditing),
    listening: Boolean(s.listening),
    choices: s.mode === MODES.OFFER && p && p.kind === "question" ? alts.map(choiceLabel) : [],
    steps: (r && r.steps) || [],
  };
}

// ---------------------------------------------------------------------------------------------------------------------
// Trust layer + optional speech. They live in this file on purpose: demo-site, chrome-extension, desktop-shell and
// backend/api/server.py ship fixed file lists, so a new module would be a 404 / a failed allowlist there.
// ---------------------------------------------------------------------------------------------------------------------

// Quiet "trust" layer shared by the desktop pill controller and the browser desk controller.
//   - History: every time Pip stays silent for a reason worth knowing ("stayed quiet: says already paid"), plus what the
//     person accepted / waved off / undid. Silence is NEVER shown as a pop-up (Kai's design decision, issue #42); it is
//     only visible when the person opens History.
//   - Quiet notes: "Learned: already paid -> stay quiet · Undo" and "Done: follow-up Mon 14 Dec · Undo" are one small
//     muted line above the mascot, never a pop-up and never a mascot peek.
//   - Routines view: plain-sentence routine cards, suggested routines marked "new, asks first", learned items with Undo.
//   - Outcome reporting (POST /api/v1/outcome) is best-effort: a backend without the endpoint never breaks the pill.
const REASON_TEXT = {
  user_typing: "you are typing", idle_below_threshold: "waiting for a pause", case_waved_off: "you waved this case off",
  no_readable_text: "cannot read this screen", unknown_workflow: "no routine for this screen", reply_not_visible: "reply not open yet",
  facts_not_visible: "facts not on screen", missing_facts: "facts not on screen", no_option_fits: "no routine option fits",
  conflict: "two options fit, so not sure", unsure: "not sure enough", low_confidence: "not sure enough",
  date_in_past: "that date has passed", user_cancelled: "cancelled, as you asked",
};

export const MAX_HISTORY = 100;
export const MAX_NOTES = 3;
/** Local guards: the person is busy or already said no. Not interesting enough for History. */
const LOCAL_REASONS = new Set(["user_typing", "idle_below_threshold", "case_waved_off"]);
/** Nothing to judge yet (screen not ready / no routine): not "Pip chose to stay quiet". */
const NOT_READY_REASONS = new Set(["reply_not_visible", "facts_not_visible", "unknown_workflow", "no_readable_text", "missing_facts", "not_visible", "api_unreachable", "stay_silent", "internal_error"]);
const stripKey = (t) => String(t || "").replace(/\s*⌥\S*\s*$/u, "").trim();

export const TRUST_INITIAL = Object.freeze({ history: [], notes: [], panel: null, routines: null, learned: null, routinesSource: null, listening: false, noteUnderstood: false });

/** Short human phrase for why Pip stayed quiet ("says already paid"). */
export function humanReason(p) {
  if (!p) return "";
  const text = p.held_back_reason || p.why || REASON_TEXT[p.reason_silent] || String(p.reason_silent || "").replace(/_/g, " ");
  return String(text || "").replace(/\s+/g, " ").trim();
}

/** "Learned: …" text of a learned_note proposal (contract kind learned_note). */
export function learnedText(p) {
  const raw = stripKey(p.what || p.pill_text || p.why || "");
  return /^learned\b/i.test(raw) ? raw : "Learned: " + raw;
}

export function createTrustLayer({ getState, set, api = {}, reportOutcomes = false, sessionId = "pip", now = () => Date.now(), schedule = (fn, ms) => setTimeout(fn, ms),
  cancel = (t) => clearTimeout(t), noteMs = 12000, speech = null, onSpeech = () => {} } = {}) {
  let seq = 0;
  const timers = new Map();

  function addHistory(kind, caseId, text) {
    const list = getState().history;
    const last = list[0];
    if (last && last.kind === kind && last.case_id === caseId && last.text === text) return last; // no repeated lines
    const entry = { id: "h" + ++seq, ts: now(), kind, case_id: String(caseId || ""), text };
    set({ history: [entry, ...list].slice(0, MAX_HISTORY) });
    return entry;
  }
  /** stay_silent from the brain -> History only (never on screen). Returns the entry, or null for noise. */
  function recordSilent(p) {
    if (!p || p.decision !== "stay_silent" || p.kind === "learned_note") return null;
    const reason = String(p.reason_silent || "");
    if (LOCAL_REASONS.has(reason) || NOT_READY_REASONS.has(reason)) return null;
    return addHistory("stayed_quiet", p.case_id, "stayed quiet: " + humanReason(p));
  }

  /** Automatic outcome reports (accepted / waved off / undone) are opt-in: main's server has no /api/v1/outcome route yet and
   *  desktop-shell's service allows only notice/execute/confirm-send/undo. Explicit learned-item actions always report (force). */
  function report(kind, caseId, extra = {}, force = false) {
    if (typeof api.outcome !== "function" || !(reportOutcomes || force)) return;
    try {
      const r = api.outcome({ session_id: String(sessionId), case_id: String(caseId || ""), kind, ...extra });
      if (r && typeof r.catch === "function") r.catch(() => {});
    } catch { /* best-effort */ }
  }

  function dropNote(id) {
    if (timers.has(id)) { cancel(timers.get(id)); timers.delete(id); }
    set({ notes: getState().notes.filter((n) => n.id !== id) });
  }
  function pushNote(note) {
    const id = "n" + ++seq;
    const n = { id, kind: note.kind || "info", text: String(note.text || ""), learned_id: note.learned_id || null, undo_token: note.undo_token || null, case_id: String(note.case_id || "") };
    const keep = getState().notes.slice(-(MAX_NOTES - 1));
    for (const old of getState().notes) if (!keep.includes(old) && timers.has(old.id)) { cancel(timers.get(old.id)); timers.delete(old.id); }
    set({ notes: [...keep, n] });
    if (noteMs > 0) timers.set(id, schedule(() => { timers.delete(id); set({ notes: getState().notes.filter((x) => x.id !== id) }); }, noteMs));
    return id;
  }
  /** learned_note proposal -> quiet "Learned: … · Undo" line. True when it was one. */
  function noteFromProposal(p) {
    if (!p || p.kind !== "learned_note") return false;
    pushNote({ kind: "learned", text: learnedText(p), learned_id: p.learned_id, case_id: p.case_id });
    addHistory("learned", p.case_id, learnedText(p).replace(/^Learned:\s*/i, "learned: "));
    return true;
  }
  /** Pip finished something on its own: "Done: follow-up Mon 14 Dec · Undo" (no pop-up). */
  function noteDone({ text, undo_token = null, case_id = "" } = {}) {
    const t = String(text || "").replace(/^done:\s*/i, "");
    addHistory("done", case_id, "did on its own: " + t);
    return pushNote({ kind: "done", text: "Done: " + t, undo_token, case_id });
  }
  async function undoNote(id) {
    const n = getState().notes.find((x) => x.id === id);
    if (!n) return { ignored: "no_such_note" };
    dropNote(id);
    if (n.kind === "learned") {
      report("undo_learning", n.case_id, { learned_id: n.learned_id || undefined }, true);
      addHistory("undone", n.case_id, "undid: " + n.text.replace(/^Learned:\s*/i, ""));
      return { undone: "learned" };
    }
    if (n.kind === "done" && n.undo_token && typeof api.undo === "function") {
      try {
        await api.undo({ undo_token: String(n.undo_token) });
        addHistory("undone", n.case_id, "undid: " + n.text.replace(/^Done:\s*/i, ""));
        return { undone: "done" };
      } catch {
        pushNote({ kind: "info", text: "Couldn't undo. Check " + (n.case_id || "the case") + " by hand." });
        return { error: "undo_failed" };
      }
    }
    return { ignored: n.kind };
  }

  // ---- History / Routines panel ------------------------------------------------------------------
  async function refreshRoutines() {
    try {
      const [r, l] = await Promise.all([api.routines ? api.routines() : null, api.learned ? api.learned() : null]);
      set({ routines: r ? r.items : [], learned: l ? l.items : [], routinesSource: (r && r.source) || null });
    } catch {
      set({ routines: [], learned: [], routinesSource: "unavailable" });
    }
  }
  function togglePanel(name) {
    const next = getState().panel === name ? null : name;
    set({ panel: next });
    if (next === "routines") refreshRoutines();
    return next;
  }
  async function deleteRoutine(id) {
    let r = { ok: false, reason: "no_api" };
    try { r = api.deleteRoutine ? await api.deleteRoutine(id) : r; } catch { r = { ok: false, reason: "error" }; }
    if (r && r.ok) { addHistory("deleted", "", "deleted routine: " + id); await refreshRoutines(); } else {
      pushNote({ kind: "info", text: "Couldn't delete: the backend has no delete endpoint yet." });
    }
    return r;
  }
  async function learningAction(kind, learnedId, caseId = "") {
    try { if (api.outcome) await api.outcome({ session_id: String(sessionId), case_id: caseId, kind, learned_id: String(learnedId) }); } catch { /* best-effort */ }
    addHistory(kind === "confirm_learning" ? "learned" : "undone", caseId, (kind === "confirm_learning" ? "confirmed: " : "undid: ") + learnedId);
    await refreshRoutines();
  }

  // ---- optional voice note (Web Speech API); typed notes never depend on it ------------------------
  const speechAvailable = Boolean(speech && speech.supported !== false);
  function startListening() {
    if (!speechAvailable) return false;
    set({ listening: true });
    speech.start((text) => { set({ listening: false }); if (String(text || "").trim()) onSpeech(String(text)); }, () => set({ listening: false }));
    return true;
  }
  function stopListening() { if (speechAvailable) speech.stop(); set({ listening: false }); }

  return {
    addHistory, recordSilent, report, pushNote, noteFromProposal, noteDone, dismissNote: dropNote, undoNote,
    togglePanel, closePanel: () => set({ panel: null }), refreshRoutines, deleteRoutine,
    confirmLearning: (id, caseId) => learningAction("confirm_learning", id, caseId),
    undoLearning: (id, caseId) => learningAction("undo_learning", id, caseId),
    speechAvailable, startListening, stopListening,
  };
}

/** Quiet note lines (no pop-up): [{ id, text, undo }]. */
export function notesView(s) {
  return (s.notes || []).map((n) => ({ id: n.id, kind: n.kind, text: n.text, undo: n.kind === "learned" || (n.kind === "done" && Boolean(n.undo_token)) ? "Undo" : "" }));
}

/** History + Routines panel view model. */
export function panelView(s) {
  const open = Boolean(s.panel);
  if (!open) return { open: false };
  const history = (s.history || []).map((h) => ({ id: h.id, kind: h.kind, text: (h.case_id ? h.case_id + " · " : "") + h.text, ts: h.ts }));
  const learned = s.learned || [];
  const routines = (s.routines || []).map((r) => {
    const mine = learned.filter((l) => l.routine_id === r.id && l.status !== "undone");
    const suggested = r.status === "draft";
    return {
      id: r.id, title: r.title, badge: suggested ? "new, asks first" : r.status === "off" ? "off" : "",
      summary: r.summary || (r.trust === "auto_when_sure" ? "Ask me first: off." : "Ask me first: on."),
      rules: r.rules || [], suggested, deletable: suggested, // suggested routines are deletable; the team's routines stay (edit-by-sentence comes with the brain issue)
      learned: mine.map((l) => ({ id: l.id, name: l.name, from: l.learned_from, pending: l.status === "pending" })),
    };
  });
  return { open: true, tab: s.panel, history, routines, source: s.routinesSource || "", empty: s.panel === "history" ? history.length === 0 : routines.length === 0 };
}

// Optional spoken note (Web Speech API). Typed notes (⌥Space) never depend on it: when the browser has no speech
// recognition (headless tests, Firefox, no mic permission) createWebSpeech() returns null and the UI shows no mic.
// The recognised text goes through exactly the same path as a typed note (sent as user_note, 280 chars max).
// Audio stays in the browser's own recogniser; Pip itself never records, stores or uploads audio here.

/** @returns {{supported: true, start(onText, onEnd), stop()} | null} */
export function createWebSpeech(win = typeof window !== "undefined" ? window : {}, lang = "en-US") {
  const Ctor = win && (win.SpeechRecognition || win.webkitSpeechRecognition);
  if (typeof Ctor !== "function") return null;
  let rec = null;
  return {
    supported: true,
    start(onText, onEnd) {
      try {
        rec = new Ctor();
        rec.lang = lang;
        rec.interimResults = false;
        rec.maxAlternatives = 1;
        rec.continuous = false;
        rec.onresult = (e) => {
          const r = e && e.results && e.results[0] && e.results[0][0];
          onText(r ? String(r.transcript || "") : "");
        };
        rec.onerror = () => onEnd();
        rec.onend = () => onEnd();
        rec.start();
      } catch { onEnd(); }
    },
    stop() { try { if (rec) rec.stop(); } catch { /* already stopped */ } },
  };
}
