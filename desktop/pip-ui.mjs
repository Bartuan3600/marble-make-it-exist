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
  const mascot = el(doc, "div", "pip-mascot");
  mascot.append(el(doc, "span", "eye l"), el(doc, "span", "eye r"));
  mascot.title = "Pip";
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
      const what = el(doc, "div", "what");
      for (const line of c.what) what.append(el(doc, "div", null, line));
      card.append(what);
      if (c.why || c.quote) {
        const why = el(doc, "div", "why", c.why);
        if (c.quote) why.append(el(doc, "blockquote", null, "“" + c.quote + "”"));
        card.append(why);
      }
      if (c.steps.length && s.mode !== "offer") {
        const ol = el(doc, "ol");
        for (const st of c.steps) { const li = el(doc, "li", null, st.label); li.dataset.status = st.status; ol.append(li); }
        card.append(ol);
      }
      if (c.note) card.append(el(doc, "div", "src", "Note: " + c.note));
      card.append(el(doc, "div", "src", c.source));
      if (c.noteEditing) {
        const input = el(doc, "input");
        input.placeholder = "Add a note, e.g. mention the 5% late fee";
        input.addEventListener("keydown", (e) => {
          if (e.key === "Enter") controller.addNote(input.value);
          if (e.key === "Escape") controller.addNote("");
          e.stopPropagation();
        });
        card.append(input);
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
