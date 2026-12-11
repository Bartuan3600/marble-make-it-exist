// Read-only accessibility bridge for Marble's disposable kiosk. The title is
// observable over xdotool without exposing a remote debugging port.
(() => {
  const { caseId, value } = /*EXPECTED*/ {};
  const get = id => document.getElementById(id);
  function refresh() {
    const controls = {};
    function add(name, el) {
      if (!el || el.disabled || !el.getClientRects().length) return;
      const r = el.getBoundingClientRect();
      controls[name] = [r.left, r.top, r.right, r.bottom].map(Math.round);
    }
    const state = { controls };
    if (get("queue")) {
      const current = get("queue").querySelector('[aria-pressed="true"]');
      const account = Array.from(get("queue").children).find(b => b.textContent.startsWith(caseId + ' · '));
      if (!current) add("account", account);
      if (current && current === account && get("heading").textContent.endsWith(" / " + caseId)) {
        if (get("msg").hidden) add("read", get("read"));
        else {
          for (const id of ["follow", "draft"]) add(id, get(id).querySelector("summary"));
          if (get("follow").open) for (const id of ["date", "saveDate"]) add(id, get(id));
          if (get("draft").open) for (const id of ["body", "saveDraft"]) add(id, get(id));
          state.filled = get("date").value === value || get("body").value === value;
          if (get("notice").textContent === "Saved locally." && state.filled) {
            state.receipt = get("status").textContent.slice("Status: ".length);
          }
        }
      }
    } else if (get("item").textContent.startsWith(caseId + ' · ')) {
      for (const id of ["budget", "vendor"]) add(id, get(id));
      for (const btn of get("routes").children) add(btn.textContent, btn);
      state.facts = get("facts").innerText;
      state.receipt = get("receipt").textContent;
    }
    document.title = "Pip " + JSON.stringify(state);
  }
  for (const name of ["load", "resize", "scroll", "click", "input", "toggle"])
    window.addEventListener(name, () => requestAnimationFrame(refresh), true);
  refresh();
})();
