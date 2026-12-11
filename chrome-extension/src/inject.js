import { createNoticeDetector, MIN_IDLE_MS } from "../../browser/notice.js";
import { GHOST_CSS } from "../../browser/ghost-overlay.js";
import { mountPip } from "../../desktop/pip-ui.mjs";
import { initialState } from "../../desktop/pill-state.mjs";
import { keyToAction } from "../../desktop/keys.mjs";
import desktopCss from "../../desktop/pip.css";
import surfaceCss from "./surface.css";
import { supported } from "./config.js";
import { invoiceDesk } from "./desk.js";
import { recall } from "./notice.js";

const owner = document.documentElement;
const otherPip = "#pip-browser-root, #pip-watch, #pip-pill, .pip-watch, .pip-dock, .pip-pill, [data-pip-root], [data-pip-ui], body:has(#watch[role=switch]) #pill";
const hostId = "pip-extension-root";

function mount() {
  if (window !== window.top || !supported(location.href)) return "unsupported";
  if (owner.dataset.pipSurface === "extension" && document.getElementById(hostId)) return "active";
  if (owner.hasAttribute("data-pip-surface") || document.querySelector(otherPip)) return "occupied";
  const desk = invoiceDesk(document);
  if (!desk) return "unsupported";

  owner.dataset.pipSurface = "extension";
  const host = document.createElement("div");
  host.id = hostId;
  const root = host.attachShadow({ mode: "open" });
  const css = document.createElement("style");
  css.textContent = desktopCss.replace(":root", ":host") + surfaceCss;
  root.append(css);
  const ghosts = document.createElement("style");
  ghosts.textContent = GHOST_CSS;
  document.head.append(ghosts);
  document.body.append(host);

  const mine = () => host.isConnected && owner.dataset.pipSurface === "extension" &&
    supported(location.href) && !document.querySelector(otherPip);
  let state = { ...initialState(), simulated: true };
  let epoch = 0, pending = null, preview = null, timer = null, listening = null;
  let paint;
  const detector = createNoticeDetector({
    sessionId: "extension-" + crypto.randomUUID(), getSnapshot: desk.snapshot, send: notice,
    setTimer: (fn, delay) => setTimeout(fn, Math.max(delay, MIN_IDLE_MS) + 16)
  });
  const get = selector => root.querySelector(selector);
  const current = id => state.watching && mine() && desk.snapshot()?.caseId === id;

  function render(patch) {
    state = { ...state, ...patch };
    paint(state);
    const watch = get(".pip-watch .label");
    if (state.watching) watch.textContent = "Pip · Watch ON · " + (state.apiSource || "Practice");
    if (state.mode === "offer") {
      const approve = get('[data-action="accept"]');
      approve.textContent = preview ? "Approve" : "Review";
      get(".pip-hint").textContent = preview ? "Alt →" : "Alt ↑";
      get(".pip-text").addEventListener("click", review);
      updateCard();
    } else if (state.mode === "done") {
      // The desktop timer rounds up to one second. This adapter does a synchronous local save.
      get(".pip-text").textContent = "Saved locally";
    }
  }

  function updateCard() {
    if (!preview || !state.detailsOpen) return;
    const what = get(".pip-card .what");
    const label = state.proposal.ghost_fields[0].label;
    what.firstElementChild.textContent = label + " · " + state.proposal.case_id;
    const value = preview.value().trim();
    what.lastElementChild.textContent = value.length > 95 ? value.slice(0, 94) + "…" : value || "Enter a value in the form";
    get('[data-action="accept"]').disabled = !value || !preview.input.validity.valid;
  }

  function reset() {
    ++epoch;
    clearTimeout(timer);
    pending = null;
    detector.onCaseChange();
    detector.setOfferActive(null);
    preview?.discard();
    preview = null;
    render({ mode: state.watching ? "watching" : "off", detailsOpen: false, proposal: null, receipt: null, note: null });
  }

  function toggle() {
    if (!mine()) return;
    state.watching = !state.watching;
    detector.setWatching(state.watching);
    listening?.abort();
    reset();
    if (state.watching) {
      listening = new AbortController();
      desk.listen(listening.signal, { read, reset, manualSave, key, typing, activity: () => detector.noteActivity() });
    }
  }

  function read() {
    if (state.mode === "offer" || !mine()) return;
    reset();
    detector.onReplyRead();
  }

  async function notice(event) {
    if (!current(event.case_id)) return;
    const version = ++epoch;
    pending = event.case_id;
    // The local API permits the desk's origin. Use the isolated world's fetch,
    // never a page bridge or a worker with host permissions.
    const response = await recall(event, fetch, PIP_API_ORIGIN,
      () => version === epoch && current(event.case_id));
    if (version !== epoch) return;
    pending = null;
    const proposal = response?.proposal;
    if (!proposal || !current(event.case_id) || proposal.case_id !== event.case_id ||
        detector.isTyping() || !desk.supports(proposal)) return;
    detector.setOfferActive(event.case_id);
    render({ mode: "offer", apiSource: response.source,
      proposal: { ...proposal, alternatives: [], source_summary: [proposal.source_summary, response.source].filter(Boolean).join(" · ") }
    });
    timer = setTimeout(() => { detector.startCooldown(event.case_id); reset(); }, 15000);
  }

  function review() {
    if (state.mode !== "offer" || !current(state.proposal.case_id)) return;
    clearTimeout(timer);
    preview ??= desk.preview(state.proposal);
    render({ detailsOpen: true });
  }

  function approve() {
    if (state.mode !== "offer") return;
    if (!preview) return review();
    const id = state.proposal.case_id;
    if (!current(id)) return reset();
    if (!preview.value().trim() || !preview.input.validity.valid) return;
    // Lock before the synchronous host click. There is exactly one writer, no API execute/retry.
    const session = preview;
    preview = null;
    render({ mode: "running", detailsOpen: false });
    const receipt = session.commit();
    detector.startCooldown(id);
    if (!receipt) {
      session.discard();
      render({ mode: "error", note: "Couldn’t verify the save. Check the desk." });
    } else {
      render({ mode: "done", receipt: { receipt_text: receipt } });
    }
    timer = setTimeout(reset, receipt ? 5000 : 2200);
  }

  function manualSave(button) {
    if (state.mode === "running") return;
    if (preview?.button === button) {
      preview.release(); // host owns this click
      preview = null;
    }
    reset();
  }

  function waveOff() {
    const id = pending || (state.mode === "offer" && state.proposal.case_id);
    if (!id) return;
    detector.waveOff(id);
    reset();
    render({ mode: "waved_off", note: id + " muted in this tab" });
    timer = setTimeout(reset, 2200);
  }

  function typing(target) {
    detector.noteActivity({ typing: true });
    if (preview?.input === target) {
      queueMicrotask(updateCard);
    } else if (state.mode === "offer" || pending) reset();
  }

  function key(e) {
    if (!e.isTrusted || !mine() || e.isComposing || e.defaultPrevented) return;
    const editable = e.target.matches("input, textarea, [contenteditable]");
    if (editable && e.key !== "Escape") return typing(e.target);
    if (e.key === "Escape" && pending) return waveOff();
    const action = keyToAction(e, state);
    if (state.mode !== "offer" || !["details", "wave_off", "accept"].includes(action)) {
      detector.noteActivity();
      return;
    }
    e.preventDefault();
    if (e.repeat) return;
    if (action === "wave_off") waveOff();
    else if (action === "details") review();
    else approve();
  }

  // Reuse the desktop renderer and animations. Only listen for keys while opted in.
  const ui = mountPip({
    getState: () => state,
    subscribe(fn) { paint = fn; return () => {}; },
    toggleWatching: toggle, accept: approve, waveOff,
    toggleDetails: review,
    openDetails() { if (state.mode === "offer" && !state.detailsOpen) render({ detailsOpen: true }); }
  }, { root, listenKeys: false });
  root.addEventListener("click", e => {
    // The Review button is replaced in place. A second click must not become consent.
    if (!e.isTrusted || !mine() || e.detail > 1) e.stopImmediatePropagation();
  }, true);

  const observer = new MutationObserver(() => {
    if (mine()) return;
    observer.disconnect();
    listening?.abort();
    detector.destroy();
    clearTimeout(timer);
    ++epoch;
    preview?.discard();
    ui.destroy();
    host.remove();
    ghosts.remove();
    if (owner.dataset.pipSurface === "extension") delete owner.dataset.pipSurface;
  });
  observer.observe(owner, { attributes: true, attributeFilter: ["data-pip-surface", "data-pip-ui"], childList: true, subtree: true });
  return "added";
}

export const result = mount();
