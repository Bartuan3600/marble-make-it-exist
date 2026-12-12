import { mockNotice } from "../../browser/api-client.js";
import { shouldSendNotice } from "../../browser/notice.js";
import { validateDef } from "../../desktop/contract-validate.mjs";
import schemas from "../../contracts/schemas.json" with { type: "json" };
import { FIXTURES, MAX_REPLY } from "./config.js";

const fields = new Set(["session_id", "surface", "workflow_hint", "case_id", "case_title",
  "visible_text", "reply_visible", "idle_ms", "user_typing", "waved_off_cases"]);

export function validNotice(event, submitted = null) {
  return validateDef(schemas, "NoticeEvent", event).length === 0 &&
    event.surface === "browser" && event.workflow_hint === "invoice-follow-up" &&
    Array.isArray(event.waved_off_cases) &&
    shouldSendNotice({ watching: true, replyVisible: event.reply_visible, idleMs: event.idle_ms,
      userTyping: event.user_typing, caseId: event.case_id, wavedOffCases: event.waved_off_cases }).allow &&
    FIXTURES.some(f => f.id === event.case_id && f.name === event.case_title &&
      (submitted === null ? event.visible_text === f.reply :
        submitted.caseId === f.id && submitted.text === event.visible_text &&
        typeof submitted.text === "string" && submitted.text.length <= MAX_REPLY && submitted.text.trim().length > 0)) &&
    event.waved_off_cases.every(id => FIXTURES.some(f => f.id === id)) &&
    Object.keys(event).every(k => fields.has(k));
}

// An eligibility veto only. The shared engine chooses the action, extracts the
// payment date and computes the workday. It can pick the first of several dates.
function clearEvidence(text, quote) {
  // Match cards.latest_reply for local vetoes. Recall owns invoice binding.
  const history = /^[ \t]*(?:>|on [^\n]{1,250} wrote:|--+[ \t]*(?:original|forwarded) message)/im.exec(text);
  if (history) {
    if (history[0].endsWith(">") && text.slice(history.index).split("\n").some(
      line => line.trim() && !line.trimStart().startsWith(">"))) return false;
    text = text.slice(0, history.index).trimEnd();
    if (!text.includes(quote)) return false;
  }
  if (!/\b(pay(?:ing|ment|ments)?|wire|transfer|remit(?:tance)?|settle|funds)\b/i.test(quote)) return false;
  if (/\b(cleared|went\s+through|settled|received|already|yesterday|copy|re-?send)\b/i.test(text)) return false;
  // The quoted promise can omit a completed payment or a request for the invoice.
  if (/\b(?:payment|transfer|wire)\s+(?:(?:was|is|has\s+been)\s+)?completed?\b/i.test(text)) return false;
  if (/\bcompleted\s+(?:(?:the|our|your|this|that|a)\s+)?(?:payment|transfer|wire)\b/i.test(text)) return false;
  if (/\b(?:send|email|forward)\s+(?:(?:us|me)\s+)?(?:the|this|that|our|an)\s+invoice\b/i.test(text)) return false;
  if (/\?|\b(or|either|instead|whether|maybe|might|perhaps|hopefully|unless|if|could|cannot|possibly|pending|unsure|unconfirmed|never|won['’]t|can['’]t|may (?:be|pay|settle|send|transfer))\b/i.test(text)) return false;
  // An unpaid status in a preceding sentence does not negate a separate
  // commitment. Never remove a negation from the engine's evidence itself.
  const start = text.indexOf(quote);
  let before = text.slice(0, start);
  if (/[.!]\s*$/.test(before) && /(?:\bwill|['’]ll)\s+(pay|wire|transfer|remit|settle)\b/i.test(quote)) {
    before = before.replace(/\b(?:have\s+not|haven['’]t)\s+(?:yet\s+)?paid\b/gi, "");
  }
  if (/\b(not|paid)\b/i.test(before + text.slice(start))) return false;
  const mentions = text.match(/\b(?:today|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d{4}-\d\d-\d\d|\d{1,2}(?:st|nd|rd|th)?)\b/gi) || [];
  // A weekday followed immediately by its calendar date is one reference.
  return mentions.length <= 1 || (mentions.length === 2 &&
    /\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday),?\s+\d/i.test(text));
}

// URLs are built at packaging time. Nothing supplied by the tab can choose a destination.
export async function recall(event, fetchImpl = fetch, origin = PIP_API_ORIGIN, stillCurrent = () => true, submitted = null) {
  if (!validNotice(event, submitted)) return null;
  const fallback = source => submitted ? { unavailable: true } : { proposal: mockNotice(event), source };
  const signal = AbortSignal.timeout(2200);
  const request = async (path, opts) => {
    const response = await fetchImpl(origin + "/api/v1/" + path, {
      ...opts, signal, credentials: "omit", redirect: "error", cache: "no-store", referrerPolicy: "no-referrer"
    });
    if (!response.ok) throw new Error("Unavailable");
    return response.json();
  };
  let proposal;
  try {
    const health = await request("health");
    if (!stillCurrent()) return null;
    if (health.status !== "ok" || health.mock_mode !== true || health.langfuse_enabled !== false) {
      return fallback("Local fallback");
    }
    proposal = await request("notice", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(event)
    });
  } catch {
    return fallback("Offline mock");
  }
  if (!stillCurrent() || validateDef(schemas, "Proposal", proposal).length || proposal.case_id !== event.case_id ||
      proposal.workflow_id !== event.workflow_hint || proposal.decision !== "offer" ||
      (proposal.kind !== undefined && proposal.kind !== "offer") ||
      !proposal.evidence_quote || !event.visible_text.includes(proposal.evidence_quote)) return null;
  if (submitted && (proposal.kind !== "offer" || !clearEvidence(event.visible_text, proposal.evidence_quote))) return null;
  return { proposal, source: "Local mock API" };
}
