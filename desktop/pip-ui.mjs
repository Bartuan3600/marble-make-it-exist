// DOM renderer for the Pip desktop pill. All behavior lives in pill-state.mjs; this only paints
// pillView()/cardView() and forwards clicks, hover and keys to the controller.
import { pillView, cardView } from "./pill-state.mjs";

const HOVER_OPEN_MS = 300;

function el(doc, tag, cls, text) {
  const n = doc.createElement(tag);
  if (cls) n.className = cls;
  if (text != null) n.textContent = text;
  return n;
}

const SVG_NS = "http://www.w3.org/2000/svg";
/** SVG element via createElementNS (safe DOM, no innerHTML). Attrs are plain strings. */
function svg(doc, tag, attrs = {}, cls = "") {
  const n = doc.createElementNS ? doc.createElementNS(SVG_NS, tag) : doc.createElement(tag);
  if (cls) n.setAttribute("class", cls);
  for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, String(v));
  return n;
}
const add = (parent, ...kids) => { parent.append(...kids); return parent; };

let mascotSeq = 0;

/**
 * German Shepherd Pip: tall upright ears (behind the head), ball ball head, eyes, nose, and two accessories
 * (Lupe over the right eye, Brille over both eyes) that CSS shows per [data-mascot] state. 56x56 viewBox = 56 px.
 */
function buildMascot(doc) {
  const uid = "pip-m" + ++mascotSeq;
  const mascot = el(doc, "div", "pip-mascot");
  mascot.title = "Pip";

  // Ears: base hidden inside the head disc, rounded tip ~19 px above it, broad base, convex outer edge, dark inner hollow.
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

  const eyeL = el(doc, "span", "eye l");
  const eyeR = el(doc, "span", "eye r");
  const nose = el(doc, "span", "nose");

  // Accessories live in one overlay above the eyes.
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
  const sheen = svg(doc, "rect", { x: 20, y: 6, width: 5, height: 28, fill: "#ffffff", opacity: ".7", transform: "rotate(28 38 20)" }, "sheen");
  const sheenClip = svg(doc, "g", { "clip-path": "url(#" + uid + "-lens)" });
  sheenClip.append(sheen);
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

  // face layer: eyes, nose and accessories move together (parallax head turns)
  const face = el(doc, "div", "pip-face");
  face.append(eyeL, eyeR, nose, gear);
  // body layer: head disc, ears, face. State animations (idle/offer/working/done) run here,
  // while the outer .pip-mascot only carries visibility + the spring-driven salto. Layers never fight.
  const body = el(doc, "div", "pip-body");
  body.append(ears, face);
  mascot.append(body);
  return mascot;
}

/** One Trust Card band: micro-label + content nodes. */
function band(doc, cls, label, ...kids) {
  const b = el(doc, "div", "band " + cls);
  b.append(el(doc, "div", "lbl", label), ...kids);
  return b;
}

/**
 * Paints one watch switch + one mascot pill for a controller (desktop pill-state or browser pip-browser).
 * listenKeys:false lets the host route keydown itself (the browser desk does, to tell typing from shortcuts).
 */
