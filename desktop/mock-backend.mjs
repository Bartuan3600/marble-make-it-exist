// Offline MOCK_MODE backend for the desktop pill. Mirrors backend/recall/engine.py and
// backend/executor/runner.py so the UI can be demoed and tested with no server, keys or network.
// Every response is labelled mock_mode: true / executor_mode: "mock".

export const MIN_IDLE_MS = 600;
const DAY_RE = /\b(monday|tuesday|wednesday|thursday|friday|\d{1,2}\s+\w+)\b/i;

function receiptBase(runId, caseId, status) {
  return {
    run_id: runId,
    status,
    case_id: caseId,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: "",
    elapsed_ms: 0,
    steps: [],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

export function createMockBackend(opts = {}) {
  let counter = 0;
  const id = opts.idFactory || ((prefix) => prefix + "-mock" + (++counter).toString(16).padStart(4, "0"));
  const stepMs = opts.simulatedStepMs ?? 900; // reported elapsed per step (simulated, not measured)
  const runs = new Map();
  const undoTokens = new Map();

  function silent(event, reason) {
    return {
      proposal_id: id("prop"),
      decision: "stay_silent",
      reason_silent: reason,
      workflow_id: event.workflow_hint || "unknown",
      playbook_version: 1,
      case_id: event.case_id || "",
      action_type: "none",
      pill_text: "",
      what: "",
      why: "",
      evidence_quote: null,
      source_summary: "",
      confidence: 0,
      ghost_fields: [],
      requires_send_confirmation: false,
      alternatives: [],
    };
  }

  function notice(event) {
    const caseId = String(event.case_id || "").trim();
    const waved = new Set(event.waved_off_cases || []);
    if (event.user_typing) return silent(event, "user_typing");
    if ((Number(event.idle_ms) || 0) < MIN_IDLE_MS) return silent(event, "idle_below_threshold");
    if (caseId && waved.has(caseId)) return silent(event, "case_waved_off");

    if (event.workflow_hint === "invoice-follow-up") {
      if (!event.reply_visible) return silent(event, "reply_not_visible");
      const title = String(event.case_title || caseId);
      const reply = String(event.visible_text || "").trim();
      if (DAY_RE.test(reply)) {
        return {
          proposal_id: id("prop"), decision: "offer", reason_silent: null,
          workflow_id: "invoice-follow-up", playbook_version: 1, case_id: caseId,
          action_type: "schedule_followup",
          pill_text: "Follow up " + caseId + "? ⌥↑",
          what: "Schedule follow-up: Mon 14 Dec (2026-12-14)",
          why: "Reply names a payment date -> follow up next workday",
          evidence_quote: reply,
          source_summary: "From 2 past runs · saves ~1 min",
          confidence: 0.93,
          ghost_fields: [{ field_id: "followup-date", label: "Follow-up date", value: "2026-12-14" }],
          requires_send_confirmation: false,
          alternatives: ["Prepare reminder draft instead"],
        };
      }
      return {
        proposal_id: id("prop"), decision: "offer", reason_silent: null,
        workflow_id: "invoice-follow-up", playbook_version: 1, case_id: caseId,
        action_type: "draft_reminder",
        pill_text: "Draft reminder " + caseId + "? ⌥↑",
        what: "Prepare polite reminder draft for " + title,
        why: "Reply has no firm date -> draft reminder (confirm before sending)",
        evidence_quote: reply || "We are looking into this and expect to pay soon.",
        source_summary: "From 2 past runs · draft first, confirm to send",
        confidence: 0.9,
        ghost_fields: [{
          field_id: "reminder-draft", label: "Reminder draft",
          value: "Hi " + title + ",\n\nThanks for the update on " + caseId + ". Could you share the exact date you expect payment to go through so we can note it on our end?\n\nBest regards,",
        }],
        requires_send_confirmation: true,
        alternatives: ["Schedule a follow-up date instead"],
      };
    }

    if (event.workflow_hint === "purchase-routing") {
      if (!event.facts_visible) return silent(event, "facts_not_visible");
      const text = String(event.visible_text || "");
      const inactive = text.toLowerCase().includes("inactive") || caseId === "P-102" || caseId === "P-104";
      return {
        proposal_id: id("prop"),
        decision: inactive ? "ask_mid_run" : "offer",
        reason_silent: null,
        workflow_id: "purchase-routing", playbook_version: 1, case_id: caseId,
        action_type: "route_purchase",
        pill_text: inactive ? "Vendor review " + caseId + "? ⌥→" : "Route " + caseId + "? ⌥→",
        what: inactive ? "Route " + caseId + " -> Vendor review" : "Route " + caseId + " -> Purchasing",
        why: inactive ? "Preferred vendor is inactive; switching vendors needs review" : "Within budget and preferred vendor is active",
        evidence_quote: text || "Preferred vendor Copper Fern is Inactive; Lunar Birch is Active.",
        source_summary: "From 4 past runs",
        confidence: 0.88,
        ghost_fields: [],
        requires_send_confirmation: false,
        alternatives: ["Purchasing", "Budget review"],
      };
    }
    return silent(event, "unknown_workflow");
  }

  function execute(req) {
    const runId = id("run");
    const caseId = String(req.case_id || "");
    const edited = req.edited_values || {};
    let r;
    if (req.action_type === "schedule_followup") {
      const date = edited["followup-date"] || "2026-12-14";
      r = receiptBase(runId, caseId, "done");
      r.receipt_text = "Follow-up on " + date + " (mock replay)";
      r.steps = [
        { index: 1, label: "Open Schedule follow-up", status: "done" },
        { index: 2, label: "Set follow-up date to " + date, status: "done" },
        { index: 3, label: "Save follow-up & verify receipt", status: "done" },
      ];
      r.undo_token = id("undo");
      undoTokens.set(r.undo_token, { run_id: runId, case_id: caseId, previous_status: "Open" });
    } else if (req.action_type === "draft_reminder") {
      r = receiptBase(runId, caseId, "awaiting_send_confirmation");
      r.receipt_text = "Reminder drafted for " + caseId + " — awaiting send confirmation";
      r.steps = [
        { index: 1, label: "Open Prepare reminder", status: "done" },
        { index: 2, label: "Fill polite reminder draft", status: "done" },
        { index: 3, label: "Save draft & wait for Confirm & Send", status: "paused" },
      ];
      r.confirm_send_prompt = "Reminder email for " + caseId + " is ready. Confirm & Send?";
      r.undo_token = id("undo");
      undoTokens.set(r.undo_token, { run_id: runId, case_id: caseId, previous_status: "Open" });
    } else if (req.action_type === "route_purchase") {
      if (!req.operator_answer) {
        r = receiptBase(runId, caseId, "needs_user_input");
        r.receipt_text = "Paused on " + caseId + ": waiting for queue confirmation";
        r.steps = [
          { index: 1, label: "Check budget", status: "done" },
          { index: 2, label: "Inspect preferred & alternate vendors", status: "done" },
          { index: 3, label: "Confirm queue with operator", status: "paused" },
        ];
        r.mid_run_question = "Preferred vendor is inactive. Route " + caseId + " to Vendor review?";
      } else {
        const queue = String(req.operator_answer).trim() || "Vendor review";
        r = receiptBase(runId, caseId, "done");
        r.receipt_text = caseId + " → " + queue;
        r.steps = [
          { index: 1, label: "Check budget", status: "done" },
          { index: 2, label: "Inspect preferred & alternate vendors", status: "done" },
          { index: 3, label: "Route to " + queue + " & verify receipt", status: "done" },
        ];
      }
    } else {
      r = receiptBase(runId, caseId, "failed");
      r.receipt_text = "Unknown action_type: " + req.action_type;
    }
    r.elapsed_ms = r.steps.length * stepMs;
    runs.set(runId, r);
    return structuredClone(r);
  }

  function confirmSend(req) {
    const prior = runs.get(String(req.run_id || ""));
    if (!prior) {
      const r = receiptBase(String(req.run_id || ""), "", "failed");
      r.receipt_text = "Unknown run_id: " + req.run_id;
      return r;
    }
    if (prior.status !== "awaiting_send_confirmation") {
      const r = structuredClone(prior);
      r.receipt_text = "Run " + prior.run_id + " is not awaiting send confirmation";
      return r;
    }
    const confirmed = req.confirmed === true;
    const r = structuredClone(prior);
    r.status = "done";
    r.confirm_send_prompt = null;
    r.receipt_text = confirmed ? "Reminder sent for " + prior.case_id : "Kept as draft for " + prior.case_id + " (not sent)";
    r.steps = [
      { index: 1, label: "Open Prepare reminder", status: "done" },
      { index: 2, label: "Fill polite reminder draft", status: "done" },
      { index: 3, label: confirmed ? "Confirmed by user -> email sent" : "Send cancelled -> saved as draft only", status: "done" },
    ];
    if (confirmed) r.undo_token = null; // a sent email cannot be un-sent
    runs.set(r.run_id, r);
    return structuredClone(r);
  }

  function undo(req) {
    const entry = undoTokens.get(String(req.undo_token || ""));
    undoTokens.delete(String(req.undo_token || ""));
    if (!entry) {
      const r = receiptBase("", "", "failed");
      r.receipt_text = "Undo token not found or already used";
      return r;
    }
    const r = receiptBase(entry.run_id, entry.case_id, "undone");
    r.receipt_text = "Reverted " + entry.case_id + " back to " + entry.previous_status;
    r.elapsed_ms = 1;
    r.steps = [{ index: 1, label: "Restore pre-run snapshot", status: "done" }];
    return r;
  }

  return {
    handle(path, body) {
      switch (path) {
        case "/api/v1/notice": return notice(body || {});
        case "/api/v1/execute": return execute(body || {});
        case "/api/v1/confirm-send": return confirmSend(body || {});
        case "/api/v1/undo": return undo(body || {});
        case "/api/v1/health": return { status: "ok", mock_mode: true, source: "desktop-mock" };
        default: throw new Error("Unknown mock route: " + path);
      }
    },
  };
}
