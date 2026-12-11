import { mockNotice } from "../../browser/api-client.js";
import { shouldSendNotice } from "../../browser/notice.js";
import { validateDef } from "../../desktop/contract-validate.mjs";
import schemas from "../../contracts/schemas.json" with { type: "json" };
import { FIXTURES } from "./config.js";

export function validNotice(event) {
  return validateDef(schemas, "NoticeEvent", event).length === 0 &&
    event.surface === "browser" && event.workflow_hint === "invoice-follow-up" &&
    Array.isArray(event.waved_off_cases) &&
    shouldSendNotice({ watching: true, replyVisible: event.reply_visible, idleMs: event.idle_ms,
      userTyping: event.user_typing, caseId: event.case_id, wavedOffCases: event.waved_off_cases }).allow &&
    FIXTURES.some(f => f.id === event.case_id && f.reply === event.visible_text && f.name === event.case_title) &&
    event.waved_off_cases.every(id => FIXTURES.some(f => f.id === id)) &&
    Object.keys(event).every(k => Object.hasOwn(schemas.$defs.NoticeEvent.properties, k) && k !== "screenshot_b64");
}

// URLs are built at packaging time. Nothing supplied by the tab can choose a destination.
export async function recall(event, fetchImpl = fetch, origin = PIP_API_ORIGIN, stillCurrent = () => true) {
  if (!validNotice(event)) return null;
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
      return { proposal: mockNotice(event), source: "Local fallback" };
    }
    proposal = await request("notice", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(event)
    });
  } catch {
    return { proposal: mockNotice(event), source: "Offline mock" };
  }
  if (validateDef(schemas, "Proposal", proposal).length || proposal.case_id !== event.case_id ||
      proposal.workflow_id !== event.workflow_hint || proposal.decision !== "offer" ||
      !proposal.evidence_quote || !event.visible_text.includes(proposal.evidence_quote)) return null;
  return { proposal, source: "Local mock API" };
}