export function mountPip(controller, { doc = document, win = window, root = doc.body, listenKeys = true } = {}) {
  const watch = el(doc, "button", "pip-watch");
  watch.type = "button";
  watch.setAttribute("role", "switch");
  const watchLabel = el(doc, "span", "label");
  watch.append(watchLabel, el(doc, "span", "track"));
  watch.addEventListener("click", () => controller.toggleWatching());

  const dock = el(doc, "div", "pip-dock");
  dock.setAttribute("aria-live", "polite");
  const card = el(doc, "div", "pip-card");
  const row = el(doc, "div", "pip-row");
  const mascot = buildMascot(doc);
  const pill = el(doc, "div", "pip-pill");
  row.append(mascot, pill);
  dock.append(card, row);
  watch.setAttribute("data-pip-ui", "1");
  dock.setAttribute("data-pip-ui", "1");
  root.append(watch, dock);

  let hoverTimer = null;
  const startHover = () => { clearTimeout(hoverTimer); hoverTimer = setTimeout(() => controller.openDetails(), HOVER_OPEN_MS); };
  const stopHover = () => clearTimeout(hoverTimer);
  pill.addEventListener("mouseenter", startHover);
  mascot.addEventListener("mouseenter", startHover);
  pill.addEventListener("mouseleave", stopHover);
  mascot.addEventListener("mouseleave", stopHover);
  mascot.addEventListener("click", () => controller.toggleDetails());

  const clickActions = {
    accept: () => controller.accept(),
    wave_off: () => controller.waveOff(),
    confirm_send: () => controller.confirmSend(true), // explicit button click = explicit consent
    keep_draft: () => controller.confirmSend(false),
    undo: () => controller.undo(),
  };

  // --- Eyes follow the cursor (subtle nose/accessory micro-parallax); the head stays free for wiggle/tilt. ---
  const canListenPointer = typeof win.addEventListener === "function";
  const reducedMotion = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  let lookX = 0, lookY = 0, lookTX = 0, lookTY = 0, lookRaf = 0;
  const raf = typeof win.requestAnimationFrame === "function" ? win.requestAnimationFrame.bind(win) : (fn) => setTimeout(fn, 16);
  const caf = typeof win.cancelAnimationFrame === "function" ? win.cancelAnimationFrame.bind(win) : clearTimeout;
  function applyLook() {
    mascot.style.setProperty("--pip-look-x", lookX.toFixed(3));
    mascot.style.setProperty("--pip-look-y", lookY.toFixed(3));
  }
  function lookTick() {
    lookRaf = 0;
    lookX += (lookTX - lookX) * 0.18;
    lookY += (lookTY - lookY) * 0.18;
    if (Math.abs(lookTX - lookX) < 0.004 && Math.abs(lookTY - lookY) < 0.004) { lookX = lookTX; lookY = lookTY; }
    applyLook();
    if (lookX !== lookTX || lookY !== lookTY) lookRaf = raf(lookTick);
  }
  function setLook(x, y) {
    lookTX = x; lookTY = y;
    if (!lookRaf && (lookX !== x || lookY !== y)) lookRaf = raf(lookTick);
  }
  const resetLook = () => setLook(0, 0);
  const onPointerMove = (e) => {
    const m = dock.dataset.mascot;
    if (!controller.getState().watching || m === "hidden" || m === "sleeping" || m === "sinking" || reducedMotion() || !mascot.getBoundingClientRect) { resetLook(); return; }
    const r = mascot.getBoundingClientRect();
    if (!r.width) { resetLook(); return; }
    const dx = e.clientX - (r.left + r.width / 2);
    const dy = e.clientY - (r.top + r.height / 2);
    const dist = Math.hypot(dx, dy);
    if (!dist) { resetLook(); return; }
    const k = Math.min(1, dist / 260); // full deflection once the cursor is ~260 px away
    const a = Math.atan2(dy, dx);
    setLook(Math.cos(a) * k, Math.sin(a) * k);
  };
  const onPointerOut = (e) => { if (!e.relatedTarget) resetLook(); };
  if (canListenPointer) {
    win.addEventListener("pointermove", onPointerMove, { passive: true });
    win.addEventListener("pointerleave", resetLook);
    win.addEventListener("blur", resetLook);
    doc.addEventListener("pointerout", onPointerOut);
  }

  const onKey = (e) => {
    if (e.target && e.target.closest && e.target.closest(".pip-card input")) return; // typing a note
    controller.handleKey(e);
  };
  if (listenKeys) win.addEventListener("keydown", onKey, true);

  let lastFadeKey = "";
  // --- Salto: switching Watch OFF -> ON makes Pip swing up out of the bottom edge with a full flip. ---
  let prevWatching = Boolean(controller.getState().watching);
  const springs = createSaltoSprings(mascot, win);

  function render(s) {
    const v = pillView(s);
    const c = cardView(s);
    watch.setAttribute("aria-checked", String(s.watching));
    watchLabel.textContent = "Pip · Watch " + (s.watching ? "ON" : "OFF");
    dock.dataset.mascot = v.mascot;
    dock.dataset.mode = s.mode;
    if (!prevWatching && s.watching) springs.launch();
    else if (prevWatching && !s.watching) springs.sink();
    prevWatching = Boolean(s.watching);

    pill.hidden = !v.visible;
    pill.replaceChildren();
    if (v.visible) {
      pill.append(el(doc, "span", "pip-text", v.text));
      if (v.progress !== null || s.mode === "running") {
        const bar = el(doc, "span", "pip-progress" + (v.progress === null ? " indeterminate" : ""));
        const fill = el(doc, "i");
        if (v.progress !== null) fill.style.width = Math.round(v.progress * 100) + "%";
        bar.append(fill);
        pill.append(bar);
      }
      if (v.sub) pill.append(el(doc, "span", "pip-sub", v.sub));
      for (const b of v.buttons) {
        const btn = el(doc, "button", "pip-btn" + (b.primary ? " primary" : ""), b.label);
        btn.type = "button";
        btn.dataset.action = b.id;
        btn.addEventListener("click", () => clickActions[b.id] && clickActions[b.id]());
        pill.append(btn);
      }
      if (v.hint) pill.append(el(doc, "span", "pip-hint", v.hint));
      if (v.badge) pill.append(el(doc, "span", "pip-badge", v.badge));
    }
    const fadeKey = v.fading ? s.mode + ":" + v.text : "";
    pill.classList.toggle("fading", v.fading);
    if (fadeKey && fadeKey !== lastFadeKey) { pill.style.animation = "none"; void pill.offsetWidth; pill.style.animation = ""; }
    lastFadeKey = fadeKey;

    card.hidden = !c.open;
    card.replaceChildren();
    if (c.open) {
      // Soft Ambient Trust Card: three scannable bands — WHAT / WHY (+ quote) / SOURCE.
      const what = band(doc, "what", "WHAT");
      for (const line of c.what) what.append(el(doc, "div", "main", line));
      if (c.steps.length && s.mode !== "offer") {
        const ol = el(doc, "ol");
        for (const st of c.steps) { const li = el(doc, "li", null, st.label); li.dataset.status = st.status; ol.append(li); }
        what.append(ol);
      }
      card.append(what);
      if (c.why || c.quote) {
        const why = band(doc, "why", "WHY");
        if (c.why) why.append(el(doc, "div", "main", c.why));
        if (c.quote) why.append(el(doc, "blockquote", null, "“" + c.quote + "”"));
        card.append(why);
      }
      const src = band(doc, "last", "SOURCE");
      if (c.note) src.append(el(doc, "div", "src", "Note: " + c.note));
      src.append(el(doc, "div", "src", c.source));
      card.append(src);
      if (c.noteEditing) {
        const input = el(doc, "input");
        input.placeholder = "Add a note, e.g. mention the 5% late fee";
        input.addEventListener("keydown", (e) => {
          if (e.key === "Enter") controller.addNote(input.value);
          if (e.key === "Escape") controller.addNote("");
          e.stopPropagation();
        });
        src.append(input);
        setTimeout(() => input.focus(), 0);
      }
    }
  }

  const unsub = controller.subscribe(render);
  render(controller.getState());
  return {
    watch, dock, pill, card,
    destroy() {
      unsub(); clearTimeout(hoverTimer);
      if (canListenPointer) {
        win.removeEventListener("pointermove", onPointerMove);
        win.removeEventListener("pointerleave", resetLook);
        win.removeEventListener("blur", resetLook);
        doc.removeEventListener("pointerout", onPointerOut);
      }
      if (lookRaf) caf(lookRaf); springs.stop(); if (listenKeys) win.removeEventListener("keydown", onKey, true); watch.remove(); dock.remove(); },
  };
}

