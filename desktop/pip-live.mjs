// Live animated Pip for every page that is NOT the bottom-edge desktop dock: the same German Shepherd mascot and the same
// 60 fps spring motion engine as desktop/pip-ui.mjs (mouse eye-tracking, Jump-Flip Salto, slow descent, Lupe / Brille fly-in,
// breathing, ear twitch), attached to a plain host element. Needs desktop/pip.css (or an equivalent rescoped copy).
import { buildMascot, createMotionEngine } from "./pip-ui.mjs";

const el = (doc, tag, cls) => { const n = doc.createElement(tag); if (cls) n.className = cls; return n; };

/** Mascot state tokens understood by pip.css / the engine: idle (Normal) · peek (Lupe) · asking (Lupe) · working (Brille) · done · sleeping. */
export const LIVE_STATES = Object.freeze(["idle", "peek", "asking", "working", "done", "sleeping"]);

/**
 * Attach the spring engine to an existing dock / row / mascot trio (dock carries data-mascot, row is position:relative).
 * watching:false makes a bottom-edge dock sink out of sight; restOnSleep keeps a sleeping Pip visible and dozing.
 */
export function attachLivePip({ dock, row, mascot, doc = document, win = window, watching = true, restOnSleep = false }) {
  let isWatching = Boolean(watching);
  const controller = { getState: () => ({ watching: isWatching }) };
  const motion = createMotionEngine({ win, doc, dock, row, mascot, controller, restOnSleep });
  const reduced = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  const onMove = (e) => { if (reduced()) motion.pointerReset(); else motion.pointer(e.clientX, e.clientY); };
  const onReset = () => motion.pointerReset();
  const onOut = (e) => { if (!e.relatedTarget) motion.pointerReset(); };
  const can = typeof win.addEventListener === "function";
  if (can) {
    win.addEventListener("pointermove", onMove, { passive: true });
    win.addEventListener("pointerleave", onReset);
    win.addEventListener("blur", onReset);
    doc.addEventListener("pointerout", onOut);
  }
  let prevState = dock.dataset.mascot;
  motion.invalidate(); // start the loop now: resting mascots (sleeping, idle) must be drawn without waiting for a pointer move
  return {
    motion,
    /** Switch the mascot state (accessory + motion change spring-blended; nothing jumps). */
    state(next) { if (next === prevState) return; prevState = next; dock.dataset.mascot = next; motion.invalidate(); },
    /** Watch OFF -> ON: Jump-Flip Salto up out of the edge. ON -> OFF: slow descent. */
    watch(on) {
      on = Boolean(on);
      if (on === isWatching) return;
      isWatching = on;
      if (on) motion.launch(); else motion.sink();
      motion.invalidate();
    },
    /** A one-off Jump-Flip Salto (Pip approves / acts / lands). */
    salto() { motion.launch(); },
    invalidate() { motion.invalidate(); },
    destroy() {
      motion.stop();
      if (can) {
        win.removeEventListener("pointermove", onMove);
        win.removeEventListener("pointerleave", onReset);
        win.removeEventListener("blur", onReset);
        doc.removeEventListener("pointerout", onOut);
      }
    },
  };
}

/** Build a live Pip inside `host` (inline dock, not fixed to the screen edge). Returns { dock, row, mascot, ...attach controls, remove() }. */
export function mountLivePip(host, { doc = document, win = window, state = "idle", watching = true, restOnSleep = true, label = "Pip, the German Shepherd", className = "", dockClass = "pip-dock pip-inline" } = {}) {
  const dock = el(doc, "div", dockClass + (className ? " " + className : ""));
  dock.dataset.mascot = state;
  const row = el(doc, "div", "pip-row");
  const mascot = buildMascot(doc);
  mascot.setAttribute("role", "img");
  mascot.setAttribute("aria-label", label);
  row.append(mascot);
  dock.append(row);
  host.append(dock);
  const live = attachLivePip({ dock, row, mascot, doc, win, watching, restOnSleep });
  return { ...live, dock, row, mascot, remove() { live.destroy(); dock.remove(); } };
}
