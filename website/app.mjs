// Wires the static page: router, hero mascot, tutorial, guides search and downloads. DOM via textContent only.
import { resolveRoute } from "./router.mjs";
import { buildMascot, trackEyes, attachLive } from "./mascot.mjs";
import { CASES, caseById } from "./data.mjs";
import { initialState, reduce, pillView, mascotState, guideStep, keyToAction, canSave, GUIDE, MIN_PAUSE_MS } from "./tutorial.mjs";
import { GUIDES, CATEGORIES, searchGuides } from "./docs.mjs";
import { DOWNLOADS } from "./downloads.mjs";

const $ = (sel, root = document) => root.querySelector(sel);
function h(tag, props = {}, ...kids) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v == null || v === false) continue;
    if (k === "class") n.className = v;
    else if (k === "text") n.textContent = v;
    else if (k.startsWith("on")) n.addEventListener(k.slice(2), v);
    else n.setAttribute(k, v === true ? "" : String(v));
  }
  for (const kid of kids.flat()) if (kid != null && kid !== false) n.append(kid);
  return n;
}

// ---------- Router ----------
function route(focus) {
  const { view, sub } = resolveRoute(location.hash);
  for (const sec of document.querySelectorAll("[data-view]")) sec.hidden = sec.dataset.view !== view;
  for (const a of document.querySelectorAll("[data-route-link]")) {
    if (a.dataset.routeLink === view && !a.classList.contains("brand")) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  }
  document.body.dataset.route = view;
  if (typeof siteDock !== "undefined") { siteDock.dock.hidden = view === "tutorial"; siteDock.live.invalidate(); }
  document.title = ({ home: "Pip · A little help with your next step", tutorial: "Tutorial · Pip", docs: "Guides · Pip", downloads: "Get Pip" })[view];
  if (view === "docs" && sub) {
    const target = document.getElementById("guide-" + sub);
    if (target) { target.scrollIntoView({ block: "start" }); target.focus({ preventScroll: true }); return; }
  }
  if (focus) { window.scrollTo(0, 0); $("[data-view='" + view + "'] h1").focus({ preventScroll: true }); }
}

// ---------- Hero mascot ----------
function initHero() {
  const stage = $("[data-mascot-slot=hero]");
  const row = h("div", { class: "pip-row" });
  const mascot = buildMascot();
  row.append(mascot);
  stage.append(row);
  const live = attachLive({ dock: stage, row, mascot, restOnSleep: true });
  for (const b of document.querySelectorAll("[data-look]")) {
    b.addEventListener("click", () => {
      live.state(b.dataset.look);
      if (b.dataset.look !== "idle") live.salto();
      for (const o of document.querySelectorAll("[data-look]")) o.setAttribute("aria-pressed", String(o === b));
    });
  }
}

// ---------- Site dock: the same animated Soft Ambient Pip bar, docked at the bottom of every page except the tutorial (which has its own) ----------
function initSiteDock() {
  const dock = h("div", { class: "pip-stage site-dock", "data-mascot": "sleeping", "data-site-watch": "off" });
  const row = h("div", { class: "pip-row" });
  const mascot = buildMascot();
  const text = h("span", { class: "pip-text", text: "Hi, I'm Pip. Wake me up!" });
  const go = h("a", { class: "pip-btn primary site-go", href: "#/tutorial", text: "Try the tutorial", hidden: true });
  const sw = h("button", { type: "button", class: "site-watch", role: "switch", "aria-checked": "false", "aria-label": "Wake Pip: Watch", onclick: () => toggle() },
    h("span", { class: "label", text: "Watch off" }), h("span", { class: "track", "aria-hidden": "true" }));
  row.append(mascot, h("div", { class: "site-pill", role: "status", "aria-live": "polite" }, text, go, sw));
  dock.append(row);
  document.body.append(dock);
  const live = attachLive({ dock, row, mascot, watching: false, restOnSleep: true });
  let on = false;
  function toggle() {
    on = !on;
    live.watch(on);                       // OFF -> ON: Jump-Flip Salto · ON -> OFF: slow descent
    live.state(on ? "idle" : "sleeping");
    dock.dataset.siteWatch = on ? "on" : "off";
    sw.setAttribute("aria-checked", String(on));
    sw.setAttribute("aria-label", on ? "Put Pip to sleep: Watch" : "Wake Pip: Watch");
    sw.querySelector(".label").textContent = on ? "Watch on" : "Watch off";
    text.textContent = on ? "Watching quietly." : "Hi, I'm Pip. Wake me up!";
    go.hidden = !on;
  }
  // Searching the guides makes Pip look closer (Lupe); clearing the search puts it back to normal.
  const search = document.getElementById("doc-search");
  if (search) search.addEventListener("input", () => { if (on) live.state(search.value.trim() ? "peek" : "idle"); });
  return { dock, live };
}

