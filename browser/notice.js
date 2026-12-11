/**
 * Browser-only Notice detector (Marble Invoice Desk).
 *
 * Pure guard logic + a small, clock-injectable state machine. No DOM access here,
 * so it is shared by the in-tab controller (pip-browser.js) and the unit tests.
 *
 * Fires ONE NoticeEvent per "reply read" moment, and only when all hold:
 *   watching ON · reply visible · idle >= 600 ms · user NOT typing ·
 *   case not waved off · case not in cooldown · no offer already open.
 */
export const MIN_IDLE_MS = 600;
export const TYPING_HOLD_MS = 1000; // a keystroke counts as "typing" for this long
export const DEFAULT_COOLDOWN_MS = 30000; // quiet period after an offer fades / is cancelled

export function shouldSendNotice({
  watching,
  replyVisible,
  idleMs,
  userTyping,
  caseId,
  wavedOffCases = [],
  cooldownUntil = {},
  nowMs = 0,
  offerActive = false,
}) {
  if (!watching) return { allow: false, reason: "watching_off" };
  if (userTyping) return { allow: false, reason: "user_typing" };
  if (!replyVisible) return { allow: false, reason: "reply_not_visible" };
  if (idleMs < MIN_IDLE_MS) return { allow: false, reason: "idle_below_threshold" };
  if (caseId && wavedOffCases.includes(caseId)) {
    return { allow: false, reason: "case_waved_off" };
  }
  if (caseId && (cooldownUntil[caseId] ?? 0) > nowMs) {
    return { allow: false, reason: "case_cooldown" };
  }
  if (offerActive) return { allow: false, reason: "offer_active" };
  return { allow: true, reason: null };
}

/** Builds a contracts/schemas.json#/$defs/NoticeEvent payload (surface is always "browser"). */
export function buildNoticeEvent({
  sessionId,
  caseId,
  caseTitle,
  visibleText,
  replyVisible,
  idleMs,
  userTyping,
  wavedOffCases = [],
}) {
  return {
    session_id: sessionId,
    surface: "browser",
    workflow_hint: "invoice-follow-up",
    case_id: caseId,
    case_title: caseTitle || caseId,
    visible_text: visibleText || "",
    reply_visible: Boolean(replyVisible),
    idle_ms: Math.max(0, Math.round(Number(idleMs || 0))),
    user_typing: Boolean(userTyping),
    waved_off_cases: Array.from(wavedOffCases),
  };
}

/**
 * Stateful detector. All time/scheduling is injected so tests are deterministic.
 *
 * @param {object} o
 * @param {() => {caseId:string, caseTitle?:string, visibleText?:string, replyVisible:boolean}} o.getSnapshot
 * @param {(event:object) => Promise<any>|any} o.send  called with a NoticeEvent when the guard allows
 * @param {(reason:string, caseId:string) => void} [o.onSuppressed]
 */
export function createNoticeDetector({
  sessionId = "pip-browser",
  getSnapshot,
  send,
  onSuppressed = () => {},
  now = () => Date.now(),
  setTimer = (fn, ms) => setTimeout(fn, ms),
  clearTimer = (id) => clearTimeout(id),
  idleMs = MIN_IDLE_MS,
  typingHoldMs = TYPING_HOLD_MS,
  cooldownMs = DEFAULT_COOLDOWN_MS,
  watching = false,
} = {}) {
  let isWatching = Boolean(watching);
  let timer = null;
  let armedCase = null;
  let lastActivityAt = now();
  let lastTypingAt = -Infinity;
  let offerCase = null;
  const wavedOff = new Set();
  const cooldownUntil = {};

  const cancelTimer = () => {
    if (timer !== null) clearTimer(timer);
    timer = null;
  };
  const arm = () => {
    cancelTimer();
    timer = setTimer(() => {
      timer = null;
      void fire();
    }, idleMs);
  };
  const isTyping = () => now() - lastTypingAt < typingHoldMs;

  async function fire() {
    const snap = getSnapshot();
    const caseId = snap?.caseId || "";
    if (armedCase && caseId !== armedCase) {
      onSuppressed("case_changed", caseId);
      return { sent: false, reason: "case_changed" };
    }
    const t = now();
    const idle = t - lastActivityAt;
    const verdict = shouldSendNotice({
      watching: isWatching,
      replyVisible: Boolean(snap?.replyVisible),
      idleMs: idle,
      userTyping: isTyping(),
      caseId,
      wavedOffCases: [...wavedOff],
      cooldownUntil,
      nowMs: t,
      offerActive: offerCase !== null,
    });
    if (!verdict.allow) {
      onSuppressed(verdict.reason, caseId);
      return { sent: false, reason: verdict.reason };
    }
    const event = buildNoticeEvent({
      sessionId,
      caseId,
      caseTitle: snap.caseTitle,
      visibleText: snap.visibleText,
      replyVisible: snap.replyVisible,
      idleMs: idle,
      userTyping: false,
      wavedOffCases: [...wavedOff],
    });
    try {
      const result = await send(event);
      return { sent: true, event, result };
    } catch (err) {
      onSuppressed("send_failed", caseId);
      return { sent: false, reason: "send_failed", error: err };
    }
  }

  return {
    setWatching(on) {
      isWatching = Boolean(on);
      if (!isWatching) cancelTimer();
    },
    isWatching: () => isWatching,
    /** The user opened/read the latest reply: start the idle window. */
    onReplyRead() {
      lastActivityAt = now();
      armedCase = getSnapshot()?.caseId || null;
      if (isWatching) arm();
      else onSuppressed("watching_off", armedCase || "");
    },
    /** Any user activity. Typing cancels the pending notice; other activity restarts the idle window. */
    noteActivity({ typing = false } = {}) {
      lastActivityAt = now();
      if (typing) {
        lastTypingAt = lastActivityAt;
        if (timer !== null) {
          cancelTimer();
          onSuppressed("user_typing", armedCase || "");
        }
      } else if (timer !== null) {
        arm();
      }
    },
    isTyping,
    /** User switched to another invoice: drop the pending notice. */
    onCaseChange() {
      cancelTimer();
      armedCase = null;
    },
    /** An offer for caseId is on screen (null = none). Prevents duplicate notices. */
    setOfferActive(caseId) {
      offerCase = caseId || null;
    },
    /** Wave-off: never notice this invoice again this session. */
    waveOff(caseId) {
      if (caseId) wavedOff.add(caseId);
      cancelTimer();
    },
    /** Offer faded / cancelled / accepted: stay quiet for this invoice for cooldownMs. */
    startCooldown(caseId, ms = cooldownMs) {
      if (caseId) cooldownUntil[caseId] = now() + ms;
    },
    wavedOffCases: () => [...wavedOff],
    cooldownUntil: () => ({ ...cooldownUntil }),
    /** Evaluate the guard right now without scheduling (used by tests / the controller). */
    evaluate: fire,
    destroy: cancelTimer,
  };
}
