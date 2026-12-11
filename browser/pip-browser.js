/**
 * In-tab Pip for the real Marble Invoice Desk: ONE watch switch, ONE mascot pill (issue #26).
 *
 *   <script type="module">
 *     import { mountPipBrowser } from "/browser/pip-browser.js";
 *     mountPipBrowser({ baseUrl: "http://127.0.0.1:8000", mockMode: true });
 *   <\/script>
 *
 * Reuses the browser notice detector (notice.js) and ghost session (ghost-overlay.js) and paints them
 * with the desktop mascot UI (desktop/pip-ui.mjs + desktop/pip.css, injected automatically).
 *
 * Flow: read reply + >=600 ms idle -> ONE POST /api/v1/notice -> offer pill
 *   -> details (⌥↑ / hover / mascot click): quote + source in the card, muted ghost values in the REAL fields
 *   -> Run (⌥→ / button): ONE POST /api/v1/execute with the inline edits (⌥→ is the ONE accept key everywhere)
 *   -> done (+ Undo when the receipt allows it) | Confirm & Send / Keep draft (Esc keeps the draft).
 */
import { createNoticeDetector, DEFAULT_COOLDOWN_MS } from "./notice.js";
import { createGhostSession, findGhostElement, fieldProblem, isValidDateValue, GHOST_CSS } from "./ghost-overlay.js";
import { createPipClient, buildExecutionRequest } from "./api-client.js";
import { MODES, initialState, applyAlternative, createTrustLayer, createWebSpeech } from "../desktop/pill-state.mjs";
import { keyToAction, HIDDEN_MODES } from "../desktop/keys.mjs";
import { mountPip } from "../desktop/pip-ui.mjs";

export const DEFAULT_SELECTORS = {
  read: "#read", // "Read latest reply" button
  heading: "#heading", // "<Name> / <INV-id>"
  reply: "#msg", // reply blockquote (hidden until read)
  queue: "#queue", // case buttons
  reset: "#reset",
  load: "#load",
};
const OFFER_TTL_MS = 15000; // an ignored pill fades harmlessly
const PIP_UI = '[data-pip-ui="1"]';
const NEW_OFFER_MODES = [MODES.WATCHING, MODES.WAVED_OFF, MODES.UNDONE, MODES.ERROR];
const DETAIL_MODES = [MODES.OFFER, MODES.ASKING, MODES.CONFIRM_SEND, MODES.DONE, MODES.RUNNING];
const WEEKDAY_LABEL_RE = /\b(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun) \d{1,2} (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b/;
/** "2026-12-17" -> "Thu 17 Dec" (UTC date maths, so the label never shifts with the viewer's timezone). */
function dayLabel(iso) {
  const [y, m, d] = iso.split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  const wd = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][dt.getUTCDay()];
  const mo = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][m - 1];
  return wd + " " + d + " " + mo;
}
const mounted = new WeakMap(); // doc -> controller (one Pip per page, even if the launcher injects twice)

/**
 * Pure keyboard mapping. ⌥→ is the ONE accept key (same as on the desktop and for purchases); Tab and Enter keep their
 * normal meaning in the form. While the ghost preview is open, Esc closes the preview; everything else follows the
 * desktop ⌥ key map (⌥→ run / send, Esc / ⌥← wave off or keep draft, ⌥↑ details, ⌥Space note).
 */
export function keyAction(s, e) {
  if (!s || !e || HIDDEN_MODES.includes(s.mode)) return null;
  if (s.mode === MODES.OFFER && s.detailsOpen && !e.altKey && e.key === "Escape") return "dismiss";
  return keyToAction(e, s);
}

/** Is this keydown the user typing text (not a Pip shortcut / navigation)? */
export function isTypingKey(e) {
  const tag = String((e.target && e.target.tagName) || "").toUpperCase();
  const editable = tag === "INPUT" || tag === "TEXTAREA" || Boolean(e.target && e.target.isContentEditable);
  if (!editable || e.ctrlKey || e.metaKey || e.altKey) return false;
  return e.key === "Backspace" || e.key === "Delete" || e.key === "Enter" || (typeof e.key === "string" && e.key.length === 1);
}