/* ---------------------------------------------------------------------------------------------
 * Spring physics after WWDC23 "Animate with springs" (session 10158).
 * Springs are parameterized by perceptual duration + bounce (Apple's conversion, mass = 1):
 *   stiffness = (2*pi / duration)^2
 *   damping   = (1 - bounce) * 4*pi / duration            (bounce >= 0)
 *   damping   = 4*pi / (duration * (1 + bounce))          (bounce < 0)
 * Presets: smooth (bounce 0), snappy (bounce ~0.15), bouncy (bounce ~0.3).
 * The solver integrates position + velocity, so retargeting mid-flight keeps the current velocity
 * (interruptible), and settling is a gradual tail instead of a hard stop.
 * ------------------------------------------------------------------------------------------- */
export const SPRING = Object.freeze({
  smooth: { duration: 0.5, bounce: 0 },
  snappy: { duration: 0.4, bounce: 0.15 },
  bouncy: { duration: 0.55, bounce: 0.3 },
});

export function springParams(duration, bounce) {
  const stiffness = (2 * Math.PI / duration) ** 2;
  const damping = bounce >= 0 ? ((1 - bounce) * 4 * Math.PI) / duration : (4 * Math.PI) / (duration * (1 + bounce));
  return { mass: 1, stiffness, damping };
}

