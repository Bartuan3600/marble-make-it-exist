// Appended to the sandboxed desk preload at build time. Keep Watch IPC in
// the isolated world. The practice renderer gets no callable capture bridge.
window.addEventListener("DOMContentLoaded", () => {
  const settings = document.querySelector("#settings");
  const home = document.querySelector("#home");
  const previews = document.createElement("section");
  previews.innerHTML = '<div class="actions" style="flex-wrap:wrap">' +
    '<button class="secondary" data-preview="onboarding">Welcome &amp; judge deck</button>' +
    '<button class="secondary" data-preview="insights">Insights &amp; routines</button>' +
    '<button class="secondary" data-preview="builder">Routine builder</button></div>' +
    '<p class="muted" style="margin-top:8px">Offline previews with fictional data. Close the preview to return.</p>';
  home.append(previews);
  for (const button of previews.querySelectorAll("button")) {
    button.addEventListener("click", event => {
      if (event.isTrusted && !home.hidden) ipcRenderer.send("windows:preview", button.dataset.preview);
    });
  }

  const section = document.createElement("section");
  section.id = "windows-watch";
  section.style.cssText = "margin:22px 0;padding:20px;border:1px solid var(--line);border-radius:16px;background:var(--surface)";
  section.innerHTML = '<h2>Windows Watch</h2>' +
    '<p class="muted" style="margin:8px 0 16px">Windows Watch reads real app windows. After a two-second pause, Pip checks visible static labels ' +
    'in an allowed foreground app. Recall simulates suggestions offline. Only counts appear here. No screenshots, sending or changes to apps.</p>' +
    '<label>Allowed app names, separated by commas<input type="text" autocomplete="off" spellcheck="false" maxlength="1024" ' +
    'placeholder="Outlook, Chrome, Excel, Slack" style="width:100%;margin-top:6px;border:1px solid var(--line);padding:10px;border-radius:8px"></label>' +
    '<label class="row"><input type="checkbox"><span>Allow this session for synthetic data only. Any window of a listed app can be read. ' +
    'Keep private and sensitive content closed.</span></label>' +
    '<div class="actions"><button type="button" class="primary" disabled>Start Windows Watch</button>' +
    '<button type="button" class="secondary" disabled>Stop</button></div>' +
    '<p role="status" style="margin-top:14px">Off</p>' +
    '<p class="muted">Leaving Settings, hiding or minimizing Pip, or locking Windows stops Watch.</p>';
  settings.querySelector(".actions").before(section);
  const [apps, consent] = section.querySelectorAll("input");
  const [start, stop] = section.querySelectorAll("button");
  const status = section.querySelector('[role="status"]');
  const update = () => { start.disabled = apps.disabled || !consent.checked || !apps.value.trim(); };
  apps.addEventListener("input", () => { consent.checked = false; update(); });
  consent.addEventListener("change", update);
  start.addEventListener("click", event => {
    if (!event.isTrusted || start.disabled || settings.hidden || !consent.checked) return;
    start.disabled = true;
    ipcRenderer.send("windows:watch", { apps: apps.value, consent: true });
  });
  stop.addEventListener("click", () => ipcRenderer.send("windows:watch", null));
  new MutationObserver(() => {
    if (settings.hidden) {
      consent.checked = false;
      apps.value = "";
      update();
      ipcRenderer.send("windows:watch", null);
    }
  }).observe(settings, { attributes: true, attributeFilter: ["hidden"] });
  ipcRenderer.on("windows:state", (_event, { state, pauses, suggestions }) => {
    const active = state === "on" || state === "starting";
    apps.disabled = consent.disabled = active;
    stop.disabled = !active;
    if (!active) consent.checked = false;
    update();
    status.textContent = ({
      starting: "Starting local Recall…",
      on: "Reading allowed apps · " + pauses + " read pauses · " + suggestions + " simulated suggestions",
      unavailable: "Off · Check the app names and the bundled Windows reader.",
      off: "Off",
    })[state];
  });
});
