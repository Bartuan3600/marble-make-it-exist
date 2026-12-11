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
  const dock = el(doc, "div", "pip-dock");
  dock.setAttribute("aria-live", "polite");
  const notes = el(doc, "div", "pip-notes");
  const card = el(doc, "div", "pip-card");
  const row = el(doc, "div", "pip-row");
  const mascot = el(doc, "div", "pip-mascot");
  mascot.append(el(doc, "span", "eye l"), el(doc, "span", "eye r"));
  mascot.title = "Pip";
  const pill = el(doc, "div", "pip-pill");
  row.append(mascot, pill);
  dock.append(card, notes, row);
  watch.setAttribute("data-pip-ui", "1");
  dock.setAttribute("data-pip-ui", "1");
  tools.setAttribute("data-pip-ui", "1");
  panel.setAttribute("data-pip-ui", "1");
  root.append(watch, tools, panel, dock);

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

    renderPanel(s);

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
      if (c.note) card.append(el(doc, "div", "src", "Your note: " + c.note));
      card.append(el(doc, "div", "src", c.source));
      if (c.noteEditing) {
        const input = el(doc, "input");
        input.placeholder = "Tell Pip what to change, e.g. set it for Wednesday";
        input.addEventListener("keydown", (e) => {
          if (e.key === "Enter") controller.addNote(input.value);
          if (e.key === "Escape") controller.addNote("");
          e.stopPropagation();
        });
        card.append(input);
        if (controller.speechAvailable) { // optional voice input; typing always works
          const mic = el(doc, "button", "pip-btn pip-mic", c.listening ? "Listening… stop" : "Speak");
          mic.type = "button";
          mic.dataset.action = "speak";
          mic.addEventListener("click", () => (c.listening ? controller.stopListening() : controller.startListening()));
          card.append(mic);
        }
        setTimeout(() => input.focus && input.focus(), 0);
      } else if (c.listening) card.append(el(doc, "div", "src", "Listening…"));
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
    destroy() { unsub(); clearTimeout(hoverTimer); if (listenKeys) win.removeEventListener("keydown", onKey, true); watch.remove(); tools.remove(); panel.remove(); dock.remove(); },
  };
}
