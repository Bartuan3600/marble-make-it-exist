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
    const resp = await fetch(api.origin + "/api/v1/notice", { headers, method: "POST",
      body: JSON.stringify({
        session_id: "smoke", case_id: "INV-204", case_title: "Fern Workshop",
        surface: "desktop", workflow_hint: "invoice-follow-up",
        visible_text: "Thanks for checking. We will pay this Friday, 11 December.",
        reply_visible: true, idle_ms: 750, user_typing: false, waved_off_cases: [],
      }),
    });
    assert.equal(resp.status, 200);
    const proposal = await resp.json();
    assert.equal(proposal.decision, "offer");
    assert.equal(proposal.ghost_fields[0].value, "2026-12-14");
  } finally { api.close(); }
}
