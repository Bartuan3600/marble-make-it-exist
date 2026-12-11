import { FIXTURES } from "../src/config.js";

export const PORT = "pip-practice-v1";
export const actions = ["openDetails", "toggleDetails", "accept", "waveOff"];
const keys = (value, names) => value && typeof value === "object" &&
  Object.keys(value).length === names.length && names.every(k => Object.hasOwn(value, k));
const rev = n => Number.isSafeInteger(n) && n > 0;
const session = id => typeof id === "string" && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id);
const known = id => FIXTURES.some(f => f.id === id);

export function validView(v) {
  if (!v || !session(v.session) || !rev(v.revision)) return false;
  const base = ["session", "revision", "mode"];
  if (v.mode === "idle") return keys(v, base);
  return keys(v, [...base, "caseId", "field", "date", "valid", "source"]) &&
    known(v.caseId) && ["offer", "review", "done", "waved_off", "error"].includes(v.mode) &&
    ["reminder-draft", "followup-date"].includes(v.field) && typeof v.valid === "boolean" &&
    typeof v.date === "string" && (v.date === "" || (v.field === "followup-date" && /^\d{4}-\d\d-\d\d$/.test(v.date))) &&
    ["Local mock API", "Local fallback", "Offline mock"].includes(v.source);
}

export function validAction(a) {
  return keys(a, ["session", "revision", "caseId", "action"]) && session(a.session) && rev(a.revision) &&
    known(a.caseId) && actions.includes(a.action);
}

export function present(v) {
  const followup = v.field === "followup-date";
  const label = followup ? "Follow-up" : "Draft";
  const detailsOpen = v.mode === "review";
  const value = !v.valid ? "Check the field in Chrome" : followup ? v.date : "Review text in Chrome";
  const saved = followup ? "Follow-up on " + v.date : "Draft saved · No email sent";
  return {
    revision: v.revision, binding: v.session + "/" + v.caseId,
    state: {
      mode: detailsOpen ? "offer" : v.mode, watching: true, simulated: true, detailsOpen, altIndex: -1,
      canApprove: detailsOpen && v.valid, apiSource: v.source,
      proposal: {
        case_id: v.caseId, pill_text: v.caseId + " · " + label + " in Chrome",
        what: label + " · " + v.caseId, ghost_fields: [{ field_id: v.field, label, value }],
        evidence_quote: FIXTURES.find(f => f.id === v.caseId).reply,
        why: "From the open practice reply", source_summary: "Chrome · " + v.source,
        requires_send_confirmation: !followup, alternatives: []
      },
      receipt: v.mode === "done" ? { case_id: v.caseId, receipt_text: saved } : null,
      note: v.mode === "waved_off" ? v.caseId + " muted in Chrome" :
        v.mode === "error" ? "Check the save in Chrome" : null
    }
  };
}
