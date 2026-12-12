const api = window.pipMac;
const page = location.pathname.split("/").at(-1).split(".")[0];
const el = selector => document.querySelector(selector);
const panel = el("#mac-panel");
const inputs = [...panel.querySelectorAll("input")];
let access, phase = "off";
const selected = () => inputs.filter(input => input.checked).map(input => input.value);

function render(state) {
  if (state) {
    phase = state.phase;
    if (state.selected.length) for (const input of inputs) input.checked = state.selected.includes(input.value);
  }
  const engaged = phase === "on" || phase === "starting";
  el("#mac-state").textContent = engaged ? "Mac Watch " + phase : "Mac Watch off";
  el("#mac-stop").hidden = !engaged;
  el("#mac-start").disabled = engaged || !selected().length || !access?.accessibility;
  panel.querySelector("fieldset").disabled = engaged;
  el("#mac-note").textContent = phase === "permission" ? "Accessibility is required. Practice stays available."
    : phase === "unavailable" ? "Watch stopped. Check permissions or continue offline." : "";
  if (access) el("#mac-permissions").textContent = access.checked
    ? "Accessibility " + (access.accessibility ? "allowed" : "off") + " · Screen Recording " +
      (access.screen ? "allowed" : "off") + " (unused)"
    : "Permissions unavailable · Continue offline";
}
async function refresh() {
  try { access = await api.status(); }
  catch { access = { checked: false, selected: [], phase: "off" }; }
  render(access);
}
if (page !== "onboarding") {
  panel.hidden = true;
  el("#mac-scope").hidden = true;
}
el('[data-view="' + page + '"]').setAttribute("aria-current", "page");
document.addEventListener("click", event => {
  const link = event.target.closest("a[href]");
  const target = event.target.closest("[data-view]")?.dataset.view;
  if (page === "builder" && link?.hasAttribute("download") && link.protocol === "blob:") return;
  if (link && !link.getAttribute("href").startsWith("#")) {
    event.preventDefault();
    const dest = new URL(link.href).pathname.split("/").at(-1).split(".")[0];
    api.open(dest === "pip-demo" ? "practice" : dest);
  } else if (target && target !== page) api.open(target);
  else if (event.target.closest('[data-t="finish"]')) api.open("practice");
}, true);
panel.addEventListener("change", () => render());
el("#mac-start").onclick = () => api.watch(selected());
el("#mac-stop").onclick = () => api.watch(null);
el("#mac-check").onclick = refresh;
api.onChange(render);
api.onExpand(() => { panel.open = true; panel.scrollIntoView({ block: "start" }); });
void refresh();
const mount = { onboarding: "mountOnboarding", insights: "mountInsights", builder: "mountBuilder" };
const mod = await import("./desktop/" + page + ".mjs");
await mod[mount[page]]();
