// The shared Invoice Desk controller is the sole owner of notice, preview, edits,
// approval, cooldown and Undo. Its UI lives in a separate non-activating window.
import { mountPipBrowser, keyAction } from "../browser/pip-browser.js";
import { findGhostElement } from "../browser/ghost-overlay.js";
import { createPipClient } from "../browser/api-client.js";
import { startShell, syncShell, shortcuts, suppressed } from "./shell.mjs";

const bridge = window.pipDesk;
const el = selector => document.querySelector(selector);
el("#load").closest("details").remove();
// The owned API already runs in MOCK_MODE. Disable the browser client's *second*
// fallback so a failed submission can never be substituted by another replay.
const client = createPipClient({ baseUrl: location.origin, mockMode: false });
const controller = mountPipBrowser({
  ui: false, cssHref: false, sessionId: "desktop-" + crypto.randomUUID(),
  client: {
    ...client,
    postNotice: event => client.postNotice({ ...event, surface: "desktop" }),
    postExecute: (request, opts) => client.postExecute({ ...request, executor_mode: "mock" }, opts),
  },
});
let revision = 0;
let changing = false;

function invalidate(on = false) {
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
  const preview = s.mode === "offer" && s.detailsOpen;
  if (preview && !document.body.classList.contains("previewing")) {
    document.body.classList.add("previewing");
    findGhostElement(document, s.proposal.ghost_fields[0].field_id)?.scrollIntoView({block:"center"});
  }
  if (!preview) document.body.classList.remove("previewing");
  const proposal = s.proposal && { ...s.proposal, proposal_id: undefined };
  if (proposal && preview) {
    // The full proposal's "what" may still contain the original date after editing.
    proposal.what = proposal.pill_text.replace(/\?(.+)?$/, "");
  }
  const receipt = s.receipt && { ...s.receipt, run_id: undefined, undo_token: Boolean(s.receipt.undo_token) };
  bridge.paint({ revision: ++revision, ...syncShell(s), state: {
    mode: s.mode, watching: s.watching, detailsOpen: s.detailsOpen, note: s.note,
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
    case "toggleDetails": return controller.toggleDetails();
    case "waveOff": return controller.waveOff();
    case "undo": return controller.undo();
    case "keepDraft": return controller.confirmSend(false);
    case "accept":
      if (s.mode !== "offer") return;
      if (s.detailsOpen) for (const field of s.proposal.ghost_fields) {
        const input = findGhostElement(document, field.field_id);
        if (!input?.value.trim()) { input?.focus(); return; }
      }
      return controller.accept();
  }
}

controller.subscribe(paint);
bridge.onAction(act);
startShell(() => invalidate());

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
  if (!s.watching) return;
  if (event.target.closest("#saveDraft,#saveDate")) invalidate(true);
  if (event.target.closest("#read")) {
    const id = el("#heading").textContent.split(" / ").at(-1);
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
