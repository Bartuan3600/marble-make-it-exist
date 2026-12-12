import { mountLivePip } from "/desktop/pip-live.mjs";
const el = selector => document.querySelector(selector);
const bridge = window.pipDesk;
const preferences = await bridge.preferences();
let page;
let state;
let finished = false;
let lastMode;
let warnTimer;
const activity = [];
// Live, spring-animated Pip (same engine as the overlay): logo minis, welcome scene, home hero. Honors the motion preference.
const pips = [];
function pipHosts() {
  for (const host of document.querySelectorAll("[data-pip]")) {
    const mini = host.dataset.pip === "mini";
    const live = mountLivePip(host, { state: mini ? "idle" : "peek", watching: true, restOnSleep: true, className: mini ? "pip-mini" : "pip-scene" });
    if (mini) host.querySelector("svg:not(.pip-mascot svg)")?.setAttribute("hidden", "");
    pips.push(live);
  }
}
function pipSet(on) {
  while (pips.length) pips.pop().remove();
  for (const host of document.querySelectorAll("[data-pip]")) host.querySelector(".pip-dock")?.remove();
  if (on && window.requestAnimationFrame) pipHosts();
}
function pipSalto() { for (const live of pips) live.salto(); }
bridge.onChromeActivity?.(({ caseId, title, detail }) => logActivity(caseId + " · " + title, detail));

function save() {
  bridge.save(preferences).catch(() => warn("Couldn’t save preferences on this device."));
  document.body.dataset.motion = preferences.motion ? "on" : "off";
}
function warn(text) {
  clearTimeout(warnTimer);
  el("#message").textContent = text;
  el("#message").hidden = false;
  warnTimer = setTimeout(() => { el("#message").hidden = true; }, 3200);
}
function history() {
  const list = el("#runs");
  list.replaceChildren();
  el("#recent").textContent = activity[0]?.title || "No runs this session.";
  el("#clear").hidden = !activity.length;
  if (!activity.length) {
    list.textContent = "Run a suggestion or choose Not now to see it here.";
    return;
  }
  for (const item of activity) {
    const row = document.createElement("div");
    row.className = "row";
    const text = document.createElement("span");
    const title = document.createElement("b");
    title.textContent = item.title;
    text.append(title, item.detail);
    row.append(text, item.time);
    list.append(row);
  }
}
function record(s) {
  if (s.mode === lastMode) return;
  lastMode = s.mode;
  const browser = page === "local";
  const title = (browser
    ? { done: "Local browser · Save verified", undone: "Local browser · Undo verified",
        waved_off: "Local browser · Waved off", error: "Local browser · Outcome unknown" }
    : { done: "Run simulated", undone: "Simulation undone", waved_off: "Waved off", error: "Simulation failed" }
  )[s.mode];
  if (!title) return;
  logActivity(s.proposal.case_id + " · " + title, s.mode === "done" ? s.receipt.receipt_text : s.note);
}
function logActivity(title, detail) {
  activity.unshift({
    title, detail,
    time: new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }),
  });
  activity.length = Math.min(20, activity.length);
  history();
}
export function interrupted() {
  const text = "Stopped waiting. The outcome is unknown. No action was repeated.";
  logActivity("INV-204 · Local browser · Outcome unknown", text);
  warn(text);
}
function lesson(n, title, instruction, target) {
  el("#step").textContent = finished ? "TUTORIAL COMPLETE" : "STEP " + n + " OF 5";
  el("progress").value = n;
  el("#lesson").textContent = title;
  el("#instruction").textContent = instruction;
  el("#finish").hidden = !finished;
  el("#leave-tour").textContent = finished ? "Keep practicing" : "Exit tutorial";
  target?.classList.add("target");
}
function coach() {
  el(".target")?.classList.remove("target");
  if (page !== "guide" || !state) return;
  if (state.mode === "done") finished = true;
  if (finished) return lesson(5, "You did it.", "You approved a simulated run. The invoice is unchanged. Check Activity to see your receipt.");
  if (!state.watching) return lesson(1, "Turn on Watch", preferences.shortcuts ?
    "Use the switch at the bottom right or press Ctrl Shift Space. Pip only sees replies you open here." :
    "Use the switch at the bottom right. Pip only sees replies you open here.");
  if (state.mode === "confirm_send") return lesson(5, "Keep the draft", "Choose Keep draft to get a simulated receipt. Pip cannot send mail.");
  if (state.mode === "running") return lesson(5, "Running…", "Pip is waiting for the local simulation.");
  if (state.mode === "offer") {
    if (!state.detailsOpen) return lesson(4, "Inspect the offer", "Click the little Pip face below. Check the evidence and suggested value.");
    return lesson(5, "Make it yours", "Edit the highlighted field if you like. Choose Run in the floating pill to simulate the result.");
  }
  const available = [...document.querySelectorAll("#queue button")].reverse()
    .filter(button => !state.wavedOff.some(id => button.textContent.startsWith(id)));
  const selected = el('#queue button[aria-pressed="true"]');
  if (!available.length) return lesson(2, "All quiet", "You waved off both cases. Pip will respect that until you quit and reopen the app.");
  if (!available.includes(selected)) {
    const id = available[0].textContent.split(" · ")[0];
    return lesson(2, "Open " + id, "Select the highlighted account to see a fictional invoice.", available[0]);
  }
  return lesson(3, "Read the reply", "Select Read latest reply, then pause for a moment. Look for Pip at the bottom.", el("#read"));
}

