import { createNoticeDetector, MIN_IDLE_MS, TYPING_HOLD_MS } from "../../browser/notice.js";
import { GHOST_CSS } from "../../browser/ghost-overlay.js";
import { mountPip } from "../../desktop/pip-ui.mjs";
import { initialState } from "../../desktop/pill-state.mjs";
import { keyToAction } from "../../desktop/keys.mjs";
import desktopCss from "../../desktop/pip.css";
import surfaceCss from "./surface.css";
import { supported } from "./config.js";
import { invoiceDesk } from "./desk.js";
import { recall } from "./notice.js";
import { connectDesktop } from "./paired.js";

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
  ghosts.textContent = GHOST_CSS +
    "#case:has(> #pip-reply-editor[data-editing]) > :is(#read,#msg){display:none}";
  document.head.append(ghosts);
  document.body.append(host);

  const mine = () => host.isConnected && owner.dataset.pipSurface === "extension" &&
    supported(location.href) && !document.querySelector(otherPip);
  let state = { ...initialState(), simulated: true };
  let epoch = 0, pending = null, preview = null, timer = null, listening = null;
  let paint, desktop;
  const detector = createNoticeDetector({
    sessionId: "extension-" + crypto.randomUUID(), getSnapshot: desk.snapshot, send: notice,
    setTimer: (fn, delay) => setTimeout(fn, Math.max(delay,
      desk.submission && detector.isTyping() ? TYPING_HOLD_MS : MIN_IDLE_MS) + 16),
    onSuppressed(reason) {
      if (reason === "case_waved_off") desk.feedback("Pip is muted for this invoice in this tab.");
      else if (reason === "case_cooldown") desk.feedback("Pip is taking a short break on this invoice.", true);
      else if (reason === "user_typing") desk.feedback("Paused while you type.", true);
    }
  });
  const get = selector => root.querySelector(selector);
  const current = id => state.watching && mine() && desk.snapshot()?.caseId === id;

  function render(patch) {
    state = { ...state, ...patch };
    if (desktop) {
      desktop.publish(state, preview);
      ui.watch.setAttribute("aria-checked", "true");
      get(".pip-watch .label").textContent = desktop.connected
        ? "Pip · Watch ON · Desktop · " + (state.apiSource || "Practice") : "Connecting to desktop…";
      return;
    }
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
    const [title, edit] = root.querySelectorAll(".pip-card .what .main");
    const label = state.proposal.ghost_fields[0].label;
    title.textContent = label + " · " + state.proposal.case_id;
    const value = preview.value().trim();
    edit.textContent = value.length > 95 ? value.slice(0, 94) + "…" : value || "Enter a value in the form";
    if (preview.input.type === "date") get(".pip-text").textContent = value ? "Save " + value + "?" : "Choose a date";
    get('[data-action="accept"]').disabled = !preview.valid();
  }

  function reset(mutedId = null) {
    ++epoch;
    clearTimeout(timer);
    pending = null;
    detector.onCaseChange();
    detector.setOfferActive(null);
    preview?.discard();
    preview = null;
    if (typeof mutedId === "string") {
      render({ mode: "waved_off", detailsOpen: false, note: mutedId + " muted in this tab" });
    } else {
      render({ mode: state.watching ? "watching" : "off", detailsOpen: false, proposal: null, receipt: null, note: null });
    }
  }

  function desktopAction(action, snapshot) {
    if (state.mode !== "offer" || !current(snapshot.caseId) || snapshot.caseId !== state.proposal.case_id ||
        preview !== snapshot.preview || (preview && preview.input.value !== snapshot.value)) return reset();
    if (action === "waveOff") return waveOff();
    if (!preview) return review();
    if (action === "accept") approve();
  }

  function toggle() {
    if (!mine()) return;
    state.watching = !state.watching;
    detector.setWatching(state.watching);
    listening?.abort();
    desktop?.close();
    desktop = null;
    if (PIP_TRANSPORT !== "off" && state.watching) {
      desktop = connectDesktop({
        ready: () => render({}),
        action: desktopAction,
        lost() {
          toggle();
          get(".pip-watch .label").textContent = "Desktop disconnected · Watch OFF";
        }
      });
    }
    reset();
    if (state.watching) {
      listening = new AbortController();
      desk.listen(listening.signal, { read, reset, manualSave, key, typing,
        enabled: () => mine() && state.watching && (!desktop || desktop.connected),
        activity: () => detector.noteActivity() });
      if (desktop) {
        const stop = () => { if (state.watching && mine()) toggle(); };
        window.addEventListener("pagehide", stop, { signal: listening.signal });
        document.addEventListener("visibilitychange", () => { if (document.hidden) stop(); }, { signal: listening.signal });
      }
    }
  }

  function read() {
    if (state.mode === "offer" || !mine() || (desktop && !desktop.connected)) return;
    reset();
    detector.onReplyRead();
  }

  async function notice(event) {
    if (!current(event.case_id)) return;
    const version = ++epoch;
    const submitted = desk.submission;
    const fresh = () => version === epoch && current(event.case_id) && desk.submission === submitted;
    pending = event.case_id;
    // The local API permits the desk's origin. Use the isolated world's fetch,
    // never a page bridge or a worker with host permissions.
    const response = await recall(event, fetch, PIP_API_ORIGIN, fresh, submitted);
    if (version !== epoch) return;
    pending = null;
    if (!fresh()) return;
    if (response?.unavailable) {
      desk.feedback("Local check unavailable. Start the practice API and try again.", true);
      return;
    }
    const proposal = response?.proposal;
    if (!proposal || proposal.case_id !== event.case_id || detector.isTyping() || !desk.supports(proposal)) {
      desk.feedback("No suggestion for this reply.", true);
      return;
    }
    if (submitted && desk.hasInput(proposal)) {
      desk.feedback("Keep your existing entry or clear the field and check again.", true);
      return;
    }
    desk.feedback(desktop ? "Review the suggestion in desktop Pip." : "Review the suggestion in Pip.");
    detector.setOfferActive(event.case_id);
    render({ mode: "offer", apiSource: response.source,
      proposal: { ...proposal, alternatives: [], source_summary: [proposal.source_summary, response.source].filter(Boolean).join(" · ") }
    });
    timer = setTimeout(() => {
      detector.startCooldown(event.case_id);
      reset();
      desk.feedback("Suggestion expired.", true);
    }, 15000);
  }

  function review() {
    if (state.mode !== "offer" || !current(state.proposal.case_id)) return;
    clearTimeout(timer);
    preview ??= desk.preview(state.proposal);
    desk.feedback("Edit the suggested field below. Approve once in Pip to save locally.");
    render({ detailsOpen: true });
  }

  function approve() {
    if (state.mode !== "offer") return;
    if (!preview) return review();
    const id = state.proposal.case_id;
    if (!current(id)) return reset();
    if (!preview.valid()) return;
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
      render({ mode: "done", proposal: { ...state.proposal, ghost_fields: [
        { ...state.proposal.ghost_fields[0], value: session.input.value }
      ] }, receipt: { receipt_text: receipt } });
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
    reset(id);
    desk.feedback("Pip is muted for this invoice in this tab.");
    timer = setTimeout(reset, 2200);
  }

  function typing(target) {
    detector.noteActivity({ typing: true });
    if (preview?.input === target) {
      queueMicrotask(() => desktop ? desktop.publish(state, preview) : updateCard());
    } else if (state.mode === "offer" || pending) reset();
  }

  function key(e) {
    if (!e.isTrusted || !mine() || e.isComposing || e.defaultPrevented) return;
    const editable = e.target.matches("input, textarea, [contenteditable]");
    if (editable && e.key !== "Escape") return typing(e.target);
    if (e.key === "Escape" && pending) return waveOff();
    if (desktop) {
      if (e.key === "Escape") waveOff();
      return;
    }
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
  }, { root, listenKeys: false, win: PIP_TRANSPORT === "off" ? window : {} });
  // This tab has no History or Routines controller. Keep only the controls it can operate.
  ui.tools?.remove();
  ui.panel?.remove();
  if (PIP_TRANSPORT !== "off") ui.dock.remove();
  root.addEventListener("click", e => {
    // The Review button is replaced in place. A second click must not become consent.
    if (!e.isTrusted || !mine() || e.detail > 1) e.stopImmediatePropagation();
  }, true);

  const observer = new MutationObserver(() => {
    if (mine()) return;
    observer.disconnect();
    listening?.abort();
    desktop?.close();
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
