// German Shepherd Pip (Soft Ambient, variant 4). Same SVG geometry and palette as the desktop pill
// (feat/pip-soft-ambient-shepherd desktop/pip-ui.mjs); copied here so website/ stays standalone.
const SVG_NS = "http://www.w3.org/2000/svg";
function el(doc, tag, cls) { const n = doc.createElement(tag); if (cls) n.className = cls; return n; }
function svg(doc, tag, attrs = {}, cls = "") {
  const n = doc.createElementNS(SVG_NS, tag);
  if (cls) n.setAttribute("class", cls);
  for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, String(v));
  return n;
}
const add = (p, ...kids) => { p.append(...kids); return p; };
let seq = 0;

import { createMotionEngine } from "./motion.mjs";

/**
 * Attach the 60 fps spring engine (Jump-Flip Salto, slow Watch-OFF descent, Lupe / Brille fly-in, breathing, ear twitch and mouse eye-tracking)
 * to a .pip-stage / .pip-row / .pip-mascot trio. restOnSleep keeps a sleeping Pip visible (drooped ears) instead of sinking away.
 * Returns { state, watch, salto, invalidate, destroy }.
 */
export function attachLive({ dock, row, mascot, win = window, doc = document, watching = true, restOnSleep = false }) {
  let isWatching = Boolean(watching);
  const motion = createMotionEngine({ win, doc, dock, row, mascot, controller: { getState: () => ({ watching: isWatching }) }, restOnSleep });
  const reduced = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  const onMove = (e) => { if (reduced()) motion.pointerReset(); else motion.pointer(e.clientX, e.clientY); };
  const onReset = () => motion.pointerReset();
  win.addEventListener("pointermove", onMove, { passive: true });
  win.addEventListener("pointerleave", onReset);
  win.addEventListener("blur", onReset);
  motion.invalidate(); // start the loop now so resting mascots are drawn without a pointer move
  return {
    motion,
    state(next) { if (dock.dataset.mascot !== next) dock.dataset.mascot = next; motion.invalidate(); },
    watch(on) { on = Boolean(on); if (on === isWatching) return; isWatching = on; if (on) motion.launch(); else motion.sink(); motion.invalidate(); },
    salto() { motion.launch(); },
    invalidate() { motion.invalidate(); },
    destroy() { motion.stop(); win.removeEventListener("pointermove", onMove); win.removeEventListener("pointerleave", onReset); win.removeEventListener("blur", onReset); },
  };
}