// ---------- Tutorial ----------
let state = initialState();
let pauseTimer = 0, typingTimer = 0, saveTimer = 0, cardKey = "";
const T = {};

function dispatch(action) {
  const prev = state;
  state = reduce(state, action);
  if (state === prev) return;
  if (action.type === "save" && state.pending === "saving") {
    clearTimeout(saveTimer);
    saveTimer = setTimeout(() => dispatch({ type: "finishSave" }), 650);
  }
  if (action.type === "read" || action.type === "toggleWatch" || action.type === "select" || (action.type === "typing" && !action.typing)) schedulePause();
  renderTutorial();
}

function schedulePause() {
  clearTimeout(pauseTimer);
  pauseTimer = setTimeout(() => dispatch({ type: "pause", ms: MIN_PAUSE_MS }), MIN_PAUSE_MS + 50);
}

function buildTutorial() {
  const root = $("#tutorial-root");
  T.guide = h("ol", { class: "guide-list" }, GUIDE.map((g) => h("li", { "data-guide": g.key, text: g.text })));
  T.guideNow = h("p", { class: "guide-now", "aria-live": "polite" });
  T.tabs = h("div", { class: "tabs", role: "tablist", "aria-label": "Practice invoices" },
    CASES.map((c) => h("button", { type: "button", role: "tab", class: "tab", id: "tab-" + c.id, "data-case": c.id, "aria-controls": "case-panel", onclick: () => dispatch({ type: "select", id: c.id }), onkeydown: tabKeys },
      h("strong", { text: c.id }), h("span", { text: c.name }))));
  T.caseTitle = h("h3", { class: "case-title" });
  T.read = h("button", { type: "button", class: "btn small", "data-act": "read", onclick: () => dispatch({ type: "read" }) });
  T.reply = h("blockquote", { class: "reply", "data-reply": "" });
  T.wait = h("button", { type: "button", class: "btn ghost small", "data-act": "pause", onclick: () => dispatch({ type: "pause", ms: MIN_PAUSE_MS }), text: "Pause a moment" });
  T.recordLabel = h("dt");
  T.record = h("dd", { "data-record": "" });
  T.note = h("textarea", { id: "desk-note", rows: "2", placeholder: "Type here to see Pip wait while you type", oninput: onTyping, onblur: () => { clearTimeout(typingTimer); if (state.typing) dispatch({ type: "typing", typing: false }); } });
  T.panel = h("div", { class: "case card", id: "case-panel", role: "tabpanel" },
    T.caseTitle,
    h("div", { class: "row" }, T.read, T.wait),
    T.reply,
    h("dl", { class: "record" }, T.recordLabel, T.record),
    h("label", { for: "desk-note", class: "note-label", text: "Your note (practice)" }), T.note);

  // The single Pip dock: watch switch + mascot + one pill + details card.
  T.watch = h("button", { type: "button", class: "pip-watch", role: "switch", "data-watch": "", "aria-checked": "false", onclick: () => dispatch({ type: "toggleWatch" }) },
    h("span", { class: "label", text: "Watch" }), h("span", { class: "track", "aria-hidden": "true" }));
  T.card = h("div", { class: "pip-card", "data-pip-card": "", hidden: true });
  T.pillText = h("span", { class: "pip-text" });
  T.pillBadge = h("span", { class: "pip-badge" });
  T.pillHint = h("kbd", { class: "pip-hint" });
  T.pillActions = h("span", { class: "pip-actions" });
  T.pill = h("div", { class: "pip-pill", "data-pip-pill": "", role: "status", "aria-live": "polite" }, T.pillText, T.pillHint, T.pillBadge, T.pillActions);
  T.mascotWrap = h("button", { type: "button", class: "pip-mascot-btn", "aria-label": "Pip: open or close details", onclick: () => dispatch(state.card ? { type: "closeCard" } : { type: "review" }) }, buildMascot());
  // Calm ambient pill: the bar never disappears. It rests here while the offer pill has nothing to say (Watch off / watching quietly).
  T.ambientText = h("span", { class: "pip-text", text: "Watch off · Pip is asleep" });
  T.ambient = h("div", { class: "site-pill tut-ambient", role: "status", "aria-live": "polite" }, T.ambientText);
  T.row = h("div", { class: "pip-row" }, T.mascotWrap, T.pill, T.ambient);
  T.stage = h("div", { class: "pip-stage tut-dock", "data-mascot": "sleeping" }, T.card, T.row);
  T.watching = false;
  // The tutorial Pip is the real thing: spring-driven mascot that jumps up with a salto when Watch turns on and sinks away when it turns off.
  T.live = attachLive({ dock: T.stage, row: T.row, mascot: T.mascotWrap.querySelector(".pip-mascot"), watching: false, restOnSleep: true });
  T.reset = h("button", { type: "button", class: "btn ghost small", "data-act": "reset", text: "Reset", onclick: () => { clearTimeout(saveTimer); dispatch({ type: "reset" }); } });

  root.append(h("div", { class: "tutorial" },
    h("aside", { class: "guide card", "aria-label": "Steps" }, h("h2", { text: "Your steps" }), T.guideNow, T.guide,
      h("p", { class: "muted small", text: "Shortcuts: Ctrl Shift Space toggles Watch · Alt ↑ opens details · Esc waves off or keeps a draft. Enter never approves." })),
    h("div", { class: "desk" },
      h("div", { class: "desk-bar" }, h("span", { class: "desk-name", text: "Invoice Desk · practice" }), h("span", { class: "row" }, T.watch, T.reset)),
      T.tabs, T.panel, T.stage)));

  document.addEventListener("keydown", (e) => {
    if (resolveRoute(location.hash).view !== "tutorial") return;
    const t = e.target;
    const inField = t && (t.tagName === "INPUT" || t.tagName === "TEXTAREA");
    const action = keyToAction({ key: e.key, code: e.code, ctrlKey: e.ctrlKey, shiftKey: e.shiftKey, altKey: e.altKey, inField }, state);
    if (!action) return;
    e.preventDefault();
    dispatch(action);
    if (action.type === "review") focusCard();
  });
}

