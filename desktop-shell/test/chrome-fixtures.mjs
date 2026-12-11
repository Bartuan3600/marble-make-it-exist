export const A = "00000000-0000-4000-8000-000000000001";
export const B = "00000000-0000-4000-8000-000000000002";
export const result = { caseId: "INV-204", title: "Saved in Chrome", detail: "Simulated · Follow-up on 2026-12-17" };

// Synthetic presentation callbacks only. Never load a host or touch a profile.
export function view(revision, { session = A, id = "INV-204", mode = "offer", value = "2026-12-17" } = {}) {
  const review = mode === "review";
  return { revision, binding: session + "/" + id, state: {
    mode: review ? "offer" : mode, watching: true, simulated: true, detailsOpen: review,
    canApprove: review && Boolean(value),
    proposal: { case_id: id, pill_text: id + " in Chrome", what: "Follow-up", why: "Practice",
      evidence_quote: "This Friday", source_summary: "Chrome · Offline mock",
      ghost_fields: [{ field_id: "followup-date", label: "Date", value }] },
    note: mode === "waved_off" ? "Muted" : null,
    receipt: mode === "done" ? { case_id: id, receipt_text: "Follow-up on " + value } : null,
  } };
}

export function fixture() {
  const calls = [];
  const sessions = [];
  const adapter = {
    act(...args) { calls.push(args); return true; },
    pause() { calls.push(["pause"]); sessions.at(-1).onView(null); },
    close() { calls.push(["close"]); },
  };
  return {
    adapter, calls, sessions,
    load: () => ({ async startBridge(callbacks) { sessions.push(callbacks); return adapter; } }),
  };
}
