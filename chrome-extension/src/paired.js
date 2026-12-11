import { PORT, validAction } from "../bridge/protocol.mjs";

// Do not send input text. Keep the exact edit snapshot inside this document.
export function connectDesktop({ ready, lost, action }) {
  const port = chrome.runtime.connect({ name: PORT });
  let session, snapshot, revision = 0, closed = false;
  function close() {
    if (closed) return;
    closed = true;
    snapshot = null;
    port.disconnect();
  }
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    if (closed) return;
    close();
    lost();
  });
  port.onMessage.addListener(msg => {
    if (closed) return;
    if (!session && msg.ready) {
      session = msg.ready;
      ready();
    } else if (snapshot && validAction(msg) && msg.session === session && msg.revision === revision &&
               msg.caseId === snapshot.caseId) {
      const current = snapshot;
      snapshot = null;
      action(msg.action, current);
    }
  });
  return {
    close,
    get connected() { return Boolean(session && !closed); },
    publish(state, preview) {
      if (!this.connected || state.mode === "running") return;
      if (preview && snapshot?.preview === preview && preview.input.value === snapshot.value) return;
      const v = { session, revision: ++revision, mode: "idle" };
      snapshot = null;
      if (state.proposal && ["offer", "waved_off", "error", "done"].includes(state.mode)) {
        const { case_id: caseId, ghost_fields: [field] } = state.proposal;
        const value = preview ? preview.input.value : field.value;
        const valid = Boolean(value.trim() && (!preview || preview.input.validity.valid));
        const mode = state.mode === "offer" && preview ? "review" : state.mode;
        const date = field.field_id === "followup-date" && /^\d{4}-\d\d-\d\d$/.test(value) ? value : "";
        Object.assign(v, { mode, caseId, field: field.field_id, date, valid: valid &&
          (field.field_id !== "followup-date" || Boolean(date)), source: state.apiSource });
        if (state.mode === "offer") snapshot = { caseId, value, preview };
      }
      port.postMessage(v);
    }
  };
}