/** Ghost CSS + desktop/pip.css (resolved next to this module, so it works from any page path). */
export function injectStyles(doc, cssHref) {
  if (!doc.getElementById || !doc.getElementById("pip-browser-style")) {
    const style = doc.createElement("style");
    style.id = "pip-browser-style";
    style.textContent = GHOST_CSS;
    (doc.head || doc.body).append(style);
  }
  if (cssHref === false) return;
  if (doc.getElementById && doc.getElementById("pip-desktop-css")) return;
  const link = doc.createElement("link");
  link.id = "pip-desktop-css";
  link.rel = "stylesheet";
  link.href = cssHref || new URL("../desktop/pip.css", import.meta.url).href;
  (doc.head || doc.body).append(link);
}

export function mountPipBrowser(opts = {}) {
  const win = opts.win || (typeof window !== "undefined" ? window : {});
  const doc = opts.doc || win.document;
  if (mounted.has(doc)) return mounted.get(doc);
  const sel = { ...DEFAULT_SELECTORS, ...(opts.selectors || {}) };
  const now = opts.now || (() => Date.now());
  const setTimer = opts.setTimer || ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = opts.clearTimer || ((id) => clearTimeout(id));
  const mockMode = opts.mockMode !== undefined ? opts.mockMode : win.PIP_MOCK_MODE !== false; // MOCK_MODE=true default
  const client = opts.client || createPipClient({
    baseUrl: opts.baseUrl || win.PIP_API_URL || undefined,
    fetchImpl: opts.fetchImpl,
    mockMode,
    timeoutMs: opts.timeoutMs,
    actionTimeoutMs: opts.actionTimeoutMs,
  });
  const offerTtlMs = opts.offerTtlMs ?? OFFER_TTL_MS;
  const cooldownMs = opts.cooldownMs ?? DEFAULT_COOLDOWN_MS;
  const noteMs = opts.noteMs ?? 2200;
  const doneMs = opts.doneMs ?? 8000;
  const confirmArmMs = opts.confirmArmMs ?? 400;

  let s = { ...initialState(), simulated: false };
  const subs = new Set();
  let lastEvent = null; // NoticeEvent of the offer on screen (re-sent with user_note)
  let notePending = null;
  let proposal = null; // raw proposal on screen
  let proposalSimulated = false; // came from the local mock -> actions are simulated locally
  let session = null; // ghost session while the preview is open
  let prior = {}; // field_id -> { el, value } before Pip touched the form (for Undo)
  let submitted = {}; // edited_values of the last execute
  let keptEdits = null; // user's explicit edits kept across closing / reopening the preview (issue #59)
  let ttlTimer = null;
  let noteTimer = null;
  let destroyed = false;
  let noticeVersion = 0; // invalidates late notice responses
  let epoch = 0; // invalidates late action responses
  const log = [];
  const record = (kind, detail = {}) => log.push({ kind, ...detail });

  const set = (patch) => {
    s = { ...s, ...patch };
    for (const fn of subs) fn(s);
  };
  const idleMode = () => (s.watching ? MODES.WATCHING : MODES.OFF);
  const sessionId = opts.sessionId || "pip-browser-" + now().toString(36);
  const trust = createTrustLayer({
    getState: () => s, set, sessionId, now, schedule: setTimer, cancel: clearTimer, noteMs: opts.quietNoteMs ?? 12000, reportOutcomes: opts.reportOutcomes === true,
    speech: opts.speech !== undefined ? opts.speech : createWebSpeech(win),
    onSpeech: (text) => addNote(text),
    api: {
      outcome: (body) => client.postOutcome && client.postOutcome(body),
      routines: () => client.getRoutines(),
      learned: () => client.getLearned(),
      deleteRoutine: (id) => client.deleteRoutine(id),
      undo: async (req) => {
        const { receipt } = await client.postUndo(req, { simulated: true, caseId: "" });
        if (receipt.status === "failed") throw new Error("undo failed");
        return receipt;
      },
    },
  });
  /**
   * Card proposal: ghost fields show what would be submitted. A cleared field shows as empty (never the
   * stale suggestion) and, while an edited field is empty / invalid, the card carries a short cue.
   * The desk can only preview the ghost values of the offer itself; a medium-sure question keeps its alternatives as choices.
   */
  const display = (p, values, problems = []) => {
    if (!p) return p;
    const liveWhat = (what) => {
      // The heading follows the pending edit: a valid new date replaces the suggested weekday label and ISO value.
      let out = String(what || "");
      for (const g of p.ghost_fields || []) {
        const v = values && values[g.field_id] !== undefined ? String(values[g.field_id]).trim() : null;
        if (v === null || v === g.value || !/date/i.test(g.field_id) || !isValidDateValue(v)) continue;
        out = out.split(g.value).join(v).replace(WEEKDAY_LABEL_RE, dayLabel(v));
      }
      return out;
    };
    const bad = new Map((problems || []).map((x) => [x.field_id, x]));
    const out = {
      ...p,
      alternatives: p.kind === "question" ? [...(p.alternatives || [])] : [],
      ghost_fields: (p.ghost_fields || []).map((g) => {
        if (!values || values[g.field_id] === undefined) return g;
        const v = values[g.field_id];
        if (bad.has(g.field_id) && String(v).trim() === "") return { ...g, value: "(empty)" };
        return { ...g, value: v };
      }),
    };
    if (bad.size) out.what = [...bad.values()].map((x) => x.cue).join(" ");
    else if (values) out.what = liveWhat(p.what);
    return out;
  };
  /** Refresh the open review card from the live field values. */
  const refreshPreview = () => {
    if (s.mode === MODES.OFFER && s.detailsOpen && session) {
      const next = display(proposal, session.values(), session.problems());
      // Issue #97: clicking Run blurs the edited field, and that blur fires `change` between mousedown and
      // mouseup. The input events already painted this exact preview, so a repaint here would only rebuild
      // the pill, detach the pressed Run button and lose the first click. Repaint only when something changed.
      if (JSON.stringify(next) === JSON.stringify(s.proposal)) return;
      set({ proposal: next });
    }
  };

  function snapshot() {
    const heading = String((doc.querySelector(sel.heading) || {}).textContent || "");
    const parts = heading.split(" / ");
    const reply = doc.querySelector(sel.reply);
    return {
      caseId: (parts.length > 1 ? parts[parts.length - 1] : heading).trim(),
      caseTitle: (parts.length > 1 ? parts[0] : "").trim(),
      visibleText: reply ? String(reply.textContent || "") : "",
      replyVisible: Boolean(reply) && !reply.hidden,
    };
  }

  function clearTtl() {
    if (ttlTimer !== null) clearTimer(ttlTimer);
    ttlTimer = null;
  }
  function clearNote() {
    if (noteTimer !== null) clearTimer(noteTimer);
    noteTimer = null;
  }
  function armTtl() {
    clearTtl();
    ttlTimer = setTimer(() => {
      ttlTimer = null;
      if (s.mode === MODES.OFFER && !s.detailsOpen) cancelOffer("offer_faded");
    }, offerTtlMs);
  }
  function closeSession() {
    if (session && session.isOpen) {
      const edits = session.userEdits();
      keptEdits = Object.keys(edits).length ? edits : null;
      session.dismiss();
    }
    session = null;
  }
  /** Open a ghost session, bringing back explicit edits the user made before the preview was closed. */
  function startSession(p) {
    session = createGhostSession(doc, p);
    session.open();
    if (keptEdits) session.restoreEdits(keptEdits);
    return session;
  }
  function backToIdle() {
    clearTtl();
    clearNote();
    closeSession();
    proposal = null;
    keptEdits = null;
    detector.setOfferActive(null);
    lastEvent = null;
    notePending = null;
    set({ mode: idleMode(), proposal: null, receipt: null, detailsOpen: false, noteEditing: false, altIndex: -1,
      operatorNote: null, progress: null, note: null, sent: false, elapsedMs: 0, simulated: false, listening: false, noteUnderstood: false });
  }
  function transient(mode, note) {
    clearTtl();
    closeSession();
    proposal = null;
    keptEdits = null;
    detector.setOfferActive(null);
    set({ mode, note, detailsOpen: false, noteEditing: false, progress: null });
    clearNote();
    noteTimer = setTimer(() => { noteTimer = null; if (s.mode === mode) backToIdle(); }, noteMs);
  }

  /** Withdraw what is on screen. Late notice/action results can never reopen it. */
  function cancelOffer(reason, { keepRun = false } = {}) {
    noticeVersion++;
    if (s.mode === MODES.OFFER) {
      const caseId = proposal.case_id;
      record("offer_cancelled", { reason, case_id: caseId });
      detector.startCooldown(caseId, cooldownMs);
      backToIdle();
      return;
    }
    if ([MODES.RUNNING, MODES.CONFIRM_SEND, MODES.ASKING].includes(s.mode)) {
      if (keepRun) return;
      epoch++;
      record("run_hidden", { reason, case_id: proposal && proposal.case_id });
      backToIdle();
      return;
    }
    if (s.mode === MODES.DONE || s.mode === MODES.WAVED_OFF || s.mode === MODES.UNDONE || s.mode === MODES.ERROR) backToIdle();
  }

  async function sendNotice(event) {
    const version = ++noticeVersion;
    record("notice_sent", { case_id: event.case_id, idle_ms: event.idle_ms });
    const { proposal: p, source, error } = await client.postNotice(event);
    record("proposal", { case_id: event.case_id, decision: p.decision, source, error });
    if (!destroyed && trust.noteFromProposal(p)) return p; // "Learned: … · Undo": a quiet line, never a pop-up
    if (!destroyed && p.decision === "stay_silent" && source !== "error") trust.recordSilent(p); // History only
    const repeat = p.kind === "repeat_offer" && p.decision === "offer";
    if (destroyed || p.decision !== "offer" || (!repeat && (!Array.isArray(p.ghost_fields) || p.ghost_fields.length === 0))) {
      if (p.decision !== "offer") record("stay_silent", { case_id: event.case_id, reason: p.reason_silent });
      return p;
    }
    lastEvent = event;
    // Re-check the world after the round trip: never pop up late over typing, another invoice or a wave-off.
    const current = snapshot();
    if (version !== noticeVersion || !detector.isWatching() || detector.isTyping() || !NEW_OFFER_MODES.includes(s.mode) ||
        !current.replyVisible || current.visibleText !== event.visible_text ||
        current.caseId !== event.case_id || p.case_id !== event.case_id || s.wavedOff.includes(p.case_id)) {
      record("stay_silent", { case_id: event.case_id, reason: "stale_after_response" });
      return p;
    }
    clearNote();
    proposal = p;
    proposalSimulated = source !== "backend";
    prior = {};
    keptEdits = null;
    detector.setOfferActive(p.case_id);
    set({ mode: MODES.OFFER, proposal: display(p), receipt: null, detailsOpen: false, noteEditing: false, operatorNote: null,
      sent: false, simulated: proposalSimulated, apiSource: source, noteUnderstood: false });
    armTtl();
    record("offer_shown", { case_id: p.case_id, source });
    return p;
  }

  const detector = createNoticeDetector({
    sessionId,
    getSnapshot: snapshot,
    send: sendNotice,
    onSuppressed: (reason, caseId) => record("suppressed", { reason, case_id: caseId }),
    now,
    setTimer,
    clearTimer,
    cooldownMs,
    idleMs: opts.idleMs,
    watching: false,
  });

  /** Ghost preview: write muted values into the real fields (remembering what was there for Undo). */
  function openPreview() {
    if (s.mode !== MODES.OFFER || !proposal) return false;
    clearTtl();
    if (!session) {
      prior = {};
      for (const g of proposal.ghost_fields || []) {
        const el = findGhostElement(doc, g.field_id);
        if (el) prior[g.field_id] = { el, value: String(el.value ?? "") };
      }
      startSession(proposal);
      record("opened", { case_id: proposal.case_id, fields: session.shownFieldIds() });
    }
    if (!s.detailsOpen) set({ detailsOpen: true, proposal: display(proposal, session.values(), session.problems()) });
    return true;
  }
  function closePreview() {
    if (s.mode !== MODES.OFFER) return false;
    closeSession();
    set({ detailsOpen: false, noteEditing: false, proposal: display(proposal, keptEdits) });
    record("dismissed", { case_id: proposal.case_id });
    armTtl();
    return true;
  }
  function setDetails(open) {
    if (s.mode === MODES.OFFER) return open ? openPreview() : closePreview();
    if (!DETAIL_MODES.includes(s.mode)) return false;
    if (s.detailsOpen !== Boolean(open)) set({ detailsOpen: Boolean(open), noteEditing: open ? s.noteEditing : false });
    return s.detailsOpen;
  }
  function restorePrior() {
    for (const { el, value } of Object.values(prior)) el.value = value;
  }

  function applyReceipt(r, source, started) {
    const simulated = proposalSimulated || source === "mock-fallback" || r.mock_mode === true;
    const elapsedMs = Math.max(Number(r.elapsed_ms) || 0, now() - started);
    clearNote();
    switch (r.status) {
      case "done":
        set({ mode: MODES.DONE, receipt: r, elapsedMs, progress: null, note: null, simulated });
        noteTimer = setTimer(() => { noteTimer = null; if (s.mode === MODES.DONE) backToIdle(); }, doneMs);
        break;
      case "awaiting_send_confirmation":
        set({ mode: MODES.CONFIRM_SEND, receipt: r, elapsedMs, progress: null, confirmArmedAt: now(), simulated });
        break;
      case "needs_user_input":
        set({ mode: MODES.ASKING, receipt: r, progress: null, simulated });
        break;
      case "undone":
        restorePrior();
        set({ simulated });
        transient(MODES.UNDONE, r.receipt_text || "Reverted");
        break;
      default:
        set({ simulated: false });
        transient(MODES.ERROR, r.receipt_text || "Run failed");
    }
    return { receipt: r, source };
  }

  /** "Same for the other 3?": nothing runs as a batch. The host sends ONE notice per target (opts.onRepeat). */
  function acceptRepeat() {
    const p = proposal;
    const targets = p.repeat_targets || [];
    trust.report("accepted", p.case_id, { proposal_id: String(p.proposal_id || ""), detail: "repeat" });
    trust.addHistory("accepted", p.case_id, "same for " + targets.length + " more: " + targets.map((t) => t.case_id).join(", "));
    record("repeat_accepted", { case_id: p.case_id, targets: targets.map((t) => t.case_id) });
    detector.startCooldown(p.case_id, cooldownMs);
    backToIdle();
    try { if (typeof opts.onRepeat === "function") opts.onRepeat(targets, p); } catch { /* host problem, never ours */ }
    trust.pushNote({ kind: "info", text: "OK, checking the other " + targets.length + " one by one", case_id: p.case_id });
    return { repeat: targets };
  }

  async function run(operatorAnswer = null) {
    const p = proposal;
    if (!p) return null;
    const alt = s.altIndex >= 0 ? (p.alternatives || [])[s.altIndex] : null; // a chosen alternative: no ghost values for the original
    if (alt) closeSession();
    if (!session && !alt) {
      if (!keptEdits) {
        prior = {};
        for (const g of p.ghost_fields || []) {
          const el = findGhostElement(doc, g.field_id);
          if (el) prior[g.field_id] = { el, value: String(el.value ?? "") };
        }
      }
      startSession(p);
    }
    // Issue #59: a cleared / empty / invalid edit is never replaced by the original suggestion.
    const problems = session ? session.problems() : [];
    if (problems.length) {
      clearTtl();
      session.syncCues();
      record("approval_blocked", { case_id: p.case_id, fields: problems.map((x) => x.field_id) });
      set({ detailsOpen: true, proposal: display(p, session.values(), problems) });
      return { blocked: "invalid_edit", problems };
    }
    keptEdits = null;
    const editedFields = session ? session.editedFieldIds() : [];
    const values = session ? session.accept() : {};
    session = null;
    // A note Pip already understood (it changed the offer) is not applied a second time by the executor.
    if (s.operatorNote && !s.noteUnderstood) values.operator_note = s.operatorNote;
    submitted = values;
    const req = buildExecutionRequest(p, values);
    if (alt) applyAlternative(p, alt, req);
    if (operatorAnswer != null) req.operator_answer = String(operatorAnswer);
    trust.report(operatorAnswer != null ? "answered" : "accepted", p.case_id, { proposal_id: String(p.proposal_id || "") });
    trust.addHistory("accepted", p.case_id, "accepted: " + String(alt || p.what || p.pill_text || "").replace(/\s*⌥\S*\s*$/u, ""));
    clearTtl();
    detector.startCooldown(p.case_id, cooldownMs);
    const my = ++epoch;
    const started = now();
    set({ mode: MODES.RUNNING, detailsOpen: false, noteEditing: false, proposal: display(p, values),
      progress: { step: 0, total: 0, label: "Running " + p.case_id + "…" } });
    record("accepted", { case_id: p.case_id, edited_fields: editedFields });
    const { receipt, source } = await client.postExecute(req, { simulated: proposalSimulated });
    record("executed", { case_id: p.case_id, status: receipt.status, source });
    if (destroyed || my !== epoch) return { request: req, receipt, source, stale: true };
    return { request: req, ...applyReceipt(receipt, source, started) };
  }

  async function confirmSend(confirmed) {
    if (s.mode !== MODES.CONFIRM_SEND || !s.receipt) return { ignored: s.mode };
    // Run and Confirm can occupy the same spot. Ignore the second click of a double-click too.
    if (confirmed && now() - s.confirmArmedAt < confirmArmMs) return { blocked: "confirm_not_armed" };
    const caseId = String(s.receipt.case_id || (proposal && proposal.case_id) || "");
    const bodyEl = findGhostElement(doc, "reminder-draft");
    const body = bodyEl ? String(bodyEl.value ?? "") : null;
    const editedBody = body !== null && body !== submitted["reminder-draft"] ? body : null;
    // Issue #59: never send an explicitly emptied / whitespace-only draft.
    if (confirmed && editedBody !== null && fieldProblem("reminder-draft", editedBody, bodyEl)) {
      record("send_blocked", { case_id: caseId, reason: "empty_draft" });
      return { blocked: "empty_draft" };
    }
    const req = {
      run_id: String(s.receipt.run_id),
      confirmed: confirmed === true,
      edited_body: editedBody,
    };
    const my = ++epoch;
    const started = now();
    set({ mode: MODES.RUNNING, progress: { step: 0, total: 0, label: req.confirmed ? "Sending…" : "Keeping draft…" } });
    record(req.confirmed ? "confirm_send" : "keep_draft", { case_id: caseId });
    const { receipt, source } = await client.postConfirmSend(req, { simulated: proposalSimulated, caseId });
    if (destroyed || my !== epoch) return { request: req, receipt, source, stale: true };
    set({ sent: req.confirmed && receipt.status === "done" });
    return { request: req, ...applyReceipt(receipt, source, started) };
  }

  function canUndo(st = s) {
    return st.mode === MODES.DONE && Boolean(st.receipt && st.receipt.undo_token) && !st.sent;
  }
  async function undo() {
    if (!canUndo()) return { ignored: s.mode };
    const caseId = String(s.receipt.case_id || "");
    const req = { undo_token: String(s.receipt.undo_token) };
    const my = ++epoch;
    const started = now();
    clearNote();
    set({ mode: MODES.RUNNING, progress: { step: 0, total: 0, label: "Undoing…" } });
    record("undo", { case_id: caseId });
    trust.report("undone", caseId);
    trust.addHistory("undone", caseId, "undid: " + (s.receipt.receipt_text || "last action"));
    const { receipt, source } = await client.postUndo(req, { simulated: proposalSimulated, caseId });
    if (destroyed || my !== epoch) return { request: req, receipt, source, stale: true };
    return { request: req, ...applyReceipt(receipt, source, started) };
  }

  async function choose(index) {
    if (s.mode !== MODES.OFFER || !proposal) return { ignored: s.mode };
    const i = Number(index);
    if (!Number.isInteger(i) || i < -1 || i >= (proposal.alternatives || []).length) return { ignored: "no_such_choice" };
    if (notePending) await notePending;
    if (s.mode !== MODES.OFFER) return { ignored: s.mode };
    set({ altIndex: i });
    return run();
  }

  async function accept() {
    switch (s.mode) {
      case MODES.OFFER:
        if (notePending) await notePending; // the note may still be changing this offer
        if (s.mode !== MODES.OFFER || !proposal) return { ignored: s.mode };
        return proposal.kind === "repeat_offer" ? acceptRepeat() : run();
      case MODES.ASKING: return run((s.receipt && s.receipt.mid_run_question) ? "Vendor review" : null);
      case MODES.CONFIRM_SEND: return confirmSend(true);
      case MODES.DONE: backToIdle(); return { dismissed: true };
      default: return { ignored: s.mode };
    }
  }

  function waveOff() {
    switch (s.mode) {
      case MODES.OFFER:
      case MODES.ASKING: {
        const caseId = String(proposal && proposal.case_id || "");
        closeSession();
        if (s.mode === MODES.ASKING) trust.report("answered", caseId, { detail: "no" });
        else trust.report("waved_off", caseId, { proposal_id: String((proposal && proposal.proposal_id) || "") });
        trust.addHistory("waved_off", caseId, "waved off: " + String((proposal && (proposal.pill_text || proposal.what)) || "").replace(/\s*⌥\S*\s*$/u, ""));
        detector.waveOff(caseId);
        epoch++;
        noticeVersion++;
        record("waved_off", { case_id: caseId });
        set({ wavedOff: caseId && !s.wavedOff.includes(caseId) ? [...s.wavedOff, caseId] : s.wavedOff });
        transient(MODES.WAVED_OFF, "OK, won't ask for " + caseId + " again today");
        return true;
      }
      case MODES.CONFIRM_SEND: return confirmSend(false); // Esc = keep as draft, never send
      case MODES.DONE: backToIdle(); return true;
      default: return false;
    }
  }

  function setWatching(on) {
    detector.setWatching(on);
    epoch++;
    noticeVersion++;
    const wasOffer = s.mode === MODES.OFFER && proposal;
    if (wasOffer) detector.startCooldown(proposal.case_id, cooldownMs);
    set({ watching: detector.isWatching() });
    backToIdle();
    record("watching", { on: detector.isWatching() });
    return s.watching;
  }

  function startNote() {
    if (![MODES.OFFER, MODES.ASKING].includes(s.mode)) return false;
    if (s.noteEditing && trust.speechAvailable) { // second ⌥Space while typing: toggle the optional voice input
      if (s.listening) trust.stopListening(); else trust.startListening();
      return true;
    }
    if (s.mode === MODES.OFFER) openPreview();
    set({ detailsOpen: true, noteEditing: true });
    return true;
  }
  /** Typed (or spoken) note: sent as user_note with the next notice; the updated offer replaces the old one before anything runs. */
  function addNote(text) {
    if (![MODES.OFFER, MODES.ASKING].includes(s.mode)) return false;
    const t = String(text || "").trim().slice(0, 280);
    set({ operatorNote: t || null, noteEditing: false, listening: false, noteUnderstood: false });
    if (t && s.mode === MODES.OFFER && lastEvent && proposal) notePending = sendNote(t);
    return true;
  }
  async function sendNote(t) {
    const before = proposal;
    const event = { ...lastEvent, user_note: t, in_reply_to: String(before.proposal_id || ""), user_typing: false };
    record("note_sent", { case_id: before.case_id });
    let res;
    try {
      res = await client.postNotice(event);
    } finally {
      notePending = null;
    }
    const { proposal: p, source } = res;
    if (destroyed || s.mode !== MODES.OFFER || proposal !== before) return { stale: true };
    if (source === "error") return { failed: true }; // keep the offer; the note still travels with Run as operator_note
    if (p.decision === "stay_silent") {
      trust.addHistory("answered", before.case_id, "cancelled by note: " + t);
      trust.report("answered", before.case_id, { proposal_id: String(before.proposal_id || ""), detail: "no" });
      closeSession();
      epoch++;
      noticeVersion++;
      detector.startCooldown(before.case_id, cooldownMs);
      transient(MODES.WAVED_OFF, "OK, cancelled. Left " + before.case_id + " for you");
      return { cancelled: true };
    }
    if (p.decision !== "offer" || p.case_id !== before.case_id) return { ignored: true };
    closeSession(); // the old ghost values are gone; the new offer previews its own
    prior = {};
    proposal = p;
    proposalSimulated = source !== "backend";
    set({ proposal: display(p), detailsOpen: false, altIndex: -1, noteUnderstood: p.kind !== "question" });
    openPreview();
    return { proposal: p };
  }

  function dispatch(action) {
    switch (action) {
      case "accept": return accept();
      case "wave_off": return waveOff();
      case "dismiss": return closePreview();
      case "details": return setDetails(!s.detailsOpen);
      case "note": return startNote();
      default: return null; // "other": alternatives are not offered on the desk
    }
  }

  /** Returns the action a keydown triggered (null if it is not a Pip shortcut). Held keys never approve. */
  function handleKey(e) {
    const action = keyAction(s, e);
    if (!action) return null;
    e.preventDefault?.();
    e.stopPropagation?.();
    if (e.repeat && action === "accept") {
      record("key_repeat_ignored", { mode: s.mode });
      return action;
    }
    dispatch(action);
    return action;
  }

  const controller = {
    log,
    detector,
    client,
    getState: () => s,
    getMode: () => s.mode,
    getProposal: () => proposal,
    subscribe(fn) { subs.add(fn); return () => subs.delete(fn); },
    setWatching,
    toggleWatching: () => setWatching(!s.watching),
    open: openPreview,
    openDetails: () => setDetails(true),
    closeDetails: () => setDetails(false),
    toggleDetails: () => setDetails(!s.detailsOpen),
    dismiss: closePreview,
    accept,
    waveOff,
    confirmSend,
    undo,
    canUndo,
    other: () => null,
    startNote,
    addNote,
    choose,
    handleKey,
    pushNote: trust.pushNote, noteDone: trust.noteDone, undoNote: trust.undoNote, dismissNote: trust.dismissNote,
    togglePanel: trust.togglePanel, closePanel: trust.closePanel, refreshRoutines: trust.refreshRoutines, deleteRoutine: trust.deleteRoutine,
    confirmLearning: trust.confirmLearning, undoLearning: trust.undoLearning,
    startListening: trust.startListening, stopListening: trust.stopListening, speechAvailable: trust.speechAvailable,
    /** Host hook: show a brain proposal as if a notice had returned it (offer, question, repeat_offer, learned_note). */
    present(p) {
      if (trust.noteFromProposal(p)) return { note: "learned" };
      if (p.decision === "stay_silent") { trust.recordSilent(p); return { silent: p.reason_silent || "stay_silent" }; }
      if (!NEW_OFFER_MODES.includes(s.mode)) return { skipped: "busy" };
      clearNote();
      proposal = p;
      proposalSimulated = true;
      prior = {};
      lastEvent = null;
      detector.setOfferActive(p.case_id);
      set({ mode: MODES.OFFER, proposal: display(p), receipt: null, detailsOpen: false, noteEditing: false, operatorNote: null, sent: false, simulated: true, noteUnderstood: false });
      armTtl();
      return { proposal: p };
    },
    destroy() {
      destroyed = true;
      detector.destroy();
      clearTtl();
      clearNote();
      closeSession();
      for (const [t, fn, cap] of listeners) doc.removeEventListener(t, fn, cap);
      ui && ui.destroy();
      mounted.delete(doc);
    },
  };

  injectStyles(doc, opts.cssHref);
  const ui = opts.ui === false ? null : mountPip(controller, { doc, win, root: doc.body, listenKeys: false });
  mounted.set(doc, controller);
  if (opts.watching) setWatching(true);

  const listeners = [];
  const on = (type, fn, cap = true) => {
    doc.addEventListener(type, fn, cap);
    listeners.push([type, fn, cap]);
  };
  const within = (e, selector) => e.target && e.target.closest && e.target.closest(selector);

  on("click", (e) => {
    if (within(e, PIP_UI)) return;
    detector.noteActivity({ typing: false });
    if (within(e, sel.read)) {
      // Re-reading never interrupts a run or a pending Confirm & Send.
      cancelOffer("reply_reread", { keepRun: true });
      detector.onReplyRead();
    } else if (within(e, sel.queue + " button") || within(e, sel.reset)) {
      cancelOffer("case_switched");
      detector.onCaseChange();
    }
  });
  on("change", (e) => {
    if (within(e, sel.load)) {
      cancelOffer("case_pack_changed");
      detector.onCaseChange();
    }
  });
  on("pointerdown", (e) => { if (!within(e, PIP_UI)) detector.noteActivity({ typing: false }); });
  on("keydown", (e) => {
    if (within(e, PIP_UI) && String((e.target && e.target.tagName) || "").toUpperCase() === "INPUT") return; // note box
    if (handleKey(e)) return;
    if (isTypingKey(e)) {
      noticeVersion++;
      detector.noteActivity({ typing: true });
      // Typing in a ghost field is an inline edit; anywhere else it withdraws a quiet offer.
      if (s.mode === MODES.OFFER && !s.detailsOpen) cancelOffer("user_typing");
    }
  });
  // Issue #73: this document listener runs in the CAPTURE phase, i.e. before the field's own handler. The session
  // is told about the edit first, so the card and the inline cue already show the pending value on the first
  // input event (typing, paste, clear). The no-submit guard stays in run() (#65).
  const liveEdit = (e) => {
    if (within(e, PIP_UI)) return false;
    if (session && session.isOpen) session.noteInput(e.target);
    if (s.mode === MODES.OFFER && s.detailsOpen && session) {
      refreshPreview();
      return true;
    }
    return false;
  };
  on("input", (e) => {
    if (within(e, PIP_UI)) return;
    noticeVersion++;
    detector.noteActivity({ typing: true });
    if (s.mode === MODES.OFFER) {
      if (!liveEdit(e)) cancelOffer("user_typing");
    }
  });
  on("change", (e) => { if (!within(e, sel.load)) liveEdit(e); });

  return controller;
}