/** One scalar damped spring: x, v integrated with fixed sub-steps. */
export function createSpring(preset, x = 0) {
  const { stiffness: k, damping: c } = springParams(preset.duration, preset.bounce);
  return { x, v: 0, target: x, k, c };
}
export function stepSpring(sp, dt) {
  const steps = Math.max(1, Math.ceil(dt / 0.004));
  const h = dt / steps;
  for (let i = 0; i < steps; i++) {
    const a = -sp.k * (sp.x - sp.target) - sp.c * sp.v;
    sp.v += a * h;
    sp.x += sp.v * h;
  }
  return sp;
}
const springSettled = (sp, eps, veps) => Math.abs(sp.x - sp.target) < eps && Math.abs(sp.v) < veps;

/**
 * Salto on Watch OFF -> ON, driven by springs on the outer .pip-mascot (CSS vars --pip-sp-*).
 * launch(): y starts +66 px (below the edge), rotation at -360 deg, both spring toward 0 with an upward
 * impulse; squash & stretch follows vertical velocity. Because the springs settle continuously to
 * exactly the resting pose, handing back to the standard state animation never jumps, and toggling
 * OFF or a new state mid-salto retargets while keeping velocity.
 */
export function createSaltoSprings(mascot, win) {
  const canRaf = typeof win.requestAnimationFrame === "function" && mascot.style && typeof mascot.style.setProperty === "function";
  const reduced = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  const y = createSpring(SPRING.bouncy);
  const rot = createSpring({ duration: 0.62, bounce: 0.12 });
  let rafId = 0, last = 0, active = false;

  const write = () => {
    const stretch = Math.max(-0.12, Math.min(0.12, -y.v / 2600)); // rising fast -> taller, falling -> squashed
    mascot.style.setProperty("--pip-sp-y", y.x.toFixed(2) + "px");
    mascot.style.setProperty("--pip-sp-rot", rot.x.toFixed(2) + "deg");
    mascot.style.setProperty("--pip-sp-sx", (1 - stretch * 0.8).toFixed(4));
    mascot.style.setProperty("--pip-sp-sy", (1 + stretch).toFixed(4));
    mascot.style.setProperty("--pip-sp-amp", Math.max(0, Math.min(1, 1 - Math.abs(rot.x) / 240)).toFixed(3));
  };
  const clear = () => {
    active = false;
    mascot.classList.remove("pip-salto");
    if (typeof mascot.style.removeProperty === "function") for (const p of ["--pip-sp-y", "--pip-sp-rot", "--pip-sp-sx", "--pip-sp-sy", "--pip-sp-amp"]) mascot.style.removeProperty(p);
  };
  const tick = (t) => {
    rafId = 0;
    const dt = Math.min(0.05, Math.max(0.001, (t - last) / 1000 || 0.016));
    last = t;
    stepSpring(y, dt); stepSpring(rot, dt);
    write();
    if (springSettled(y, 0.15, 2) && springSettled(rot, 0.1, 2)) { clear(); return; }
    rafId = win.requestAnimationFrame(tick);
  };
  const run = () => { if (!rafId) { last = (win.performance && win.performance.now) ? win.performance.now() : Date.now(); rafId = win.requestAnimationFrame(tick); } };

  return {
    launch() {
      if (!canRaf || reduced()) return; // reduced motion / no rAF: no flip, standard animation only
      const rested = !active;
      active = true;
      mascot.classList.add("pip-salto");
      if (rested) { y.x = 66; rot.x = -360; }
      y.target = 0; rot.target = 0;
      y.v = Math.min(y.v, 0) - 420; // upward impulse (px/s), keeps any existing velocity
      rot.v = Math.max(rot.v, 0) + 900; // deg/s spin toward 0
      write();
      run();
    },
    sink() {
      if (!active) return;
      // Watch turned OFF mid-salto: glide back to rest with preserved velocity, visibility fades via CSS.
      y.target = 0; rot.target = 0;
      run();
    },
    stop() {
      if (rafId && typeof win.cancelAnimationFrame === "function") win.cancelAnimationFrame(rafId);
      rafId = 0;
    },
  };
}
