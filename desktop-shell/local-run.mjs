import { randomUUID } from "node:crypto";
import { isDeepStrictEqual } from "node:util";

const invoice = "INV-204";
const workflow = "invoice-follow-up";
const action = "schedule_followup";
const field = "followup-date";
const validDate = value => typeof value === "string" && /^(?!0000)\d{4}-\d{2}-\d{2}$/.test(value) &&
  Number.isFinite(Date.parse(value)) && new Date(value).toISOString().startsWith(value);

function matches(record, expected) {
  return record?.result === expected.result && record.body === "" && record.date === expected.date &&
    record.run_id === expected.run_id;
}

function verifiedSave(r, expected) {
  return r.status === "done" && r.undo_token && r.receipt_text === expected.result &&
    matches(r.record, { ...expected, run_id: r.run_id }) &&
    r.steps.filter(step => step.label === "Save follow-up").length === 1 &&
    r.steps.at(-1)?.label === "Verified on screen";
}

function verifiedUndo(r, prior, runId) {
  return r.status === "undone" && r.run_id === runId && r.undo_token === null &&
    r.receipt_text === "Restored " + prior.result && matches(r.record, prior) &&
    r.steps.at(-1)?.label === "Restored previous invoice";
}

// One private worker per opt-in. The renderer gets session-local references,
// never the worker's proposal ID or Undo token. All transitions before an
// await are synchronous so competing approvals cannot both cross the bridge.
export function localRun(worker, validResponse) {
  const session = randomUUID();
  const seen = new Set();
  let latest = 0;
  let current;
  let record = { result: "Open", date: "", body: "" };
  let uncertain = false;

  function cancel(id) {
    if (id) worker.call("/api/v1/cancel", { proposal_id: id }).catch(() => {});
  }
  function invalidate() {
    if (current?.phase === "running") uncertain = true;
    const id = current?.id;
    current = undefined;
    cancel(id);
  }
  function discard(revision) {
    if (current?.revision === revision) invalidate();
  }

  async function notice(path, body, revision) {
    if (uncertain || revision <= latest || current?.phase === "running" ||
        body.session_id !== session || body.case_id !== invoice || !body.reply_visible ||
        body.user_typing || body.idle_ms < 600) return;
    invalidate();
    latest = revision;
    const offer = current = { revision, phase: "pending" };
    const proposal = await worker.call(path, body);
    if (current !== offer) {
      cancel(proposal.proposal_id);
      return;
    }
    offer.id = proposal.proposal_id;
    if (!validResponse(path, proposal) || proposal.case_id !== invoice || proposal.workflow_id !== workflow) {
      invalidate();
      return;
    }
    // Recall can also suggest reviewing several invoices. Those suggestions
    // are advisory, even if they include this invoice's original date.
    if (proposal.decision !== "offer" || !offer.id || proposal.action_type !== action ||
        proposal.kind === "repeat_offer" || proposal.repeat_targets?.length ||
        proposal.requires_send_confirmation || proposal.ghost_fields?.length !== 1 ||
        proposal.ghost_fields[0].field_id !== field || !validDate(proposal.ghost_fields[0].value)) {
      invalidate();
      if (proposal.decision === "stay_silent") return proposal;
      return;
    }
    offer.phase = "offered";
    offer.ref = randomUUID();
    return { ...proposal, proposal_id: offer.ref };
  }

  async function handle(path, body, revision) {
    if (!Number.isSafeInteger(revision) || revision <= 0) return;
    if (path === "/api/v1/cancel") {
      // The cancellation can arrive before the corresponding notice.
      latest = Math.max(latest, revision);
      discard(revision);
      return { cancelled: true };
    }
    if (path === "/api/v1/notice") return notice(path, body, revision);
    const offer = current;
    if (!offer || offer.revision !== revision || uncertain) return;
    let request, expected;
    const undo = path === "/api/v1/undo";
    if (undo) {
      if (offer.phase !== "done" || body.undo_token !== offer.undoRef) return;
      request = { undo_token: offer.token };
      expected = offer.before;
    } else {
      const date = body.edited_values?.[field];
      if (path !== "/api/v1/execute" || offer.phase !== "offered" || body.proposal_id !== offer.ref ||
          body.workflow_id !== workflow || body.case_id !== invoice || body.action_type !== action ||
          body.executor_mode !== "browser" || body.operator_answer != null ||
          !validDate(date) || Object.keys(body.edited_values).length !== 1) return;
      request = { proposal_id: offer.id, workflow_id: workflow, case_id: invoice, active_case_id: invoice,
        action_type: action, executor_mode: "browser", edited_values: { [field]: date } };
      offer.before = record;
      expected = { result: "Follow-up on " + date, date, body: "" };
    }
    offer.phase = "running";
    try {
      const r = await worker.call(path, request);
      if (offer !== current) return;
      // This worker starts only the screen runner. A different path cannot
      // substantiate a verified on-screen save, even with matching labels.
      const verified = validResponse(path, r) && r.mock_mode === false && r.executor_mode === "browser" &&
        r.execution_path === "browser_screen" &&
        r.case_id === invoice && /^[a-zA-Z0-9_-]+$/.test(r.run_id) &&
        r.steps.every(step => step.status === "done") &&
        (undo ? verifiedUndo(r, expected, record.run_id) : !seen.has(r.run_id) && verifiedSave(r, expected));
      // Check the API's stored run after the write, including the consumed
      // token and restored record on Undo. Never repeat the write to check it.
      const stored = verified && await worker.call("/api/v1/runs/" + r.run_id);
      if (offer !== current) return;
      if (!verified || !isDeepStrictEqual(stored, r)) {
        discard(revision);
        return { case_id: invoice, run_id: "", status: "failed", steps: [], mock_mode: false, executor_mode: "browser",
          receipt_text: "Unverified local result · outcome unknown. No action was repeated." };
      }
      record = undo ? expected : { ...expected, run_id: r.run_id };
      if (undo) current = undefined;
      else {
        seen.add(r.run_id);
        offer.phase = "done";
        offer.token = r.undo_token;
        offer.undoRef = randomUUID();
      }
      return { run_id: r.run_id, case_id: invoice, executor_mode: "browser", execution_path: r.execution_path,
        mock_mode: false, status: r.status,
        receipt_text: r.receipt_text, steps: r.steps, elapsed_ms: r.elapsed_ms, record,
        undo_token: undo ? null : offer.undoRef };
    } catch (error) {
      discard(revision);
      throw error;
    }
  }
  return { session, handle, discard, close() { invalidate(); worker.close(); } };
}
