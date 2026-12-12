import assert from "node:assert/strict";
import { serve } from "../desktop-shell/service.mjs";
import { connectBackend } from "../desktop-shell/backend.mjs";
import { pages, pageURL, resource } from "./pages.cjs";

export async function smoke() {
  const backend = await connectBackend(false); // No replay fallback can pass this check.
  assert.equal(backend.label, "Offline · Local Recall");
  const api = await serve(backend);
  try {
    for (const page of pages) assert.equal(resource(pageURL(page)).status, 200);
    const headers = { origin: api.origin, "X-Pip-Session": api.keys.desk, "content-type": "application/json" };
    const desk = await fetch(api.origin + "/desk.html", { headers });
    assert.match(await desk.text(), /Monday, 7 December 2026/);
    async function post(route, body) {
      const resp = await fetch(api.origin + "/api/v1/" + route, {
        headers, method: "POST", body: JSON.stringify(body), redirect: "error",
      });
      assert.equal(resp.status, 200);
      return resp.json();
    }
    const proposal = await post("notice", {
      session_id: "smoke", case_id: "INV-204", case_title: "Fern Workshop",
      surface: "desktop", workflow_hint: "invoice-follow-up",
      visible_text: "Thanks for checking. We will pay this Friday, 11 December.",
      reply_visible: true, idle_ms: 750, user_typing: false, waved_off_cases: [],
    });
    assert.equal(proposal.decision, "offer");
    assert.equal(proposal.ghost_fields[0].value, "2026-12-14");
    const done = await post("execute", {
      proposal_id: proposal.proposal_id, case_id: "INV-204", workflow_id: "invoice-follow-up",
      action_type: "schedule_followup", executor_mode: "mock", edited_values: { "followup-date": "2026-12-17" },
    });
    assert.equal(done.status, "done");
    assert.equal(done.case_id, "INV-204");
    assert.ok(done.mock_mode && done.executor_mode === "mock" && done.undo_token);
    assert.match(done.receipt_text, /2026-12-17/);
    const undo = await post("undo", { undo_token: done.undo_token });
    assert.equal(undo.status, "undone");
    assert.ok(undo.case_id === "INV-204" && undo.mock_mode && undo.executor_mode === "mock");
    console.log("PIP_EDIT_UNDO_OK");
  } finally { api.close(); }
}
