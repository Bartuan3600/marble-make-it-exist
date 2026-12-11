// Source only. #34 owns the authenticated connection and verifies the active tab,
// document, field and Save. No renderer gets the adapter, binding or session.
const cases = new Set(["INV-118", "INV-204"]);
const actions = new Set(["accept", "waveOff", "openDetails", "toggleDetails"]);
const sessionId = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const text = value => typeof value === "string" && value.length <= 512;

function readView(view) {
  const { revision, binding, state: s } = view || {};
  const p = s?.proposal;
  const id = p?.case_id;
  if (!Number.isSafeInteger(revision) || revision < 1 || !cases.has(id) || !text(binding)) return;
  const [session] = binding.split("/");
  if (!sessionId.test(session) || binding !== session + "/" + id) return;
  const field = p.ghost_fields?.[0];
  if (s.watching !== true || s.simulated !== true ||
      !["offer", "done", "waved_off", "error"].includes(s.mode) ||
      typeof s.detailsOpen !== "boolean" || typeof s.canApprove !== "boolean" ||
      (s.detailsOpen && s.mode !== "offer") || (s.canApprove && !s.detailsOpen) ||
      !Array.isArray(p.ghost_fields) || p.ghost_fields.length !== 1 ||
      !["followup-date", "reminder-draft"].includes(field?.field_id) ||
      ![p.pill_text, p.what, p.source_summary, field.label, field.value].every(text)) return;
  if (s.mode === "done" && (s.receipt?.case_id !== id || !text(s.receipt.receipt_text))) return;
  if (["error", "waved_off"].includes(s.mode) && !text(s.note)) return;

  // Only presentation data crosses IPC, including for a future adapter with extra fields.
  return { session, revision, binding, id, state: {
    mode: s.mode, watching: true, simulated: true, detailsOpen: s.detailsOpen, canApprove: s.canApprove,
    proposal: {
      case_id: id, pill_text: p.pill_text, what: p.what, source_summary: p.source_summary,
      // Older adapters filled evidence_quote from an invoice fixture. A case ID
      // cannot identify the current reply, which stays in the originating tab.
      why: "Check the current reply in Chrome. You can edit the field there.",
      requires_send_confirmation: field.field_id === "reminder-draft",
      ghost_fields: [{ field_id: field.field_id, label: field.label, value: field.value }],
    },
    note: text(s.note) ? s.note : null,
    receipt: s.mode === "done" ? { case_id: id, receipt_text: s.receipt.receipt_text } : null,
  } };
}

function createChromeReceiver({ eligible, paint, clear, activity, onStop,
                                load = () => require("../chrome-extension/bridge/desktop.cjs") }) {
  let connection;
  let current;

  function invalidate() {
    if (!current) return;
    current = null;
    clear();
  }
  function stop() {
    if (!connection) return;
    const { adapter } = connection;
    connection = null; // Reject callbacks even if pause synchronously calls onView(null).
    invalidate();
    try { adapter?.pause(); } catch { /* Still close the listener. */ }
    try { adapter?.close(); } catch { /* Keep standalone practice available. */ }
    onStop();
  }

  async function connect() {
    if (connection) return;
    const link = connection = {};
    let session, highWater = 0;
    const retired = new Set();
    function onView(view) {
      if (connection !== link || !link.adapter) return;
      if (view === null) return invalidate(); // idle or disconnected
      if (!eligible()) return stop();
      const next = readView(view);
      if (!next) return stop();
      if (retired.has(next.session)) return;
      if (next.session !== session) {
        if (current) return stop(); // A second tab cannot take over a live view.
        if (session) retired.add(session);
        session = next.session;
        highWater = 0;
      }
      if (next.revision <= highWater) return;
      highWater = next.revision;
      const { state } = next;
      if (state.mode !== "offer" || state.detailsOpen) {
        // A continuation cannot stand on its own or leave a superseded approval armed.
        if (current?.binding !== next.binding || current.state.mode !== "offer" ||
            current.state.proposal.ghost_fields[0].field_id !== state.proposal.ghost_fields[0].field_id) return invalidate();
        if (state.detailsOpen && !current.state.detailsOpen &&
            !["accept", "openDetails", "toggleDetails"].includes(current.sent)) return invalidate();
        if (["done", "error"].includes(state.mode) &&
            (!current.state.detailsOpen || current.sent !== "accept")) return invalidate();
      }
      current = next;
      // The desktop ID never resets. Only this paint authorizes this exact pair.
      next.paintId = paint(state);
    }

    function onActivity(item) {
      if (connection !== link || !current || current.recorded || !eligible() || item?.caseId !== current.id) return;
      const { mode, receipt, note } = current.state;
      if (mode !== "done" && mode !== "waved_off") return;
      const title = mode === "done" ? "Saved in Chrome" : "Waved off";
      if (item.title !== title || item.detail !== "Simulated · " + (receipt?.receipt_text || note)) return;
      current.recorded = true;
      activity({ caseId: current.id, title, detail: item.detail });
    }

    try {
      const adapter = await load().startBridge({ onView, onActivity });
      if (connection !== link) return adapter.close(); // hidden or quitting during startup
      link.adapter = adapter;
      if (!["act", "pause", "close"].every(key => typeof adapter?.[key] === "function")) stop();
    } catch {
      if (connection === link) stop(); // missing module, unavailable or occupied session
    }
  }

  function act(action, paintId) {
    const v = current;
    if (!v || v.paintId !== paintId || v.sent || !eligible() ||
        v.state.mode !== "offer" || !actions.has(action)) return false;
    if (v.state.detailsOpen && action !== "waveOff" && !(action === "accept" && v.state.canApprove)) return false;
    v.sent = action;
    try {
      if (connection.adapter.act(action, v.revision, v.binding) === true) return true;
    } catch { /* Never retry or fall through to the desk. */ }
    stop();
    return false;
  }

  return { connect, stop, act, get active() { return Boolean(current); } };
}

module.exports = { createChromeReceiver };
