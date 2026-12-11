/**
 * Pip API client for browser-only mode (contracts/openapi.yaml).
 *   POST /api/v1/notice  -> Proposal
 *   POST /api/v1/execute -> ExecutionReceipt
 *
 * MOCK_MODE (default true): if notice fails, times out or returns an invalid Proposal,
 * we fall back to a deterministic, clearly labelled local mock
 * (source: "mock-fallback") so the demo and the tests always work offline.
 * With mockMode:false a failure degrades to stay_silent / a "failed" receipt instead.
 *
 * Actions (execute / confirm-send / undo) follow the source of the proposal they act on:
 *   - proposal came from the local mock  -> the action is simulated locally (labelled, never hits the network)
 *   - proposal came from the backend     -> the action is POSTed with a long timeout (slow live runs may
 *     finish). Any failure after submitting it (timeout, HTTP error, bad JSON) is reported as "failed" with
 *     an "outcome unknown" text. It is NEVER replayed locally and never reported as a made-up success.
 */
import { MIN_IDLE_MS } from "./notice.js";

export const DEFAULT_BASE_URL = "http://127.0.0.1:8000";
const DAY_RE = /\b(monday|tuesday|wednesday|thursday|friday|\d{1,2}\s+\w+)\b/i; // same heuristic as backend/recall
const MOCK_FOLLOWUP_DATE = "2026-12-14";

export function silentProposal(event, reason) {
  return {
    decision: "stay_silent",
    reason_silent: reason,
    workflow_id: (event && event.workflow_hint) || "unknown",
    case_id: (event && event.case_id) || "",
    action_type: "none",
    pill_text: "",
    ghost_fields: [],
  };
}

/** Deterministic local stand-in for POST /api/v1/notice (labelled via source "mock-fallback"). */
export function mockNotice(event) {
  if (event.user_typing) return silentProposal(event, "user_typing");
  if ((event.idle_ms ?? 0) < MIN_IDLE_MS) return silentProposal(event, "idle_below_threshold");
  if ((event.waved_off_cases || []).includes(event.case_id)) return silentProposal(event, "case_waved_off");
  if (event.workflow_hint !== "invoice-follow-up") return silentProposal(event, "unsupported_workflow");
  if (!event.reply_visible) return silentProposal(event, "reply_not_visible");

  const id = event.case_id;
  const title = event.case_title || id;
  const reply = String(event.visible_text || "").trim();
  const common = {
    proposal_id: "mock-" + id,
    decision: "offer",
    reason_silent: null,
    workflow_id: "invoice-follow-up",
    playbook_version: 1,
    case_id: id,
    evidence_quote: reply || null,
  };
  if (DAY_RE.test(reply)) {
    return {
      ...common,
      action_type: "schedule_followup",
      pill_text: ("Follow up " + id + "? ⌥↑").slice(0, 48),
      what: "Schedule follow-up: Mon 14 Dec (" + MOCK_FOLLOWUP_DATE + ")",
      why: "Reply names a payment date -> follow up next workday",
      source_summary: "Mock mode (offline)",
      confidence: 0.9,
      ghost_fields: [{ field_id: "followup-date", label: "Follow-up date", value: MOCK_FOLLOWUP_DATE }],
      requires_send_confirmation: false,
      alternatives: ["Prepare reminder draft instead"],
    };
  }
  return {
    ...common,
    action_type: "draft_reminder",
    pill_text: ("Draft reminder " + id + "? ⌥↑").slice(0, 48),
    what: "Prepare polite reminder draft for " + title,
    why: "Reply has no firm date -> draft reminder (confirm before sending)",
    source_summary: "Mock mode (offline)",
    confidence: 0.85,
    ghost_fields: [
      {
        field_id: "reminder-draft",
        label: "Reminder draft",
        value:
          "Hi " + title + ",\n\nThanks for the update on " + id +
          ". Could you share the exact date you expect payment to go through so we can note it on our end?\n\nBest regards,",
      },
    ],
    requires_send_confirmation: true,
    alternatives: ["Schedule a follow-up date instead"],
  };
}

/** Deterministic local stand-in for POST /api/v1/execute. Never sends anything. */
export function mockExecute(req) {
  const sendGate = req.action_type === "draft_reminder";
  return {
    run_id: "mock-run-" + req.case_id,
    status: sendGate ? "awaiting_send_confirmation" : "done",
    case_id: req.case_id,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: sendGate
      ? "Reminder drafted for " + req.case_id + " (mock) - awaiting send confirmation"
      : "Follow-up on " + ((req.edited_values || {})["followup-date"] || MOCK_FOLLOWUP_DATE) + " (mock replay)",
    elapsed_ms: 1,
    steps: [{ index: 1, label: "Fill ghost values (mock)", status: sendGate ? "paused" : "done" }],
    mid_run_question: null,
    confirm_send_prompt: sendGate ? "Reminder email for " + req.case_id + " is ready. Confirm & Send?" : null,
    undo_token: null,
    trace_id: null,
  };
}

const DECISIONS = ["offer", "ask_mid_run", "stay_silent"];
export function isValidProposal(p) {
  return Boolean(
    p && typeof p === "object" &&
      DECISIONS.includes(p.decision) &&
      typeof p.workflow_id === "string" &&
      typeof p.case_id === "string" &&
      typeof p.pill_text === "string" &&
      (p.ghost_fields === undefined ||
        (Array.isArray(p.ghost_fields) &&
          p.ghost_fields.every((g) => g && typeof g.field_id === "string" && typeof g.label === "string" && typeof g.value === "string"))),
  );
}
const STATUSES = ["done", "awaiting_send_confirmation", "needs_user_input", "undone", "failed"];
export function isValidReceipt(r) {
  return Boolean(
    r && typeof r === "object" && typeof r.run_id === "string" && STATUSES.includes(r.status) &&
      typeof r.case_id === "string" && Array.isArray(r.steps),
  );
}

