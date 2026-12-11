// Pip desktop pill state machine (pure logic, no DOM). Drives docs/kai-ui/README.md:
// off → watching (invisible) → offer → running → asking / confirm_send → done (+Undo) → watching.
// Wave-off (Esc / ⌥←) suppresses that case for the rest of the session.
import { keyToAction, HIDDEN_MODES } from "./keys.mjs";

export const MODES = Object.freeze({
  OFF: "off", WATCHING: "watching", OFFER: "offer", RUNNING: "running", ASKING: "asking",
  CONFIRM_SEND: "confirm_send", DONE: "done", WAVED_OFF: "waved_off", UNDONE: "undone", ERROR: "error",
});

/** Mascot visual state per mode (CSS: [data-mascot=...]). */
export const MASCOT_BY_MODE = Object.freeze({
  off: "sleeping", watching: "hidden", offer: "peek", running: "working", asking: "asking",
  confirm_send: "asking", done: "done", waved_off: "sinking", undone: "sinking", error: "sinking",
});

export const MAX_PILL_WORDS = 6;
const WORKFLOWS = ["invoice-follow-up", "purchase-routing", "unknown"];

/** Strip trailing key hints (we render our own) and keep the pill to ~6 words. */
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
  if (input.screenshot_b64 !== undefined) ev.screenshot_b64 = input.screenshot_b64 === null ? null : String(input.screenshot_b64);
  return ev;
}

/** Map a chosen alternative (⌥↓) onto the ExecutionRequest. */
function applyAlternative(p, alt, req) {
  if (!alt) return;
  if (p.workflow_id === "purchase-routing") {
    req.operator_answer = alt;
  } else if (/remind|draft/i.test(alt)) {
    req.action_type = "draft_reminder";
  } else if (/follow/i.test(alt)) {
    req.action_type = "schedule_followup";
  }
}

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
  const subs = new Set();
  let timer = null;
  let epoch = 0;
  let noticeInFlight = false;

  const set = (patch) => { s = { ...s, ...patch }; for (const fn of subs) fn(s); };
  const clearTimer = () => { if (timer !== null) { cancel(timer); timer = null; } };
  const later = (ms, fn) => { clearTimer(); timer = schedule(() => { timer = null; fn(); }, ms); };
  const idleMode = () => (s.watching ? MODES.WATCHING : MODES.OFF);

  function backToIdle() {
    clearTimer();
    set({ mode: idleMode(), proposal: null, receipt: null, detailsOpen: false, noteEditing: false, altIndex: -1,
      operatorNote: null, progress: null, note: null, sent: false, elapsedMs: 0 });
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
    if (!proposal || proposal.decision === "stay_silent") return silent((proposal && proposal.reason_silent) || "stay_silent");
    if (s.wavedOff.includes(String(proposal.case_id))) return silent("case_waved_off");
    set({ mode: MODES.OFFER, proposal, detailsOpen: false, altIndex: -1, operatorNote: null });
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
    const req = buildExecutionRequest(p, { altIndex: s.altIndex, operatorNote: s.operatorNote, operatorAnswer: extra.operatorAnswer ?? null });
    const my = ++epoch;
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
    return applyReceipt(r, started);
  }

  async function accept() {
    switch (s.mode) {
      case MODES.OFFER: return run();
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
    set({ detailsOpen: true, noteEditing: true });
    return true;
  }
  function addNote(text) {
    if (![MODES.OFFER, MODES.ASKING].includes(s.mode)) return false;
    const t = String(text || "").trim();
    set({ operatorNote: t || null, noteEditing: false });
    return true;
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
    other, startNote, addNote, dispatch, handleKey,
    get sessionId() { return sessionId; },
  };
}

/** Pure view model of the bottom pill (what the DOM renders). */
export function pillView(s) {
  const mascot = MASCOT_BY_MODE[s.mode] || "hidden";
  const v = { visible: !HIDDEN_MODES.includes(s.mode), mascot, text: "", sub: "", hint: "", badge: "", progress: null, buttons: [], fading: false };
  const p = s.proposal;
  const r = s.receipt;
  switch (s.mode) {
    case MODES.OFFER:
      v.text = shortPill(p.pill_text || p.what);
      v.hint = "⌥→";
      v.buttons = [{ id: "accept", label: "Run", primary: true }, { id: "wave_off", label: "Not now" }];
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
      v.hint = "⌥→ yes · ⌥← no";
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
  if (s.mode === MODES.OFFER && alts.length) source.push("⌥↓ other");
  return {
    open: true,
    what,
    why: (p && p.why) || "",
    quote: (p && p.evidence_quote) || "",
    source: source.join(" · "),
    note: s.operatorNote || "",
    noteEditing: Boolean(s.noteEditing),
    steps: (r && r.steps) || [],
  };
}
