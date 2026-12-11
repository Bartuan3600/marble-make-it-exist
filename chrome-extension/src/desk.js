import { createGhostSession } from "../../browser/ghost-overlay.js";
import { FIXTURES, supported } from "./config.js";
import { mountReplyEditor } from "./reply.js";

// Everything that knows about the host app lives here. The surface never scans page text,
// takes screenshots, reads a case pack, or picks a workflow from the wording of a reply.
export function invoiceDesk(doc) {
  const ui = {};
  for (const id of ["queue", "case", "heading", "msg", "status", "read", "body", "date",
                    "draft", "follow", "saveDate", "saveDraft", "notice", "reset", "load"]) {
    ui[id] = doc.getElementById(id);
    if (!ui[id]) return null;
  }
  if (doc.title !== "Marble · Invoice desk" || ui.date.type !== "date" || ui.body.tagName !== "TEXTAREA" ||
      !ui.case.contains(ui.read) || !ui.case.contains(ui.msg) ||
      !ui.draft.contains(ui.body) || !ui.follow.contains(ui.date)) return null;

  let editor;
  function selected() {
    if (!supported(doc.URL) || doc.hidden || ui.case.hidden ||
        ui.status.textContent !== "Status: Open") return null;
    const row = FIXTURES.find(f => ui.heading.textContent === f.name + " / " + f.id);
    if (!row || ui.msg.textContent !== row.reply ||
        ui.queue.querySelector('[aria-pressed="true"]')?.textContent !== row.id + " · " + row.name) return null;
    return row;
  }

  function snapshot() {
    const row = selected();
    if (!row) return null;
    const submitted = editor?.submitted;
    if (editor?.editing ? submitted?.caseId !== row.id : ui.msg.hidden) return null;
    return { caseId: row.id, caseTitle: row.name, visibleText: submitted?.text ?? row.reply, replyVisible: true };
  }

  function field(proposal) {
    if (proposal.ghost_fields?.length !== 1) return null;
    const [{ field_id: id }] = proposal.ghost_fields;
    if (proposal.action_type === "schedule_followup" && id === "followup-date") {
      return { id, input: ui.date, button: ui.saveDate };
    }
    if (proposal.action_type === "draft_reminder" && id === "reminder-draft") {
      return { id, input: ui.body, button: ui.saveDraft };
    }
    return null;
  }

  function preview(proposal) {
    const { id, input, button } = field(proposal);
    // Restrict even the shared selector resolver to this exact control.
    const ghost = createGhostSession({ querySelector: sel => input.matches(sel) ? input : null }, proposal);
    ghost.open();
    const valid = () => Boolean(input.value.trim() && input.validity.valid && !ghost.problems().length);
    return {
      input, button, valid,
      release: () => ghost.accept(),
      value: () => ghost.values()[id] || "",
      discard() {
        // A host app might switch records before we see it. Never restore an old
        // value into a newly populated form.
        if (input.dataset.pipGhost && input.value !== input.dataset.pipGhostValue) ghost.accept();
        else ghost.dismiss();
      },
      commit() {
        if (snapshot()?.caseId !== proposal.case_id || !button.isConnected || !input.isConnected ||
            button.disabled || !valid()) return null;
        const value = ghost.accept()[id];
        const expected = input === ui.date ? "Follow-up on " + value : "Reminder drafted";
        button.click();
        if (ui.notice.textContent !== "Saved locally." || ui.status.textContent !== "Status: " + expected) {
          return null;
        }
        return input === ui.date ? expected : "Draft saved · No email sent";
      }
    };
  }

  function listen(signal, actions) {
    const capture = { signal, capture: true };
    editor = mountReplyEditor(ui.read, selected, actions, signal);
    signal.addEventListener("abort", () => { editor = null; }, { once: true });
    ui.queue.addEventListener("click", actions.reset, capture);
    ui.queue.addEventListener("click", editor.refresh, { signal });
    ui.reset.addEventListener("click", actions.reset, capture);
    ui.reset.addEventListener("click", editor.refresh, { signal });
    ui.load.addEventListener("change", actions.reset, capture);
    ui.load.addEventListener("change", editor.refresh, { signal });
    for (const button of [ui.saveDate, ui.saveDraft]) {
      button.addEventListener("click", () => actions.manualSave(button), capture);
      button.addEventListener("click", () => {
        if (!selected()) editor.refresh();
      }, { signal });
    }
    ui.read.addEventListener("click", e => {
      if (e.isTrusted && !editor.editing && snapshot()) actions.read();
    }, { signal });
    doc.addEventListener("visibilitychange", () => { if (doc.hidden) actions.reset(); }, { signal });
    for (const type of ["pointerdown", "pointermove", "wheel"]) {
      doc.addEventListener(type, actions.activity, { ...capture, passive: true });
    }
    for (const type of ["beforeinput", "input", "compositionstart"]) {
      doc.addEventListener(type, e => actions.typing(e.target), capture);
    }
    doc.addEventListener("keydown", e => {
      if (e.target !== editor.host || e.key === "Escape") actions.key(e);
    }, capture);
  }
  return {
    snapshot, preview, listen, supports: p => Boolean(field(p)),
    hasInput: p => Boolean(field(p)?.input.value.trim()),
    get submission() { return editor?.submitted ?? null; },
    feedback: (text, retry) => editor?.feedback(text, retry)
  };
}