/** Builds a contracts ExecutionRequest from an accepted proposal and the final field values. */
export function buildExecutionRequest(proposal, editedValues = {}) {
  return {
    proposal_id: proposal.proposal_id || "",
    workflow_id: proposal.workflow_id,
    case_id: proposal.case_id,
    action_type: proposal.action_type || "none",
    executor_mode: "browser",
    edited_values: { ...editedValues },
    operator_answer: null,
  };
}

/** Local stand-in for POST /api/v1/confirm-send on a simulated run. Never sends anything. */
export function mockConfirmSend(req, { caseId = "" } = {}) {
  const sent = req.confirmed === true;
  return {
    run_id: String(req.run_id || "mock-run"),
    status: "done",
    case_id: caseId,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: sent
      ? "Simulated send for " + caseId + " - no email left this tab"
      : "Kept as draft for " + caseId + " (not sent)",
    elapsed_ms: 1,
    steps: [{ index: 1, label: sent ? "Confirmed by user (simulated send)" : "Send cancelled -> draft only", status: "done" }],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

/** Local stand-in for POST /api/v1/undo on a simulated run. */
export function mockUndo(req, { caseId = "" } = {}) {
  return {
    run_id: "mock-undo",
    status: "undone",
    case_id: caseId,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: "Reverted " + caseId,
    elapsed_ms: 1,
    steps: [{ index: 1, label: "Restore pre-run values", status: "done" }],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

export const DEFAULT_ACTION_TIMEOUT_MS = 60000;

/** A receipt for an action whose outcome we do not know. Never claims success, never replays. */
export function failedReceipt(caseId, err, timeoutMs) {
  const timedOut = Boolean(err && (err.name === "AbortError" || /abort/i.test(String(err.message || err))));
  return {
    run_id: "failed",
    status: "failed",
    case_id: String(caseId || ""),
    executor_mode: "browser",
    mock_mode: false,
    receipt_text: timedOut
      ? "No answer from Pip API within " + Math.round(timeoutMs / 1000) + " s - outcome unknown, nothing was replayed. Check the desk before retrying."
      : "Pip API request failed - outcome unknown, nothing was replayed. Check the desk before retrying.",
    elapsed_ms: 0,
    steps: [],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

export function createPipClient({
  baseUrl = DEFAULT_BASE_URL,
  fetchImpl = globalThis.fetch,
  mockMode = true,
  timeoutMs = 2500,
  actionTimeoutMs = DEFAULT_ACTION_TIMEOUT_MS,
} = {}) {
  // Keep the launcher-supplied API location exactly (only a trailing slash is dropped).
  const base = String(baseUrl == null ? DEFAULT_BASE_URL : baseUrl).replace(/\/+$/, "");
  async function post(path, body, ms) {
    if (typeof fetchImpl !== "function") throw new Error("fetch unavailable");
    const ctl = typeof AbortController === "function" ? new AbortController() : null;
    const timer = ctl ? setTimeout(() => ctl.abort(), ms) : null;
    try {
      const res = await fetchImpl(base + path, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
        signal: ctl ? ctl.signal : undefined,
      });
      if (!res.ok) throw new Error("HTTP " + res.status);
      return await res.json();
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  async function action(path, body, caseId, simulated, mock) {
    if (simulated) return { receipt: mock(), source: "mock-fallback" };
    try {
      const receipt = await post(path, body, actionTimeoutMs);
      if (!isValidReceipt(receipt)) throw new Error("invalid ExecutionReceipt");
      if (receipt.status !== "failed" && ((caseId && receipt.case_id !== caseId) ||
          (body.run_id && receipt.run_id !== body.run_id))) throw new Error("receipt does not match the action");
      return { receipt, source: "backend" };
    } catch (err) {
      return { receipt: failedReceipt(caseId, err, actionTimeoutMs), source: "error", error: String((err && err.message) || err) };
    }
  }

  return {
    mockMode,
    baseUrl: base,
    async postNotice(event) {
      try {
        const proposal = await post("/api/v1/notice", event, timeoutMs);
        if (!isValidProposal(proposal)) throw new Error("invalid Proposal");
        return { proposal, source: "backend" };
      } catch (err) {
        if (mockMode) return { proposal: mockNotice(event), source: "mock-fallback", error: String(err.message || err) };
        return { proposal: silentProposal(event, "backend_unreachable"), source: "error", error: String(err.message || err) };
      }
    },
    /** opts.simulated: the proposal came from the local mock, so the run is simulated locally. */
    postExecute(request, { simulated = false } = {}) {
      return action("/api/v1/execute", request, request.case_id, simulated, () => mockExecute(request));
    },
    postConfirmSend(request, { simulated = false, caseId = "" } = {}) {
      return action("/api/v1/confirm-send", request, caseId, simulated, () => mockConfirmSend(request, { caseId }));
    },
    postUndo(request, { simulated = false, caseId = "" } = {}) {
      return action("/api/v1/undo", request, caseId, simulated, () => mockUndo(request, { caseId }));
    },
  };
}