function tabKeys(e) {
  if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
  const i = CASES.findIndex((c) => c.id === state.active);
  const next = CASES[(i + (e.key === "ArrowRight" ? 1 : CASES.length - 1)) % CASES.length];
  dispatch({ type: "select", id: next.id });
  $("#tab-" + next.id).focus();
}

function onTyping() {
  if (!state.typing) dispatch({ type: "typing", typing: true });
  clearTimeout(typingTimer); clearTimeout(pauseTimer);
  typingTimer = setTimeout(() => dispatch({ type: "typing", typing: false }), 1000);
}

function focusCard() { setTimeout(() => { const f = $("[data-pip-card] [data-field]") || $("[data-pip-card] button"); if (f) f.focus(); }, 30); }

function buildCard() {
  const s = state;
  T.card.textContent = "";
  if (!s.card && !s.confirm) return;
  const c = caseById(s.offer.caseId);
  const p = c.proposal;
  const field = c.kind === "followup"
    ? h("input", { type: "date", "data-field": "", id: "pip-field", value: s.edit, min: "2026-12-07", oninput: (e) => dispatch({ type: "edit", value: e.target.value }) })
    : h("textarea", { "data-field": "", id: "pip-field", rows: "5", oninput: (e) => dispatch({ type: "edit", value: e.target.value }) });
  if (c.kind === "draft") field.value = s.edit;
  if (s.confirm) field.disabled = true;
  T.saveBtn = h("button", { type: "button", class: "pip-btn primary", "data-act": "save", text: c.kind === "draft" ? "Save draft" : "Save", onclick: () => dispatch({ type: "save" }) });
  const actions = s.confirm
    ? h("div", { class: "pip-actions-row confirm", "data-confirm": "" },
        h("p", { class: "src", text: "Practice only: this page cannot send email. Either choice keeps INV-118 a draft." }),
        h("button", { type: "button", class: "pip-btn", "data-act": "confirmSend", text: "Confirm & Send", onclick: () => dispatch({ type: "confirmSend" }) }),
        h("button", { type: "button", class: "pip-btn primary", "data-act": "keepDraft", text: "Keep draft", onclick: () => dispatch({ type: "keepDraft" }) }))
    : h("div", { class: "pip-actions-row" }, T.saveBtn,
        h("button", { type: "button", class: "pip-btn", "data-act": "waveOff", text: "Not now", onclick: () => dispatch({ type: "waveOff" }) }));
  T.card.append(
    h("div", { class: "band what" }, h("div", { class: "lbl", text: "What" }), h("div", { class: "main", text: p.what })),
    h("div", { class: "band why" }, h("div", { class: "lbl", text: "Why" }), h("div", { class: "main", text: p.why }), h("blockquote", { text: c.reply })),
    h("div", { class: "band edit" }, h("label", { class: "lbl", for: "pip-field", text: p.field.label }), field),
    h("div", { class: "band source" }, h("div", { class: "lbl", text: "Source" }), h("div", { class: "src", text: p.source + " · " + c.id + " · Simulated" })),
    actions);
}

