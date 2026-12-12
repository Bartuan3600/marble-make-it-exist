// DOM renderer for the Pip desktop pill. All behavior lives in pill-state.mjs; this only paints
// pillView()/cardView() and forwards clicks, hover and keys to the controller.
import { pillView, cardView, notesView, panelView } from "./pill-state.mjs";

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
export function buildMascot(doc) {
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
  const notes = el(doc, "div", "pip-notes");
  dock.append(card, notes, row);
  watch.setAttribute("data-pip-ui", "1");
  dock.setAttribute("data-pip-ui", "1");
  // Quiet tools next to the watch switch: History (what Pip chose NOT to bother you with) and Routines.
  const tools = el(doc, "div", "pip-tools");
  const historyBtn = el(doc, "button", "pip-tool", "History");
  historyBtn.type = "button";
  historyBtn.dataset.panel = "history";
  const routinesBtn = el(doc, "button", "pip-tool", "Routines");
  routinesBtn.type = "button";
  routinesBtn.dataset.panel = "routines";
  historyBtn.addEventListener("click", () => controller.togglePanel && controller.togglePanel("history"));
  routinesBtn.addEventListener("click", () => controller.togglePanel && controller.togglePanel("routines"));
  tools.append(historyBtn, routinesBtn);
  const panel = el(doc, "div", "pip-panel");
  tools.setAttribute("data-pip-ui", "1");
  panel.setAttribute("data-pip-ui", "1");
  const hasPanels = typeof controller.togglePanel === "function";
  root.append(watch, ...(hasPanels ? [tools, panel] : []), dock);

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
  const clickChoice = (index) => controller.choose && controller.choose(index);

  const canListenPointer = typeof win.addEventListener === "function";

  const onKey = (e) => {
    if (e.target && e.target.closest && e.target.closest(".pip-card input")) return; // typing a note
    controller.handleKey(e);
  };
  if (listenKeys) win.addEventListener("keydown", onKey, true);

  let lastFadeKey = "";
  // --- Salto: switching Watch OFF -> ON makes Pip swing up out of the bottom edge with a full flip. ---
  let prevWatching = Boolean(controller.getState().watching);
  const motion = createMotionEngine({ win, doc, dock, row, mascot, controller });
  const reducedMotion = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  const onPointerMove = (e) => {
    if (reducedMotion()) { motion.pointerReset(); return; }
    motion.pointer(e.clientX, e.clientY); // only stores the pointer; the anchor is measured from the static row in the loop
  };
  const onPointerOut = (e) => { if (!e.relatedTarget) motion.pointerReset(); };
  const onPointerReset = () => motion.pointerReset();
  if (canListenPointer) {
    win.addEventListener("pointermove", onPointerMove, { passive: true });
    win.addEventListener("pointerleave", onPointerReset);
    win.addEventListener("blur", onPointerReset);
    doc.addEventListener("pointerout", onPointerOut);
  }

  function render(s) {
    const v = pillView(s);
    const c = cardView(s);
    watch.setAttribute("aria-checked", String(s.watching));
    watchLabel.textContent = "Pip · Watch " + (s.watching ? "ON" : "OFF");
    dock.dataset.mascot = v.mascot;
    dock.dataset.mode = s.mode;
    if (!prevWatching && s.watching) motion.launch();
    else if (prevWatching && !s.watching) motion.sink();
    motion.invalidate();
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
      for (const ch of v.choices || []) { // medium-sure question: the safe default and its alternatives
        const btn = el(doc, "button", "pip-btn pip-choice" + (ch.primary ? " primary" : ""), ch.label);
        btn.type = "button";
        btn.dataset.action = "choose";
        btn.dataset.index = String(ch.index);
        btn.addEventListener("click", () => clickChoice(ch.index));
        pill.append(btn);
      }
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

    // quiet notes: "Learned: … · Undo", "Done: … · Undo" (one muted line each, no pop-up, no mascot peek)
    notes.replaceChildren();
    for (const n of notesView(s)) {
      const line = el(doc, "div", "pip-note");
      line.dataset.kind = n.kind;
      line.append(el(doc, "span", "pip-note-text", n.text));
      if (n.undo) {
        const u = el(doc, "button", "pip-note-undo", "· " + n.undo);
        u.type = "button";
        u.dataset.action = "undo_note";
        u.addEventListener("click", () => controller.undoNote(n.id));
        line.append(u);
      }
      notes.append(line);
    }
    notes.hidden = !notesView(s).length;

    if (hasPanels) renderPanel(s);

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
      if (c.note) src.append(el(doc, "div", "src", "Your note: " + c.note));
      src.append(el(doc, "div", "src", c.source));
      card.append(src);
      if (c.noteEditing) {
        const input = el(doc, "input");
        input.placeholder = "Tell Pip what to change, e.g. set it for Wednesday";
        input.addEventListener("keydown", (e) => {
          if (e.key === "Enter") controller.addNote(input.value);
          if (e.key === "Escape") controller.addNote("");
          e.stopPropagation();
        });
        src.append(input);
        if (controller.speechAvailable) { // optional voice input; typing always works
          const mic = el(doc, "button", "pip-btn pip-mic", c.listening ? "Listening… stop" : "Speak");
          mic.type = "button";
          mic.dataset.action = "speak";
          mic.addEventListener("click", () => (c.listening ? controller.stopListening() : controller.startListening()));
          src.append(mic);
        }
        setTimeout(() => input.focus && input.focus(), 0);
      } else if (c.listening) src.append(el(doc, "div", "src", "Listening…"));
    }
  }

  function renderPanel(s) {
    const pv = panelView(s);
    historyBtn.setAttribute("aria-pressed", String(s.panel === "history"));
    routinesBtn.setAttribute("aria-pressed", String(s.panel === "routines"));
    historyBtn.textContent = "History" + ((s.history || []).length ? " (" + s.history.length + ")" : "");
    panel.hidden = !pv.open;
    panel.replaceChildren();
    if (!pv.open) return;
    const head = el(doc, "div", "pip-panel-head");
    head.append(el(doc, "b", null, pv.tab === "history" ? "History" : "Routines"));
    const close = el(doc, "button", "pip-note-undo", "Close");
    close.type = "button";
    close.dataset.action = "close_panel";
    close.addEventListener("click", () => controller.closePanel && controller.closePanel());
    head.append(close);
    panel.append(head);
    if (pv.tab === "history") {
      if (pv.empty) panel.append(el(doc, "div", "pip-empty", "Nothing yet. Pip logs here when it chooses to stay quiet."));
      for (const h of pv.history) {
        const row = el(doc, "div", "pip-hist");
        row.dataset.kind = h.kind;
        row.append(el(doc, "span", null, h.text));
        panel.append(row);
      }
      return;
    }
    if (pv.source === "mock") panel.append(el(doc, "div", "pip-empty", "Offline demo data (mock)."));
    if (pv.empty) panel.append(el(doc, "div", "pip-empty", "No routines yet."));
    for (const r of pv.routines) {
      const rc = el(doc, "div", "pip-routine");
      rc.dataset.routine = r.id;
      const title = el(doc, "div", "pip-routine-title", r.title);
      if (r.badge) title.append(el(doc, "span", "pip-badge", r.badge));
      rc.append(title);
      for (const rule of r.rules) rc.append(el(doc, "div", "pip-rule", rule));
      rc.append(el(doc, "div", "src", r.summary));
      for (const l of r.learned) {
        const lr = el(doc, "div", "pip-learned");
        lr.append(el(doc, "span", null, "Learned: " + l.name + (l.pending ? " (new)" : "")));
        const act = (label, fn, id) => {
          const b = el(doc, "button", "pip-note-undo", "· " + label);
          b.type = "button";
          b.dataset.action = id;
          b.addEventListener("click", fn);
          lr.append(b);
        };
        if (l.pending) act("Keep", () => controller.confirmLearning(l.id), "confirm_learning");
        act("Undo", () => controller.undoLearning(l.id), "undo_learning");
        rc.append(lr);
      }
      if (r.deletable) {
        const del = el(doc, "button", "pip-btn", "Delete");
        del.type = "button";
        del.dataset.action = "delete_routine";
        del.addEventListener("click", () => controller.deleteRoutine(r.id));
        rc.append(del);
      }
      panel.append(rc);
    }
  }



  const unsub = controller.subscribe(render);
  render(controller.getState());
  return {
    watch, dock, pill, card, notes, panel, tools,
    destroy() {
      unsub(); clearTimeout(hoverTimer);
      if (canListenPointer) {
        win.removeEventListener("pointermove", onPointerMove);
        win.removeEventListener("pointerleave", onPointerReset);
        win.removeEventListener("blur", onPointerReset);
        doc.removeEventListener("pointerout", onPointerOut);
      }
      motion.stop(); if (listenKeys) win.removeEventListener("keydown", onKey, true); watch.remove(); tools.remove(); panel.remove(); dock.remove(); },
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


/* ---------------------------------------------------------------------------------------------
 * Unified motion loop (WWDC23 10158 springs): ONE requestAnimationFrame loop drives the salto
 * springs, the procedural state motion (head turns, tilts, bobs, wiggles, ear motion) and the
 * cursor eye-tracking. Every layer is written once per frame as an inline transform, so nothing
 * fights a CSS transition or keyframe. State changes only move spring targets/amplitudes, so
 * switching states or bouncing during the salto blends with continuous position and velocity.
 * ------------------------------------------------------------------------------------------- */
export function createMotionEngine({ win, doc, dock, row, mascot, controller, restOnSleep = false }) {
  const body = mascot.querySelector(".pip-body");
  const face = mascot.querySelector(".pip-face");
  const earL = mascot.querySelector(".ear.l");
  const earR = mascot.querySelector(".ear.r");
  const eyes = [...mascot.querySelectorAll(".eye")];
  const canRun = typeof win.requestAnimationFrame === "function" && mascot.style && typeof mascot.style.setProperty === "function" && body && face;
  const reduced = () => Boolean(win.matchMedia && win.matchMedia("(prefers-reduced-motion: reduce)").matches);
  const now = () => (win.performance && win.performance.now ? win.performance.now() : Date.now());

  // springs
  const sy = createSpring({ duration: 0.66, bounce: 0.32 });    // salto vertical (bouncy landing)
  const srot = createSpring({ duration: 0.68, bounce: 0.08 });   // salto spin (~0.7 s, easy to follow)
  const tilt = createSpring(SPRING.snappy);                      // head tilt (deg)
  const bob = createSpring(SPRING.smooth);                       // vertical bob (px)
  const sway = createSpring(SPRING.smooth);                      // horizontal sway (px)
  const ex = createSpring({ duration: 0.16, bounce: 0 });        // eye tracking x
  const ey = createSpring({ duration: 0.16, bounce: 0 });        // eye tracking y
  const amp = {};                                                // per-state blend weights 0..1
  const ampSpring = (k) => (amp[k] ||= createSpring({ duration: 0.45, bounce: 0 }));
  const earPerk = createSpring(SPRING.bouncy);
  // accessories: Lupe / Brille fly off or spring up from below (interruptible springs)
  const lupeEl = mascot.querySelector(".acc.lupe");
  const brilleEl = mascot.querySelector(".acc.brille");
  const mkAcc = (elm, dir) => ({ elm, dir, on: false, delay: 0, wasVisible: false,
    x: createSpring({ duration: 0.36, bounce: 0 }), y: createSpring({ duration: 0.36, bounce: 0 }),
    r: createSpring({ duration: 0.36, bounce: 0 }), s: createSpring({ duration: 0.36, bounce: 0 }), o: createSpring({ duration: 0.3, bounce: 0 }) });
  const accs = [mkAcc(lupeEl, 1), mkAcc(brilleEl, -1)];
  const setAcc = (a, preset) => { for (const k of ["x", "y", "r", "s"]) setSpring(a[k], preset.duration, preset.bounce); };
  for (const a of accs) { a.y.x = 26; a.s.x = 0.65; a.o.x = 0; }

  let rafId = 0, last = 0, t0 = now(), dead = false, saltoActive = false;
  let descend = false; // going down (Watch OFF / hidden): slow critically damped sink driven by sy
  const SINK_Y = 76;
  const op = createSpring({ duration: 0.8, bounce: 0 });
  const setSpring = (sp, duration, bounce) => { const { stiffness, damping } = springParams(duration, bounce); sp.k = stiffness; sp.c = damping; };
  const SALTO_Y = { duration: 0.66, bounce: 0.32 };
  // restOnSleep (inline mascots on pages, not the bottom-edge dock): "sleeping" is a visible doze (drooped ears, closed eyes) instead of sinking out of sight.
  const isDown = () => { const m = dock.dataset.mascot; return (!restOnSleep && (!controller.getState().watching || m === "sleeping")) || m === "hidden" || m === "sinking"; };
  let ptr = null, ptrAt = -1e9, hover = false;
  let anchor = null, anchorDirty = true;

  const invalidate = () => { anchorDirty = true; wake(); };
  /** Resting centre of Pip, measured from the non-moving .pip-row (never from the bouncing mascot). */
  function anchorCenter() {
    if (!anchorDirty && anchor) return anchor;
    if (!row.getBoundingClientRect || !mascot.offsetWidth) return null;
    const rr = row.getBoundingClientRect();
    const scale = row.offsetWidth ? rr.width / row.offsetWidth : 1;
    anchor = {
      x: rr.left + (mascot.offsetLeft + mascot.offsetWidth / 2) * scale,
      y: rr.top + (mascot.offsetTop + mascot.offsetHeight / 2) * scale,
    };
    anchorDirty = false;
    return anchor;
  }

  const visible = () => !isDown() || saltoActive || descend || Math.abs(sy.x) > 0.4 || Math.abs(sy.target - sy.x) > 0.4
    || Math.abs(op.x - op.target) > 0.01 || accs.some((a) => Math.abs(a.o.x - a.o.target) > 0.01 || a.delay > 0);

  function frame(t) {
    rafId = 0;
    if (dead) return;
    const dt = Math.min(0.033, Math.max(0.001, (t - last) / 1000 || 0.016));
    last = t;
    const time = (t - t0) / 1000;
    const state = dock.dataset.mascot || "hidden";

    // --- state blend weights (spring toward 1 for the active state, 0 otherwise) ---
    const keys = ["idle", "peek", "asking", "working", "done", "sleeping"];
    let w = {};
    for (const k of keys) { const sp = ampSpring(k); sp.target = state === k ? 1 : 0; stepSpring(sp, dt); w[k] = Math.max(0, sp.x); }

    // --- procedural state motion (continuous sin), blended by weights ---
    let tiltT = 0, bobT = 0, swayT = 0, faceT = 0, earLT = 0, earRT = 0;
    // idle: curious head-turn cycle + glances
    tiltT += w.idle * (1.6 * Math.sin(time * 0.98) + 0.8 * Math.sin(time * 2.3));
    faceT += w.idle * 1.4 * Math.sin(time * 0.98);
    earLT += w.idle * 2.5 * Math.sin(time * 0.98 + 0.6);
    earRT += w.idle * -2.0 * Math.sin(time * 0.8);
    bobT += w.idle * 0.5 * Math.sin(time * 1.9);                  // breathing
    // sleeping (only visible with restOnSleep): slow breathing, ears drooped
    tiltT += w.sleeping * 2.5 * Math.sin(time * 0.6);
    bobT += w.sleeping * (1.4 + 0.9 * Math.sin(time * 1.2));
    earLT += w.sleeping * -24; earRT += w.sleeping * 24;
    // offer: German Shepherd curious head tilt
    tiltT += w.peek * (-4 + 7 * Math.sin(time * 1.75));
    bobT += w.peek * -1 + w.peek * -0.6 * Math.sin(time * 3.5);
    faceT += w.peek * (-1.2 + 2.4 * Math.sin(time * 1.75));
    earLT += w.peek * (-6 + 4 * Math.sin(time * 3.5));
    earRT += w.peek * (6 + 4 * Math.sin(time * 3.5 + 0.4));
    // asking
    tiltT += w.asking * (4 + 6 * Math.sin(time * 1.96));
    faceT += w.asking * 1.8 * Math.sin(time * 1.96);
    earRT += w.asking * (8 + 3 * Math.sin(time * 2.8));
    // working: focus wiggle + scanning
    tiltT += w.working * 5 * Math.sin(time * 7.0);
    bobT += w.working * -1.0 * (0.5 + 0.5 * Math.sin(time * 14));
    faceT += w.working * 3.0 * Math.sin(time * 3.5);
    earLT += w.working * 4.5 * Math.sin(time * 7.0 + 1.2);
    earRT += w.working * 4.5 * Math.sin(time * 7.0 - 1.2);
    // done: happy wiggle
    tiltT += w.done * 4 * Math.sin(time * 3.9);
    bobT += w.done * -1.2 * Math.abs(Math.sin(time * 3.9));
    earLT += w.done * -7 * Math.sin(time * 3.9);
    earRT += w.done * 7 * Math.sin(time * 3.9);
    // hover perk
    earPerk.target = hover ? 1 : 0; stepSpring(earPerk, dt);
    earLT += -6 * earPerk.x; earRT += 6 * earPerk.x;

    tilt.target = tiltT; bob.target = bobT; sway.target = swayT;
    stepSpring(tilt, dt); stepSpring(bob, dt); stepSpring(sway, dt);

    // --- going down: slow smooth sink below the edge (unless a salto is running) ---
    if (!saltoActive) {
      if (isDown() && !descend && sy.target !== SINK_Y) { descend = true; setSpring(sy, 0.8, 0); sy.target = SINK_Y; }
      if (descend && Math.abs(sy.x - SINK_Y) < 0.3 && Math.abs(sy.v) < 3) descend = false;
      // visible again without a Watch toggle (e.g. hidden -> offer): rise back smoothly, keeping velocity
      if (!isDown() && sy.target === SINK_Y) { descend = false; setSpring(sy, 0.5, 0.18); sy.target = 0; }
    }

    // --- salto springs ---
    stepSpring(sy, dt); stepSpring(srot, dt);
    if (saltoActive && springSettled(sy, 0.15, 2) && springSettled(srot, 0.1, 2)) {
      saltoActive = false;
      mascot.classList.remove("pip-salto");
    }
    // while spinning, damp the body motion so the flip reads cleanly; blends back in as rotation settles
    const spinDamp = saltoActive ? Math.max(0, Math.min(1, 1 - Math.abs(srot.x) / 200)) : 1;

    // --- eyes: cursor tracking with critically damped smooth springs + gentle idle glance ---
    let tx = 0, ty = 0;
    const a = anchorCenter();
    if (ptr && a && now() - ptrAt < 4000) {
      const dx = ptr.x - a.x, dy = ptr.y - a.y, dist = Math.hypot(dx, dy);
      if (dist > 0.5) { const k = Math.min(1, dist / 260); const an = Math.atan2(dy, dx); tx = Math.cos(an) * k; ty = Math.sin(an) * k; }
    } else {
      tx = 0.45 * Math.sin(time * 0.7); ty = 0.12 * Math.sin(time * 1.1); // idle glance when the pointer rests
    }
    ex.target = tx; ey.target = ty;
    stepSpring(ex, dt); stepSpring(ey, dt);

    // --- accessories ---
    const wantLupe = state === "peek" || state === "asking";
    const wantBrille = state === "working";
    for (const a of accs) {
      if (!a.elm) continue;
      const want = a.dir === 1 ? wantLupe : wantBrille;
      if (want && !a.on) { // enter: start below, then spring up (slight delay so the old one is seen flying off)
        a.on = true;
        if (a.o.x < 0.05) { a.x.x = 0; a.y.x = 32; a.r.x = -18 * a.dir; a.s.x = 0.65; }
        a.delay = a.o.x < 0.05 ? 0.06 : 0;
        setAcc(a, { duration: 0.45, bounce: 0.3 });
      } else if (!want && a.on) { // leave: fly off upward + sideways with a spin, fade out
        a.on = false; a.delay = 0;
        setAcc(a, { duration: 0.36, bounce: 0.05 });
      }
      if (a.delay > 0) { a.delay -= dt; }
      else {
        if (a.on) { a.x.target = 0; a.y.target = 0; a.r.target = 0; a.s.target = 1; a.o.target = 1; }
        else { a.x.target = 22 * a.dir; a.y.target = -28; a.r.target = 32 * a.dir; a.s.target = 0.85; a.o.target = 0; }
        for (const k of ["x", "y", "r", "s", "o"]) stepSpring(a[k], dt);
      }
      const vis = a.o.x > 0.01 || a.on;
      a.elm.style.opacity = Math.max(0, Math.min(1, a.o.x)).toFixed(3);
      a.elm.style.transform = "translate(" + a.x.x.toFixed(2) + "px," + a.y.x.toFixed(2) + "px) rotate(" + a.r.x.toFixed(2) + "deg) scale(" + Math.max(0.01, a.s.x).toFixed(3) + ")";
      a.elm.style.transformBox = "view-box";
      a.elm.style.transformOrigin = a.dir === 1 ? "38px 20px" : "28px 20px";
    }

    // --- opacity: slow fade while sinking, quick fade-in otherwise ---
    const down = isDown() && !saltoActive;
    op.target = down ? 0 : 1;
    setSpring(op, down ? 0.8 : 0.25, 0);
    stepSpring(op, dt);

    // --- write once per frame ---
    const stretch = Math.max(-0.12, Math.min(0.12, -sy.v / 2600));
    if (!saltoActive) mascot.style.opacity = Math.max(0, Math.min(1, op.x)).toFixed(3); else mascot.style.opacity = "";
    mascot.style.transform = "translate3d(0," + sy.x.toFixed(2) + "px,0) rotate(" + srot.x.toFixed(2) + "deg) scale(" + (1 - stretch * 0.8).toFixed(4) + "," + (1 + stretch).toFixed(4) + ")";
    body.style.transform = "translate3d(" + sway.x.toFixed(2) + "px," + bob.x.toFixed(2) + "px,0) rotate(" + (tilt.x * spinDamp).toFixed(2) + "deg)";
    const fx = faceT * spinDamp + ex.x * 1.2, fy = ey.x * 0.9;
    face.style.transform = "translate3d(" + fx.toFixed(2) + "px," + fy.toFixed(2) + "px,0)";
    for (const e of eyes) e.style.transform = "translate3d(" + (ex.x * 2.6).toFixed(2) + "px," + (ey.x * 1.8).toFixed(2) + "px,0)";
    const tuck = saltoActive ? (1 - spinDamp) * 22 : 0;
    if (earL) earL.style.transform = "rotate(" + (earLT * spinDamp - tuck).toFixed(2) + "deg)";
    if (earR) earR.style.transform = "rotate(" + (earRT * spinDamp + tuck).toFixed(2) + "deg)";

    schedule();
  }
  function schedule() {
    if (dead || rafId || !canRun || reduced()) return;
    if (doc.hidden) return;
    if (!visible()) return;
    rafId = win.requestAnimationFrame(frame);
  }
  function wake() {
    // going down must start even though Pip is "not visible" for the loop otherwise
    if (!saltoActive && isDown() && !descend && sy.target !== SINK_Y) { descend = true; setSpring(sy, 0.8, 0); sy.target = SINK_Y; }
    if (!rafId) last = now();
    schedule();
  }

  const onVis = () => { if (!doc.hidden) { last = now(); wake(); } };
  if (canRun) {
    if (!reduced()) dock.classList.add("pip-live"); // reduced motion: no rAF loop, CSS shows the resting state instantly
    if (typeof win.addEventListener === "function") {
      win.addEventListener("resize", invalidate);
      win.addEventListener("scroll", invalidate, { passive: true });
    }
    if (typeof doc.addEventListener === "function") doc.addEventListener("visibilitychange", onVis);
    mascot.addEventListener("mouseenter", () => { hover = true; wake(); });
    mascot.addEventListener("mouseleave", () => { hover = false; });
  }

  return {
    wake,
    invalidate,
    pointer(x, y) { ptr = { x, y }; ptrAt = now(); wake(); },
    pointerReset() { ptr = null; },
    launch() {
      if (!canRun || reduced()) return;
      // start from wherever Pip is (below the edge, or mid-descent): keep current position & velocity
      if (descend || sy.x > 40) { /* mid-descent or hidden: continue from current y */ }
      else if (!saltoActive && sy.x < 40) sy.x = Math.max(sy.x, 64);
      descend = false;
      saltoActive = true;
      mascot.classList.add("pip-salto");
      setSpring(sy, SALTO_Y.duration, SALTO_Y.bounce);
      srot.x = -360; srot.v = 0;
      sy.target = 0; srot.target = 0;
      sy.v = Math.min(sy.v, 0) - 1500; // upward impulse -> visible leap above the resting height
      srot.v = 820;
      anchorDirty = true;
      wake();
    },
    sink() { if (saltoActive) { sy.target = 0; srot.target = 0; } },
    get running() { return Boolean(rafId); },
    stop() {
      dead = true;
      if (rafId && typeof win.cancelAnimationFrame === "function") win.cancelAnimationFrame(rafId);
      rafId = 0;
      if (canRun && typeof win.removeEventListener === "function") {
        win.removeEventListener("resize", invalidate);
        win.removeEventListener("scroll", invalidate);
      }
      if (canRun && typeof doc.removeEventListener === "function") doc.removeEventListener("visibilitychange", onVis);
    },
  };
}