export function buildMascot(doc = document) {
  const uid = "pipw" + ++seq;
  const mascot = el(doc, "div", "pip-mascot");
  mascot.setAttribute("aria-hidden", "true");
  const ears = svg(doc, "svg", { viewBox: "0 0 56 56", "aria-hidden": "true", focusable: "false" }, "pip-ears");
  for (const side of ["l", "r"]) {
    const ear = svg(doc, "g", {}, "ear " + side);
    const shape = svg(doc, "g", side === "r" ? { transform: "translate(56 0) scale(-1 1)" } : {});
    add(shape,
      svg(doc, "path", { d: "M3.5 19 C-0.5 9 1.5 -6 8.5 -20 C10.5 -22.5 13.5 -20 14.5 -17 C16.5 -9 21 -1.5 27 6.5 Z", fill: "#b08734", stroke: "#3b2d03", "stroke-width": 2.4, "stroke-linejoin": "round" }, "ear-out"),
      svg(doc, "path", { d: "M8.5 9 C6.5 0 8 -9 10.5 -14.5 C13 -8.5 17 -3 21 2.5 C17 4.5 12.5 7 8.5 9 Z", fill: "#6b4e08" }, "ear-in"),
      svg(doc, "path", { d: "M10.5 -4 C10.5 -8 11 -10.5 11.8 -12.5", fill: "none", stroke: "#f4d36b", "stroke-width": 1.3, "stroke-linecap": "round", opacity: ".7" }, "ear-hi"));
    ear.append(shape);
    ears.append(ear);
  }
  const gear = svg(doc, "svg", { viewBox: "0 0 56 56", "aria-hidden": "true", focusable: "false" }, "pip-gear");
  const defs = svg(doc, "defs");
  const brass = svg(doc, "linearGradient", { id: uid + "-brass", x1: 0, y1: 0, x2: 1, y2: 1 });
  add(brass, svg(doc, "stop", { offset: 0, "stop-color": "#f4d36b" }), svg(doc, "stop", { offset: ".45", "stop-color": "#d9b04a" }), svg(doc, "stop", { offset: 1, "stop-color": "#6b4e08" }));
  const glass = svg(doc, "linearGradient", { id: uid + "-glass", x1: 0, y1: 0, x2: 1, y2: 1 });
  add(glass, svg(doc, "stop", { offset: 0, "stop-color": "#ffffff", "stop-opacity": ".42" }), svg(doc, "stop", { offset: 1, "stop-color": "#f5efa6", "stop-opacity": ".10" }));
  const lensClip = svg(doc, "clipPath", { id: uid + "-lens" });
  lensClip.append(svg(doc, "circle", { cx: 38, cy: 20, r: 8.6 }));
  add(defs, brass, glass, lensClip);
  const lupe = svg(doc, "g", {}, "acc lupe");
  const lupeIn = svg(doc, "g", {}, "acc-in");
  const sheenClip = svg(doc, "g", { "clip-path": "url(#" + uid + "-lens)" });
  sheenClip.append(svg(doc, "rect", { x: 20, y: 6, width: 5, height: 28, fill: "#ffffff", opacity: ".7", transform: "rotate(28 38 20)" }, "sheen"));
  add(lupeIn,
    svg(doc, "line", { x1: 44.5, y1: 26.5, x2: 53, y2: 34.5, stroke: "#3b2d03", "stroke-width": 5.2, "stroke-linecap": "round" }),
    svg(doc, "line", { x1: 44.5, y1: 26.5, x2: 53, y2: 34.5, stroke: "url(#" + uid + "-brass)", "stroke-width": 2.6, "stroke-linecap": "round" }, "handle"),
    svg(doc, "circle", { cx: 38, cy: 20, r: 9.6, fill: "url(#" + uid + "-glass)", stroke: "#3b2d03", "stroke-width": 5 }),
    svg(doc, "circle", { cx: 38, cy: 20, r: 9.6, fill: "none", stroke: "url(#" + uid + "-brass)", "stroke-width": 2.6 }, "rim"),
    sheenClip,
    svg(doc, "path", { d: "M32.6 17.2 A6.2 6.2 0 0 1 36.2 13.9", fill: "none", stroke: "#fff", "stroke-width": 1.5, "stroke-linecap": "round", opacity: ".9" }, "glint"));
  lupe.append(lupeIn);
  const brille = svg(doc, "g", {}, "acc brille");
  const brilleIn = svg(doc, "g", {}, "acc-in");
  const frame = { fill: "rgba(244,211,107,.26)", stroke: "#3b2d03", "stroke-width": 2.3 };
  add(brilleIn,
    svg(doc, "path", { d: "M10.6 19 L3.8 16.6 M45.4 19 L52.2 16.6", fill: "none", stroke: "#3b2d03", "stroke-width": 1.9, "stroke-linecap": "round" }, "temples"),
    svg(doc, "path", { d: "M25.6 19.4 Q28 16.9 30.4 19.4", fill: "none", stroke: "#3b2d03", "stroke-width": 2, "stroke-linecap": "round" }, "bridge"),
    svg(doc, "circle", { cx: 18, cy: 20, r: 7.8, ...frame }, "lens"),
    svg(doc, "circle", { cx: 38, cy: 20, r: 7.8, ...frame }, "lens"),
    svg(doc, "path", { d: "M13.2 17.4 A5.6 5.6 0 0 1 16.6 14.9 M33.2 17.4 A5.6 5.6 0 0 1 36.6 14.9", fill: "none", stroke: "#fff", "stroke-width": 1.4, "stroke-linecap": "round", opacity: ".85" }, "glint"));
  brille.append(brilleIn);
  add(gear, defs, lupe, brille);
  const face = el(doc, "div", "pip-face");
  face.append(el(doc, "span", "eye l"), el(doc, "span", "eye r"), el(doc, "span", "nose"), gear);
  const body = el(doc, "div", "pip-body");
  body.append(ears, face);
  mascot.append(body);
  return mascot;
}

/** Clamp a pointer offset into -1..1 look values (pure; tested). */
export function lookFor(px, py, cx, cy, reach = 260) {
  const clamp = (v) => Math.max(-1, Math.min(1, v));
  return { x: +clamp((px - cx) / reach).toFixed(3), y: +clamp((py - cy) / reach).toFixed(3) };
}

/** Eyes follow the pointer for every mascot in the document (skipped with reduced motion). */
export function trackEyes(win = window, doc = document) {
  if (win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches) return () => {};
  let frame = 0, last = null;
  const apply = () => {
    frame = 0;
    for (const m of doc.querySelectorAll(".pip-mascot")) {
      const r = m.getBoundingClientRect();
      if (!r.width) continue;
      const look = lookFor(last.x, last.y, r.left + r.width / 2, r.top + r.height / 2);
      m.style.setProperty("--pip-look-x", String(look.x));
      m.style.setProperty("--pip-look-y", String(look.y));
    }
  };
  const onMove = (e) => { last = { x: e.clientX, y: e.clientY }; if (!frame) frame = win.requestAnimationFrame(apply); };
  win.addEventListener("pointermove", onMove, { passive: true });
  return () => win.removeEventListener("pointermove", onMove);
}
