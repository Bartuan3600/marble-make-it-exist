import { MAX_REPLY } from "./config.js";

// This editor is the only source of new text. Nothing is copied from the page into it.
export function mountReplyEditor(anchor, selected, actions, signal) {
  const doc = anchor.ownerDocument;
  const host = doc.createElement("span");
  host.id = "pip-reply-editor";
  const root = host.attachShadow({ mode: "open" });
  const add = (parent, tag, id, text) => {
    const node = doc.createElement(tag);
    if (id) node.id = "pip-" + id;
    if (text) node.textContent = text;
    if (tag === "button") node.type = "button";
    parent.append(node);
    return node;
  };
  add(root, "style", "", `
    :host([hidden]), [hidden] { display: none !important }
    :host { font: 15px/1.45 system-ui; color: #192f31 }
    button, textarea { font: inherit; color: inherit; border: 1px solid #799084; border-radius: 6px }
    button { padding: 8px 13px; background: white; cursor: pointer; font-weight: 600 }
    button:enabled:hover { background: #e4f2dc }
    :focus-visible { outline: 3px solid #b6570c; outline-offset: 3px }
    #pip-try-reply { margin: 4px 0 }
    section { margin: 10px 0 16px; padding: 14px; border-left: 4px solid #719256; background: #f5f8ee }
    label { font-weight: 650 }
    small, output { display: block; color: #39544c; font-size: 14px }
    textarea { display: block; width: 100%; box-sizing: border-box; margin: 10px 0; resize: vertical; padding: 8px }
    #pip-check-reply { color: white; background: #194f44; border-color: #194f44; margin-right: 8px }
    #pip-check-reply:enabled:hover { background: #103c32 }
    #pip-check-reply:disabled { background: #526963; cursor: default }
    output:not(:empty) { margin-top: 8px }
  `);
  const start = add(root, "button", "try-reply", "Try another reply");
  const panel = add(root, "section");
  const label = add(panel, "label", "", "Synthetic customer reply");
  add(panel, "small", "reply-help", "Use made-up text only. Check reply sends it to the local practice API.");
  const input = add(panel, "textarea", "practice-reply");
  label.htmlFor = input.id;
  input.setAttribute("aria-describedby", "pip-reply-help");
  input.rows = 2;
  input.maxLength = MAX_REPLY;
  input.autocomplete = "off";
  input.spellcheck = false;
  const check = add(panel, "button", "check-reply", "Check reply");
  const original = add(panel, "button", "original-reply", "Back to original");
  const status = add(panel, "output", "reply-status");
  anchor.after(host);

  let submitted = null;
  function show(open) {
    submitted = null;
    host.toggleAttribute("data-editing", open);
    start.hidden = open;
    panel.hidden = !open;
    input.value = "";
    check.disabled = true;
    status.textContent = "";
  }
  function refresh() {
    show(false);
    host.hidden = !selected();
  }
  function invalidate() {
    if (submitted) {
      submitted = null;
      actions.reset(); // invalidate queued notices and paired approvals before the next event
      status.textContent = "Reply changed. Check it again to review a new suggestion.";
    }
    check.disabled = !input.value.trim();
  }
  root.addEventListener("click", e => {
    if (!e.isTrusted || e.detail > 1 || !selected() || !actions.enabled()) return;
    if (e.target === start || e.target === original) {
      actions.reset();
      show(e.target === start);
      (panel.hidden ? start : input).focus();
    } else if (e.target === check && !check.disabled && !panel.hidden) {
      submitted = { caseId: selected().id, text: input.value };
      check.disabled = true;
      status.textContent = "Checking locally…";
      actions.read();
    }
  });
  for (const type of ["beforeinput", "input", "compositionstart"]) input.addEventListener(type, invalidate);
  signal.addEventListener("abort", () => host.remove(), { once: true });
  refresh();
  return {
    host, refresh,
    get editing() { return !panel.hidden; },
    get submitted() {
      return host.isConnected && !host.hidden && !panel.hidden && input.value === submitted?.text ? submitted : null;
    },
    feedback(text, retry = false) {
      if (!this.submitted) return;
      status.textContent = text;
      check.disabled = !retry;
    }
  };
}
