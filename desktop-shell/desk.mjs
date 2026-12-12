// The shared Invoice Desk controller is the sole owner of notice, preview, edits,
// approval, cooldown and Undo. Its UI lives in a separate non-activating window.
import { mountPipBrowser, keyAction } from "../browser/pip-browser.js";
import { findGhostElement } from "../browser/ghost-overlay.js";
import { createPipClient } from "../browser/api-client.js";
import { startShell, syncShell, shortcuts, suppressed, interrupted } from "./shell.mjs";

const bridge = window.pipDesk;
const el = selector => document.querySelector(selector);
el("#load").closest("details").remove();
// Disable the shared client's fallback even for the simulated tutorial.
const client = createPipClient({ baseUrl: location.origin, mockMode: false });
const simulation = {
  ...client,
  postNotice: event => client.postNotice({ ...event, surface: "desktop" }),
  postExecute: (request, opts) => client.postExecute({ ...request, executor_mode: "mock" }, opts),
};
let controller, local, previousMode, practiceCopy;
let revision = 0;
let changing = false;

// records is the pinned practice.js in-memory model. Keep the two desks
// separate and mirror the verified record without clicking Save a second time.
function enterPage(next) {
  local?.close();
  if (controller) invalidate();
  if (controller && !local && !next) return;
  controller?.destroy();
  if (local || next) {
    if (next) {
      practiceCopy = records.map(r => ({ ...r }));
      for (const invoice of records) Object.assign(invoice, { result: "Open", date: "", body: "" });
    } else records.forEach((invoice, i) => Object.assign(invoice, practiceCopy[i]));
    el("#case").hidden = true;
    for (const button of document.querySelectorAll("#queue button")) button.removeAttribute("aria-pressed");
  }
  local = next;
  controller = mountPipBrowser({
    ui: false, cssHref: false, sessionId: local?.sessionId || "desktop-" + crypto.randomUUID(),
    client: local || simulation, doneMs: local ? 30000 : undefined,
  });
  controller.subscribe(paint);
  paint(controller.getState());
}

