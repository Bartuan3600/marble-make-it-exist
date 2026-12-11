import { mountPip } from "../desktop/pip-ui.mjs";
import { initialState } from "../desktop/pill-state.mjs";

const bridge = window.pipOverlay;
const shaped = bridge.windows || bridge.linux;
let state = initialState();
let revision = 0;
let settings = {};
let chrome = false;
let pressed;
const listeners = new Set();
const intent = name => () => bridge.action(name, chrome ? pressed : revision);

// A repaint can happen between mouse-down and click. A second click on Review
// must never count as approval of the replacement button.
document.addEventListener("pointerdown", () => { pressed = revision; }, true);
document.addEventListener("click", event => {
  if ((event.detail && pressed !== revision) || (chrome && (!event.isTrusted || event.detail !== 1))) {
    event.stopImmediatePropagation();
  }
}, true);

mountPip({
  getState: () => state,
  subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn); },
  toggleWatching: intent("toggleWatching"), toggleDetails: intent("toggleDetails"),
  openDetails: () => { if (!chrome && settings.hover) intent("openDetails")(); }, waveOff: intent("waveOff"),
  accept: intent("accept"), undo: intent("undo"),
  confirmSend: yes => { if (!yes) intent("keepDraft")(); },
}, { listenKeys: false });

const watch = document.querySelector(".pip-watch");
watch.title = "Watch only checks replies you open in this practice desk.";
const elements = ".pip-watch, .pip-mascot, .pip-pill, .pip-card";
let hover = false;
function hit(target) {
  const next = !!target?.closest(elements);
  if (next !== hover) bridge.hover(hover = next);
}
if (!shaped) {
  document.addEventListener("mousemove", e => hit(e.target));
  document.addEventListener("mouseleave", () => hit(null));
}
function layout() {
  if (!shaped) return;
  const boxes = [];
  for (const node of document.querySelectorAll(elements)) {
    if (node.hidden || !node.offsetWidth || !node.offsetHeight || getComputedStyle(node).visibility !== "visible") continue;
    if (node.matches(".pip-mascot") && ["off", "watching"].includes(state.mode)) continue;
    // Follow every positioned ancestor (including the centered row) up to
    // the fixed root. Layout offsets ignore the spring and peek transforms.
    let left = node.offsetLeft, top = node.offsetTop;
    for (let parent = node.offsetParent; parent; parent = parent.offsetParent) {
      left += parent.offsetLeft + parent.clientLeft - parent.scrollLeft;
      top += parent.offsetTop + parent.clientTop - parent.scrollTop;
    }
    const x = Math.max(0, left), y = Math.max(0, top);
    const width = Math.min(innerWidth, left + node.offsetWidth) - x;
    const height = Math.min(innerHeight, top + node.offsetHeight) - y;
    if (width > 0 && height > 0) boxes.push({ x, y, width, height });
  }
  bridge.layout(boxes);
}
const resize = new ResizeObserver(layout);
for (const node of document.querySelectorAll(elements)) resize.observe(node);
window.addEventListener("resize", layout);
document.addEventListener("click", event => {
  if (event.target.closest(".pip-text") && state.mode === "offer") intent("toggleDetails")();
});

bridge.onPaint(view => {
  if (view.revision <= revision) return;
  ({ state, revision, settings } = view);
  chrome = view.chrome === true;
  if (typeof view.chrome === "boolean") watch.hidden = chrome;
  document.body.classList.toggle("chrome", chrome);
  document.body.classList.toggle("still", !settings.motion);
  for (const render of listeners) render(state);
  const pill = document.querySelector(".pip-pill");
  const hint = pill.querySelector(".pip-hint");
  if (hint && !bridge.mac) hint.textContent = hint.textContent.replaceAll("⌥", "Alt ");
  if (hint && (chrome || !settings.shortcuts)) hint.hidden = true;
  if (chrome && state.mode === "offer") {
    const accept = pill.querySelector('[data-action="accept"]');
    accept.textContent = state.detailsOpen ? "Approve" : "Review";
    accept.disabled = state.detailsOpen && !state.canApprove;
  }
  if (state.mode === "confirm_send") {
    pill.querySelector('[data-action="confirm_send"]')?.remove();
    pill.querySelector(".pip-text").textContent = "Mock draft · Nothing sent";
    pill.querySelector(".pip-sub")?.remove();
  }
  if (state.mode === "done") pill.querySelector(".pip-text").textContent =
    state.receipt.case_id + (chrome ? " · Saved in Chrome" : "");
  if (state.mode === "undone") pill.querySelector(".pip-text").textContent = "Simulation undone";
  if (!shaped && !pill.matches(":hover") && !watch.matches(":hover")) hit(null);
  layout();
  bridge.painted?.(revision);
});
layout();
