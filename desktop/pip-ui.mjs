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
 * German Shepherd Pip: tall upright ears (behind the head), teal ball head, eyes, nose, and two accessories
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
      svg(doc, "path", { d: "M3.5 19 C-0.5 9 1.5 -6 8.5 -20 C10.5 -22.5 13.5 -20 14.5 -17 C16.5 -9 21 -1.5 27 6.5 Z", fill: "#3dd6b5", stroke: "#0c2620", "stroke-width": 2.4, "stroke-linejoin": "round" }, "ear-out"),
      svg(doc, "path", { d: "M8.5 9 C6.5 0 8 -9 10.5 -14.5 C13 -8.5 17 -3 21 2.5 C17 4.5 12.5 7 8.5 9 Z", fill: "#14705e" }, "ear-in"),
      svg(doc, "path", { d: "M10.5 -4 C10.5 -8 11 -10.5 11.8 -12.5", fill: "none", stroke: "#a8f2e0", "stroke-width": 1.3, "stroke-linecap": "round", opacity: ".7" }, "ear-hi"));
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
  add(brass, svg(doc, "stop", { offset: 0, "stop-color": "#f6dc8e" }), svg(doc, "stop", { offset: ".45", "stop-color": "#d4a53c" }), svg(doc, "stop", { offset: 1, "stop-color": "#8c6520" }));
  const glass = svg(doc, "linearGradient", { id: uid + "-glass", x1: 0, y1: 0, x2: 1, y2: 1 });
  add(glass, svg(doc, "stop", { offset: 0, "stop-color": "#ffffff", "stop-opacity": ".42" }), svg(doc, "stop", { offset: 1, "stop-color": "#bff5e8", "stop-opacity": ".10" }));
  const lensClip = svg(doc, "clipPath", { id: uid + "-lens" });
  lensClip.append(svg(doc, "circle", { cx: 38, cy: 20, r: 8.6 }));
  add(defs, brass, glass, lensClip);

  const lupe = svg(doc, "g", {}, "acc lupe");
  const lupeIn = svg(doc, "g", {}, "acc-in");
  const sheen = svg(doc, "rect", { x: 20, y: 6, width: 5, height: 28, fill: "#ffffff", opacity: ".7", transform: "rotate(28 38 20)" }, "sheen");
  const sheenClip = svg(doc, "g", { "clip-path": "url(#" + uid + "-lens)" });
  sheenClip.append(sheen);
  add(lupeIn,
    svg(doc, "line", { x1: 44.5, y1: 26.5, x2: 53, y2: 34.5, stroke: "#0c2620", "stroke-width": 5.2, "stroke-linecap": "round" }),
    svg(doc, "line", { x1: 44.5, y1: 26.5, x2: 53, y2: 34.5, stroke: "url(#" + uid + "-brass)", "stroke-width": 2.6, "stroke-linecap": "round" }, "handle"),
    svg(doc, "circle", { cx: 38, cy: 20, r: 9.6, fill: "url(#" + uid + "-glass)", stroke: "#0c2620", "stroke-width": 5 }),
    svg(doc, "circle", { cx: 38, cy: 20, r: 9.6, fill: "none", stroke: "url(#" + uid + "-brass)", "stroke-width": 2.6 }, "rim"),
    sheenClip,
    svg(doc, "path", { d: "M32.6 17.2 A6.2 6.2 0 0 1 36.2 13.9", fill: "none", stroke: "#fff", "stroke-width": 1.5, "stroke-linecap": "round", opacity: ".9" }, "glint"));
  lupe.append(lupeIn);

  const brille = svg(doc, "g", {}, "acc brille");
  const brilleIn = svg(doc, "g", {}, "acc-in");
  const frame = { fill: "rgba(30,156,130,.16)", stroke: "#0c2620", "stroke-width": 2.3 };
  add(brilleIn,
    svg(doc, "path", { d: "M10.6 19 L3.8 16.6 M45.4 19 L52.2 16.6", fill: "none", stroke: "#0c2620", "stroke-width": 1.9, "stroke-linecap": "round" }, "temples"),
    svg(doc, "path", { d: "M25.6 19.4 Q28 16.9 30.4 19.4", fill: "none", stroke: "#0c2620", "stroke-width": 2, "stroke-linecap": "round" }, "bridge"),
    svg(doc, "circle", { cx: 18, cy: 20, r: 7.8, ...frame }, "lens"),
    svg(doc, "circle", { cx: 38, cy: 20, r: 7.8, ...frame }, "lens"),
    svg(doc, "path", { d: "M13.2 17.4 A5.6 5.6 0 0 1 16.6 14.9 M33.2 17.4 A5.6 5.6 0 0 1 36.6 14.9", fill: "none", stroke: "#fff", "stroke-width": 1.4, "stroke-linecap": "round", opacity: ".85" }, "glint"));
  brille.append(brilleIn);
  add(gear, defs, lupe, brille);

  mascot.append(ears, eyeL, eyeR, nose, gear);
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

  const onKey = (e) => {
    if (e.target && e.target.closest && e.target.closest(".pip-card input")) return; // typing a note
    controller.handleKey(e);
  };
  if (listenKeys) win.addEventListener("keydown", onKey, true);

  let lastFadeKey = "";
  function render(s) {
    const v = pillView(s);
    const c = cardView(s);
    watch.setAttribute("aria-checked", String(s.watching));
    watchLabel.textContent = "Pip · Watch " + (s.watching ? "ON" : "OFF");
    dock.dataset.mascot = v.mascot;
    dock.dataset.mode = s.mode;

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
    destroy() { unsub(); clearTimeout(hoverTimer); if (listenKeys) win.removeEventListener("keydown", onKey, true); watch.remove(); dock.remove(); },
  };
}
