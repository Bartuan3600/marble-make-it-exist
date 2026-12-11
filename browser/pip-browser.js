/**
 * In-tab controller for browser-only Pip (Marble Invoice Desk).
 *
 *   <script type="module">
 *     import { mountPipBrowser } from "/browser/pip-browser.js";
 *     mountPipBrowser();            // watching starts OFF; toggle it in the small pill
 *   <\/script>
 *
 * Flow: Notice (reply read + >=600 ms idle) -> POST /api/v1/notice -> quiet pill (state "offered")
 *       -> user opens it (⌥↑ / click) -> muted ghost values in the real fields (state "open")
 *       -> Accept (Tab / Enter) => POST /api/v1/execute with inline edits, or
 *          Dismiss (Esc) => ghost removed, pill stays, or Wave-off (⌥← / Esc on the pill) => silent for that invoice.
 */
import { createNoticeDetector, DEFAULT_COOLDOWN_MS } from "./notice.js";
import { createGhostSession, GHOST_CSS } from "./ghost-overlay.js";
import { createPipClient, buildExecutionRequest } from "./api-client.js";

export const DEFAULT_SELECTORS = {
  read: "#read", // "Read latest reply" button
  heading: "#heading", // "<Name> / <INV-id>"
  reply: "#msg", // reply blockquote (hidden until read)
  queue: "#queue", // case buttons
};
const OFFER_TTL_MS = 15000; // an ignored pill fades harmlessly

/** Pure keyboard mapping so it can be unit tested. */
export function keyAction(state, e) {
  const tag = String((e.target && e.target.tagName) || "").toUpperCase();
  const alt = Boolean(e.altKey);
  const k = e.key;
  if (state === "offered") {
    if (alt && k === "ArrowUp") return "open";
    if (k === "Escape" || (alt && k === "ArrowLeft")) return "waveoff";
  } else if (state === "open") {
    if ((k === "Enter" || k === " ") && (tag === "BUTTON" || tag === "SUMMARY" || tag === "A")) return null;
    if (k === "Tab" && !e.shiftKey && !alt) return "accept";
    if (k === "Enter" && (e.metaKey || e.ctrlKey || tag !== "TEXTAREA")) return "accept";
    if (k === "Escape") return "dismiss";
    if (alt && k === "ArrowLeft") return "waveoff";
  }
  return null;
}

/** Is this keydown the user typing text (not a Pip shortcut / navigation)? */
export function isTypingKey(e) {
  const tag = String((e.target && e.target.tagName) || "").toUpperCase();
  const editable = tag === "INPUT" || tag === "TEXTAREA" || Boolean(e.target && e.target.isContentEditable);
  if (!editable || e.ctrlKey || e.metaKey || e.altKey) return false;
  return e.key === "Backspace" || e.key === "Delete" || e.key === "Enter" || (typeof e.key === "string" && e.key.length === 1);
}

/** Minimal DOM view: a watch toggle, a quiet pill, and a preview card. Text only (no innerHTML). */
export function createView(doc, handlers) {
  const el = (tag, cls, text) => {
    const n = doc.createElement(tag);
    if (cls) n.className = cls;
    if (text !== undefined) n.textContent = text;
    return n;
  };
  const root = el("div", "pip-root");
  root.id = "pip-browser-root";
  root.setAttribute("role", "status");
  root.setAttribute("aria-live", "polite");
  const watch = el("button", "pip-watch", "Pip watching: OFF");
  watch.id = "pip-watch";
  const pill = el("button", "pip-pill");
  pill.id = "pip-pill";
  pill.hidden = true;
  const card = el("div", "pip-card");
  card.id = "pip-card";
  card.hidden = true;
  const cardWhat = el("div", "pip-what");
  const cardWhy = el("div", "pip-why");
  const cardQuote = el("blockquote", "pip-quote");
  const cardStatus = el("div", "pip-status");
  const actions = el("div", "pip-actions");
  const bAccept = el("button", "pip-accept", "Accept (Tab)");
  const bDismiss = el("button", "pip-dismiss", "Dismiss (Esc)");
  const bWave = el("button", "pip-waveoff", "Wave off (⌥←)");
  bAccept.id = "pip-accept";
  bDismiss.id = "pip-dismiss";
  bWave.id = "pip-waveoff";
  actions.append(bAccept, bDismiss, bWave);
  card.append(cardWhat, cardWhy, cardQuote, cardStatus, actions);
  root.append(watch, pill, card);
  const style = el("style");
  style.id = "pip-browser-style";
  style.textContent =
    GHOST_CSS +
    ".pip-root{position:fixed;left:50%;bottom:16px;transform:translateX(-50%);z-index:2147483000;display:flex;flex-direction:column;" +
    "align-items:center;gap:8px;font:14px/1.4 system-ui;color:#192f31}" +
    ".pip-root button{font:600 13px system-ui;border-radius:8px;border:1px solid #486057;padding:6px 12px;background:#eef5e5;cursor:pointer}" +
    ".pip-pill{background:#233e34 !important;color:#fff;border-radius:99px !important}" +
    ".pip-card{width:min(420px,92vw);background:#fff;border:1px solid #c0c9bd;border-radius:12px;padding:12px 14px;box-shadow:0 8px 24px #1a2e2a33}" +
    ".pip-quote{margin:8px 0;padding:4px 10px;border-left:3px solid #bfd383;color:#34494a;font-style:italic}" +
    ".pip-actions{display:flex;gap:6px;flex-wrap:wrap;margin-top:8px}.pip-status{font-weight:650;color:#3b5f3b}";
  (doc.head || doc.body).append(style);
  doc.body.append(root);

  watch.addEventListener("click", () => handlers.onToggleWatching());
  pill.addEventListener("click", () => handlers.onOpen());
  bAccept.addEventListener("click", () => handlers.onAccept());
  bDismiss.addEventListener("click", () => handlers.onDismiss());
  bWave.addEventListener("click", () => handlers.onWaveOff());

  return {
    root,
    setWatching(on) {
      watch.textContent = "Pip watching: " + (on ? "ON" : "OFF");
      watch.setAttribute("aria-pressed", String(Boolean(on)));
    },
    showOffer(p) {
      pill.textContent = p.pill_text || "Pip has an idea";
      pill.hidden = false;
      card.hidden = true;
      cardStatus.textContent = "";
    },
    showPreview(p) {
      pill.hidden = true;
      card.hidden = false;
      cardWhat.textContent = p.what || p.pill_text || "";
      cardWhy.textContent = p.why || "";
      cardQuote.textContent = p.evidence_quote ? "“" + p.evidence_quote + "”" : "";
      cardQuote.hidden = !p.evidence_quote;
      actions.hidden = false;
      cardStatus.textContent = "Ghost values shown in the form. Edit them inline, then accept.";
    },
    showReceipt(text) {
      pill.hidden = true;
      card.hidden = false;
      actions.hidden = true;
      cardStatus.textContent = text;
    },
    hideOffer() {
      pill.hidden = true;
      card.hidden = true;
      cardStatus.textContent = "";
    },
    destroy() {
      root.remove();
      style.remove();
    },
  };
}