function invalidate(on = false) {
  local?.cancel();
  changing = true;
  controller.detector.onCaseChange();
  controller.setWatching(on);
  changing = false;
  paint(controller.getState());
}
function current(s) {
  return s.watching && !el("#practice").hidden && !el("#case").hidden && !el("#msg").hidden &&
    el("#heading").textContent.endsWith(" / " + s.proposal?.case_id);
}
function paint(s) {
  if (changing) return;
  if (local && s.proposal && !current(s)) return invalidate(s.watching);
  const preview = s.mode === "offer" && s.detailsOpen;
  el("#date").readOnly = !!local && !preview;
  if (local && previousMode !== s.mode) {
    if (["off", "watching", "waved_off", "error"].includes(s.mode)) {
      local.cancel();
      if (previousMode === "running" && s.mode !== "error") interrupted();
    }
    if (s.mode === "error") el("#notice").textContent = "Outcome unknown. No retry. Open a fresh desk from Home.";
    if (["done", "undone"].includes(s.mode) && current(s)) {
      const { record } = local.result;
      const invoice = records.find(r => r.id === s.proposal.case_id);
      Object.assign(invoice, { result: record.result, date: record.date, body: record.body });
      el("#date").value = record.date;
      el("#status").textContent = "Status: " + record.result;
      el("#notice").textContent = s.mode === "done" ? "Verified in the local browser." : "Undo verified. Previous invoice restored in this session.";
    }
  }
  previousMode = s.mode;
  if (preview && !document.body.classList.contains("previewing")) {
    document.body.classList.add("previewing");
    findGhostElement(document, s.proposal.ghost_fields[0].field_id)?.scrollIntoView({block:"center"});
  }
  if (!preview) document.body.classList.remove("previewing");
  const proposal = s.proposal && { ...s.proposal, proposal_id: undefined };
  if (proposal && local) {
    const date = el("#date").value;
    proposal.pill_text = preview && !date ? "Enter a date to run" :
      "Local save · " + (date || proposal.ghost_fields[0].value);
    proposal.source_summary = "Local browser · INV-204 only";
  }
  if (proposal && preview) {
    // The full proposal's "what" may still contain the original date after editing.
    proposal.what = proposal.pill_text.replace(/\?(.+)?$/, "");
  }
  // The shared controller retains the last Save while Undo is in progress.
  // Retire that receipt as soon as its single-use action is taken.
  const receipt = s.receipt && (!local || s.mode === "done") ? {
    receipt_text: s.receipt.receipt_text, case_id: s.receipt.case_id, steps: s.receipt.steps,
    mock_mode: s.receipt.mock_mode, execution_path: s.receipt.execution_path, undo_token: Boolean(s.receipt.undo_token),
  } : null;
  bridge.paint({ revision: ++revision, ...syncShell(s), state: {
    // The existing overlay's "undone" text is specific to simulation.
    // Show verified restoration on the invoice and in Activity instead.
    mode: local && s.mode === "undone" ? "watching" : s.mode,
    watching: s.watching, detailsOpen: s.detailsOpen, note: s.note,
    elapsedMs: s.elapsedMs, progress: s.progress, proposal, receipt, altIndex: -1, simulated: s.simulated,
  } });
}
function act(action, version) {
  if (action === "off") return invalidate();
  if (version !== revision || el("#practice").hidden) return;
  const s = controller.getState();
  if (action === "toggleWatching") return invalidate(!s.watching);
  if (!s.proposal || !current(s)) return;
  switch (action) {
    case "openDetails": return controller.openDetails();
    case "toggleDetails":
      if (local && s.mode === "offer" && s.detailsOpen) return invalidate(true);
      return controller.toggleDetails();
    case "waveOff": return controller.waveOff();
    case "undo": return controller.undo();
    case "keepDraft": return local ? undefined : controller.confirmSend(false);
    case "accept":
      if (s.mode !== "offer") return;
      if (s.detailsOpen) for (const field of s.proposal.ghost_fields) {
        const input = findGhostElement(document, field.field_id);
        if (!input?.value.trim() || (local && input.value !== field.value)) { input?.focus(); return; }
      }
      return controller.accept();
  }
}

bridge.onAction(act);
startShell(enterPage);
window.addEventListener("pagehide", () => local?.close());

// Capture before the in-tab keyboard listener. Normal typing, Tab and Enter
// remain native. No global bindings and no keyboard path from Run to Send.
window.addEventListener("keydown", event => {
  if (el("#practice").hidden) return;
  if (event.ctrlKey && event.shiftKey && event.code === "Space" && shortcuts()) {
    event.preventDefault();
    if (!event.repeat) act("toggleWatching", revision);
    return;
  }
  const s = controller.getState();
  const key = keyAction(s, event);
  if (!key) return;
  event.stopPropagation();
  if (!shortcuts() || (!event.altKey && event.key !== "Escape")) return;
  const action = { details: "toggleDetails", accept: "accept", wave_off: "waveOff", dismiss: "toggleDetails" }[key];
  if (!action) return;
  event.preventDefault();
  if (!event.repeat) act(action, revision);
}, true);
document.addEventListener("click", event => {
  const s = controller.getState();
  if (local && event.target.closest("#queue button,#reset")) local.cancel();
  if (local && event.target.closest("#read") && s.mode !== "running") local.cancel();
  if (!s.watching) return;
  if (event.target.closest("#saveDraft,#saveDate")) invalidate(true);
  if (event.target.closest("#read")) {
    const id = el("#heading").textContent.split(" / ").at(-1);
    if (local && id !== "INV-204") el("#notice").textContent = "Local browser runs are available for INV-204 only.";
    if (s.wavedOff.includes(id)) suppressed("case_waved_off");
    else if (controller.detector.cooldownUntil()[id] > Date.now()) suppressed("case_cooldown");
  }
});
const observer = new MutationObserver(() => {
  const s = controller.getState();
  if (s.watching && (el("#case").hidden || (s.proposal && !current(s)))) invalidate(true);
});
for (const selector of ["#case", "#msg", "#heading"]) {
  observer.observe(el(selector), { attributes: true, attributeFilter: ["hidden"], childList: true });
}
