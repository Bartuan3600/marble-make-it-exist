import { mountPip } from "../desktop/pip-ui.mjs";
import { initialState } from "../desktop/pill-state.mjs";

const bridge = window.pipOverlay;
let state = initialState();
let revision = 0;
let settings = {};
const listeners = new Set();
const intent = name => () => bridge.action(name, revision);

mountPip({
  getState: () => state,
  subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn); },
  toggleWatching: intent("toggleWatching"), toggleDetails: intent("toggleDetails"),
  openDetails: () => { if (settings.hover) intent("openDetails")(); }, waveOff: intent("waveOff"),
  accept: intent("accept"), undo: intent("undo"),
  confirmSend: yes => { if (!yes) intent("keepDraft")(); },
}, { listenKeys: false });

const watch = document.querySelector(".pip-watch");
watch.title = "MOCK_MODE=true · Only watches replies you open in this practice desk";
const elements = ".pip-watch, .pip-mascot, .pip-pill, .pip-card";
let hover = false;
function hit(target) {
  const next = !!target?.closest(elements);
  if (next !== hover) bridge.hover(hover = next);
}
if (!bridge.windows) {
  document.addEventListener("mousemove", e => hit(e.target));
  document.addEventListener("mouseleave", () => hit(null));
}
function layout() {
  if (!bridge.windows) return;
  const boxes = [];
  for (const node of document.querySelectorAll(elements)) {
    if (node.hidden || (node.matches(".pip-mascot") && ["off","watching"].includes(state.mode))) continue;
    // Ignore grow/peek transforms. Use the resting geometry throughout the animation.
    const dock = node.closest(".pip-dock");
    const box = node.getBoundingClientRect();
    const x = Math.max(0, Math.floor(dock ? dock.getBoundingClientRect().x + node.offsetLeft : box.left));
    const y = Math.max(0, Math.floor(dock ? dock.getBoundingClientRect().y + node.offsetTop : box.top));
    const width = Math.min(innerWidth - x, node.offsetWidth + 1);
    const height = Math.min(innerHeight - y, node.offsetHeight + 1);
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
  document.body.classList.toggle("still", !settings.motion);
  for (const render of listeners) render(state);
  const pill = document.querySelector(".pip-pill");
  const hint = pill.querySelector(".pip-hint");
  if (hint && !bridge.mac) hint.textContent = hint.textContent.replaceAll("⌥", "Alt ");
  if (hint && !settings.shortcuts) hint.hidden = true;
  if (state.mode === "confirm_send") {
    pill.querySelector('[data-action="confirm_send"]')?.remove();
    pill.querySelector(".pip-text").textContent = "Mock draft · Nothing sent";
    pill.querySelector(".pip-sub")?.remove();
  }
  if (state.mode === "done") pill.querySelector(".pip-text").textContent = state.receipt.case_id;
  if (state.mode === "undone") pill.querySelector(".pip-text").textContent = "Simulation undone";
  if (!bridge.windows && !pill.matches(":hover") && !watch.matches(":hover")) hit(null);
  layout();
});
layout();
