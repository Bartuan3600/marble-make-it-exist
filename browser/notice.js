/**
 * Pure Notice guard logic for browser-only mode (shared by extension & tests).
 */
export const MIN_IDLE_MS = 600;

export function shouldSendNotice({
  watching,
  replyVisible,
  idleMs,
  userTyping,
  caseId,
  wavedOffCases = [],
}) {
  if (!watching) return { allow: false, reason: "watching_off" };
  if (userTyping) return { allow: false, reason: "user_typing" };
  if (!replyVisible) return { allow: false, reason: "reply_not_visible" };
  if (idleMs < MIN_IDLE_MS) return { allow: false, reason: "idle_below_threshold" };
  if (caseId && wavedOffCases.includes(caseId)) {
    return { allow: false, reason: "case_waved_off" };
  }
  return { allow: true, reason: null };
}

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
    idle_ms: Number(idleMs || 0),
    user_typing: Boolean(userTyping),
    waved_off_cases: Array.from(wavedOffCases),
  };
}