function renderTutorial() {
  const s = state;
  const c = caseById(s.active);
  for (const b of T.tabs.children) {
    const on = b.dataset.case === s.active;
    b.setAttribute("aria-selected", String(on));
    b.tabIndex = on ? 0 : -1;
  }
  T.panel.setAttribute("aria-labelledby", "tab-" + s.active);
  T.caseTitle.textContent = c.id + " · " + c.name;
  T.read.textContent = s.read[s.active] ? "Hide reply" : "Read latest reply";
  T.read.setAttribute("aria-expanded", String(Boolean(s.read[s.active])));
  T.reply.hidden = !s.read[s.active];
  T.reply.textContent = s.read[s.active] ? c.reply : "";
  const r = s.records[s.active];
  if (c.kind === "followup") { T.recordLabel.textContent = "Follow-up date"; T.record.textContent = r.followup || "Not set"; }
  else { T.recordLabel.textContent = "Reminder"; T.record.textContent = r.status === "draft" ? "Draft saved (not sent): " + r.draft.split("\n")[0] + " …" : "No draft yet"; }

  T.watch.setAttribute("aria-checked", String(s.watch));
  T.watch.querySelector(".label").textContent = s.watch ? "Watch on" : "Watch off";
  T.stage.dataset.mascot = mascotState(s);
  T.stage.dataset.watch = s.watch ? "on" : "off";
  if (T.live) { T.live.watch(s.watch); T.live.invalidate(); }

  const pv = pillView(s);
  T.pill.hidden = !pv.visible;
  T.ambient.hidden = pv.visible;
  T.ambientText.textContent = s.watch ? "Watching · ready" : "Watch off · Pip is asleep";
  T.pillText.textContent = pv.text;
  T.pillBadge.hidden = !pv.badge; T.pillBadge.textContent = pv.badge || "";
  T.pillHint.hidden = !pv.hint; T.pillHint.textContent = pv.hint || "";
  T.pillActions.textContent = "";
  for (const a of pv.actions) {
    T.pillActions.append(h("button", { type: "button", class: "pip-btn" + (a.primary ? " primary" : ""), "data-act": a.id, text: a.label,
      onclick: () => { dispatch({ type: a.id }); if (a.id === "review") focusCard(); } }));
  }
  T.mascotWrap.disabled = !s.offer;

  const key = [s.offer && s.offer.caseId, s.card, Boolean(s.confirm), s.pending].join("|");
  if (key !== cardKey) { const hadFocus = T.card.contains(document.activeElement); cardKey = key; buildCard(); if (hadFocus) focusCard(); }
  T.card.hidden = !(s.card || s.confirm);
  if (T.saveBtn && T.saveBtn.isConnected) T.saveBtn.disabled = !canSave(s) || Boolean(s.pending);

  const g = guideStep(s);
  T.guideNow.textContent = g.done ? g.text : "Next: " + g.text;
  [...T.guide.children].forEach((li, i) => { li.dataset.state = s.progress[GUIDE[i].key] ? "done" : i === g.index ? "now" : "todo"; });
}