export function mountPipBrowser(opts = {}) {
  const win = opts.win || (typeof window !== "undefined" ? window : {});
  const doc = opts.doc || win.document;
  const sel = { ...DEFAULT_SELECTORS, ...(opts.selectors || {}) };
  const now = opts.now || (() => Date.now());
  const setTimer = opts.setTimer || ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = opts.clearTimer || ((id) => clearTimeout(id));
  const mockMode = opts.mockMode !== undefined ? opts.mockMode : win.PIP_MOCK_MODE !== false; // MOCK_MODE=true default
  const client = opts.client || createPipClient({ baseUrl: opts.baseUrl || win.PIP_API_URL, fetchImpl: opts.fetchImpl, mockMode });
  const offerTtlMs = opts.offerTtlMs ?? OFFER_TTL_MS;
  const cooldownMs = opts.cooldownMs ?? DEFAULT_COOLDOWN_MS;

  let state = "idle"; // idle | offered | open | executing | done
  let proposal = null;
  let session = null;
  let ttlTimer = null;
  let destroyed = false;
  let noticeVersion = 0;
  const log = [];
  const record = (kind, detail = {}) => log.push({ kind, ...detail });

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

  const view = opts.view || createView(doc, {
    onToggleWatching: () => controller.setWatching(!detector.isWatching()),
    onOpen: () => controller.open(),
    onAccept: () => controller.accept(),
    onDismiss: () => controller.dismiss(),
    onWaveOff: () => controller.waveOff(),
  });

  function clearTtl() {
    if (ttlTimer !== null) clearTimer(ttlTimer);
    ttlTimer = null;
  }
  function resetOffer() {
    clearTtl();
    session = null;
    proposal = null;
    state = "idle";
    detector.setOfferActive(null);
    view.hideOffer();
  }
  /** Offer withdrawn without the user rejecting it (typing, case switch, fade): quiet cooldown for that invoice. */
  function cancelOffer(reason) {
    // Invalidate pending replies even if the same invoice is reopened before they arrive.
    noticeVersion++;
    if (state === "executing" || state === "done") {
      resetOffer();
      return;
    }
    if (state !== "offered" && state !== "open") return;
    const caseId = proposal.case_id;
    if (session && session.isOpen) session.dismiss();
    record("offer_cancelled", { reason, case_id: caseId });
    detector.startCooldown(caseId, cooldownMs);
    resetOffer();
  }

  async function sendNotice(event) {
    const version = ++noticeVersion;
    record("notice_sent", { case_id: event.case_id, idle_ms: event.idle_ms });
    const { proposal: p, source, error } = await client.postNotice(event);
    record("proposal", { case_id: event.case_id, decision: p.decision, source, error });
    if (destroyed || p.decision !== "offer" || !Array.isArray(p.ghost_fields) || p.ghost_fields.length === 0) {
      if (p.decision !== "offer") record("stay_silent", { case_id: event.case_id, reason: p.reason_silent });
      return p;
    }
    // Re-check the world after the round trip: never pop up late over typing or another invoice.
    const current = snapshot();
    if (version !== noticeVersion || !detector.isWatching() || detector.isTyping() ||
        !current.replyVisible || current.visibleText !== event.visible_text ||
        current.caseId !== event.case_id || p.case_id !== event.case_id) {
      record("stay_silent", { case_id: event.case_id, reason: "stale_after_response" });
      return p;
    }
    proposal = p;
    state = "offered";
    detector.setOfferActive(p.case_id);
    view.showOffer(p);
    clearTtl();
    ttlTimer = setTimer(() => {
      ttlTimer = null;
      if (state === "offered") cancelOffer("offer_faded");
    }, offerTtlMs);
    record("offer_shown", { case_id: p.case_id });
    return p;
  }

  const detector = createNoticeDetector({
    sessionId: opts.sessionId || "pip-browser-" + now().toString(36),
    getSnapshot: snapshot,
    send: sendNotice,
    onSuppressed: (reason, caseId) => record("suppressed", { reason, case_id: caseId }),
    now,
    setTimer,
    clearTimer,
    cooldownMs,
    idleMs: opts.idleMs,
    watching: Boolean(opts.watching),
  });
  view.setWatching(detector.isWatching());

  const controller = {
    log,
    detector,
    getState: () => state,
    getProposal: () => proposal,
    setWatching(on) {
      detector.setWatching(on);
      view.setWatching(detector.isWatching());
      if (!on) cancelOffer("watching_off");
    },
    /** Open the pill: ghost values appear in the real fields. */
    open() {
      if (state !== "offered") return false;
      clearTtl();
      session = createGhostSession(doc, proposal);
      session.open();
      state = "open";
      view.showPreview(proposal);
      record("opened", { case_id: proposal.case_id, fields: session.shownFieldIds() });
      return true;
    },
    /** Accept: commit ghost + inline edits and POST /api/v1/execute. */
    async accept() {
      if (state !== "open") return null;
      const p = proposal;
      const edited = session.editedFieldIds();
      const values = session.accept();
      state = "executing";
      const req = buildExecutionRequest(p, values);
      record("accepted", { case_id: p.case_id, edited_fields: edited });
      const { receipt, source } = await client.postExecute(req);
      record("executed", { case_id: p.case_id, status: receipt.status, source });
      // The request may have completed after the user hid Pip or left this invoice.
      if (destroyed || proposal !== p || !detector.isWatching() || snapshot().caseId !== p.case_id) {
        return { request: req, receipt, source };
      }
      state = "done";
      detector.startCooldown(p.case_id, cooldownMs);
      detector.setOfferActive(null);
      view.showReceipt(
        (receipt.receipt_text || receipt.status) + (source === "mock-fallback" ? " [offline mock]" : "") +
          (receipt.confirm_send_prompt ? " - " + receipt.confirm_send_prompt : ""),
      );
      return { request: req, receipt, source };
    },
    /** Dismiss: remove the ghost values again; the pill stays so the user can reopen or wave off. */
    dismiss() {
      if (state !== "open") return false;
      session.dismiss();
      session = null;
      state = "offered";
      view.showOffer(proposal);
      record("dismissed", { case_id: proposal.case_id });
      return true;
    },
    /** Wave-off: remove everything and never notice this invoice again this session. */
    waveOff() {
      if (state !== "offered" && state !== "open") return false;
      const caseId = proposal.case_id;
      if (session && session.isOpen) session.dismiss();
      detector.waveOff(caseId);
      record("waved_off", { case_id: caseId });
      resetOffer();
      return true;
    },
    destroy() {
      destroyed = true;
      detector.destroy();
      clearTtl();
      for (const [t, fn, cap] of listeners) doc.removeEventListener(t, fn, cap);
      view.destroy?.();
    },
  };

  const listeners = [];
  const on = (type, fn, cap = true) => {
    doc.addEventListener(type, fn, cap);
    listeners.push([type, fn, cap]);
  };
  const within = (e, selector) => e.target && e.target.closest && e.target.closest(selector);

  on("click", (e) => {
    if (within(e, "#pip-browser-root")) return;
    detector.noteActivity({ typing: false });
    if (within(e, sel.read)) {
      cancelOffer("reply_reread");
      detector.onReplyRead();
    } else if (within(e, sel.queue + " button")) {
      cancelOffer("case_switched");
      detector.onCaseChange();
    }
  });
  on("pointerdown", () => detector.noteActivity({ typing: false }));
  on("keydown", (e) => {
    const action = keyAction(state, e);
    if (action) {
      e.preventDefault?.();
      e.stopPropagation?.();
      controller[action === "waveoff" ? "waveOff" : action]();
      return;
    }
    if (isTypingKey(e)) {
      noticeVersion++;
      detector.noteActivity({ typing: true });
      // Typing in a ghost field is an inline edit (handled by the ghost session); anywhere else it withdraws a quiet offer.
      if (state === "offered") cancelOffer("user_typing");
    }
  });
  on("input", (e) => {
    noticeVersion++;
    detector.noteActivity({ typing: true });
    if (state === "offered" && !(e.target && e.target.dataset && e.target.dataset.pipGhost)) cancelOffer("user_typing");
  });

  return controller;
}