export function startShell(onPageChange) {
  let navigation = 0;
  const header = el("#practice header p"), footer = el("#practice footer p");
  const original = { header: header.textContent, footer: footer.textContent };
  function go(destination, client) {
    navigation++;
    page = destination;
    finished = false;
    document.body.dataset.page = page;
    pipSalto();
    const setup = ["welcome", "privacy", "preferences"].includes(page);
    const local = page === "local";
    const practice = ["guide", "desk", "local"].includes(page);
    el("#simulation-label").hidden = local;
    el("#browser-label").hidden = !local;
    el("#local-check").hidden = true;
    header.textContent = local ? "Local browser · Run saves the date on a fresh copy of INV-204. No emails are sent." : original.header;
    footer.textContent = local ? "Leaving this page ends the local run. Activity keeps the result until you quit." : original.footer;
    for (const id of ["draft", "saveDate", "reset"]) el("#" + id).hidden = local;
    el("#setup").hidden = !setup;
    el("#workspace").hidden = setup;
    for (const id of ["welcome", "privacy", "preferences", "home", "settings", "history"]) el("#" + id).hidden = page !== id;
    if (page === "preferences") {
      el(preferences.hover ? '[value="hover"]' : '[value="click"]').checked = true;
      el("#setup-keys").checked = preferences.shortcuts;
    }
    el("#practice").hidden = !practice;
    el("#coach").hidden = page !== "guide";
    el("nav").hidden = page === "guide";
    for (const button of document.querySelectorAll("nav button")) {
      if (button.dataset.go === page) button.setAttribute("aria-current", "page");
      else button.removeAttribute("aria-current");
    }
    if (!setup && !preferences.setup) {
      preferences.setup = true;
      save();
    }
    el("main").scrollTop = 0;
    el(".intro").scrollTop = 0;
    if (page === "guide") {
      el("#case").hidden = true;
      for (const button of document.querySelectorAll("#queue button")) button.removeAttribute("aria-pressed");
    }
    onPageChange(client);
    coach();
  }
  const open = el("#local-open");
  if (!open.hidden) open.addEventListener("click", async () => {
    const start = navigation;
    const check = el("#local-check");
    check.hidden = false;
    check.textContent = "Checking the local browser…";
    open.disabled = true;
    try {
      const { connectLocal } = await import("./local-client.mjs");
      const client = await connectLocal({ unavailable: () => warn("Local browser unavailable. Open a fresh desk from Home.") });
      if (start === navigation) go("local", client);
      else client.close();
    } catch {
      check.textContent = "Local browser unavailable. Check Python Playwright and Chrome. No run started.";
    } finally { open.disabled = false; }
  });
  document.addEventListener("click", event => {
    const button = event.target.closest("button");
    if (button?.dataset.go && page !== button.dataset.go) go(button.dataset.go);
    if (button?.dataset.window) bridge.windowAction(button.dataset.window);
    if (button?.id === "clear") { activity.length = 0; history(); }
    if (page === "guide") coach();
  });
  el("#preferences").addEventListener("change", () => {
    preferences.hover = el("#hover").checked = el('[value="hover"]').checked;
    preferences.shortcuts = el("#shortcuts").checked = el("#setup-keys").checked;
    save();
  });
  for (const key of ["motion", "hover", "shortcuts"]) {
    const input = el("#" + key);
    input.checked = preferences[key];
    input.addEventListener("change", () => { preferences[key] = input.checked; save(); if (key === "motion") pipSet(input.checked); });
  }
  if (bridge.mac) for (const key of document.querySelectorAll("kbd")) key.textContent = key.textContent.replace("Alt", "⌥");
  document.body.dataset.motion = preferences.motion ? "on" : "off";
  pipSet(preferences.motion);
  history();
  go(preferences.setup ? "home" : "welcome");
}

export function syncShell(s) {
  state = s;
  record(s);
  coach();
  return { visible: ["guide", "desk", "local"].includes(page), settings: preferences };
}
export function suppressed(reason) {
  if (reason === "case_cooldown") warn("Recently run. Wait a little or try another invoice.");
  if (reason === "case_waved_off") warn("You waved off this invoice for this session.");
}
export const shortcuts = () => preferences.shortcuts;