// ---------- Guides ----------
function initDocs() {
  const list = $("#doc-list");
  const cats = $(".doc-cats");
  for (const cat of CATEGORIES) {
    cats.append(h("a", { class: "chip", href: "#/docs/" + GUIDES.find((g) => g.category === cat).id, text: cat }));
  }
  for (const g of GUIDES) {
    list.append(h("article", { class: "guide-item card", id: "guide-" + g.id, "data-guide-id": g.id, tabindex: "-1", "aria-labelledby": "gt-" + g.id },
      h("p", { class: "eyebrow", text: g.category }), h("h2", { id: "gt-" + g.id, text: g.title }), g.body.map((t) => h("p", { text: t }))));
  }
  const empty = h("p", { class: "empty card", "data-empty": "", hidden: true, text: "No guide matches that search. Try “setup”, “undo” or “privacy”, or take the tutorial." });
  list.append(empty);
  const input = $("#doc-search");
  const apply = () => {
    const ids = new Set(searchGuides(input.value).map((g) => g.id));
    for (const art of list.querySelectorAll("[data-guide-id]")) art.hidden = !ids.has(art.dataset.guideId);
    empty.hidden = ids.size > 0;
    $("#doc-count").textContent = input.value.trim() ? ids.size + " of " + GUIDES.length + " guides match" : GUIDES.length + " guides";
  };
  input.addEventListener("input", apply);
  apply();
}

// ---------- Downloads ----------
function initDownloads() {
  const box = $("#download-list");
  for (const d of DOWNLOADS) {
    box.append(h("article", { class: "card dl", "data-download": d.id, "aria-labelledby": "dl-" + d.id },
      h("p", { class: "eyebrow", text: d.platform + " · #" + d.issue }),
      h("h2", { id: "dl-" + d.id, text: d.title }),
      h("p", { class: "badges" }, h("span", { class: "pill-badge", "data-label": "", text: d.label }), h("span", { class: "pill-badge status", "data-status": "", text: d.status })),
      d.artifact ? h("p", {}, "File: ", h("code", { text: d.artifact })) : null,
      h("p", { class: "muted small", "data-checksum": "", text: "Checksum: " + (d.checksum || "not published") + ". " + d.checksumNote }),
      d.build.length ? h("pre", { class: "cmd" }, h("code", { text: d.build.join("\n") })) : null,
      h("p", { class: "links" }, d.links.map((l) => h("a", { href: l.href, rel: "noopener", target: "_blank", text: l.label })),
        h("a", { href: "#/tutorial", text: "Try the tutorial" }))));
  }
}

// ---------- Boot ----------
initHero();
const siteDock = initSiteDock();
buildTutorial();
renderTutorial();
initDocs();
initDownloads();
trackEyes();
window.addEventListener("hashchange", () => route(true));
// Skip link: move focus to <main> without touching the hash route.
document.querySelector(".skip").addEventListener("click", (e) => { e.preventDefault(); const m = document.getElementById("main"); m.focus(); m.scrollIntoView({ block: "start" }); });
// Re-activating the link of the current view still moves focus to its heading.
for (const a of document.querySelectorAll("a[href^='#/']")) {
  a.addEventListener("click", () => { if (a.getAttribute("href") === (location.hash || "#/")) setTimeout(() => route(true), 0); });
}
route(false);
