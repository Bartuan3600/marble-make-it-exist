/**
 * Muted ghost-text overlay for the real Invoice Desk form fields.
 *
 * Ghost values (Proposal.ghost_fields) are written INTO the real field with muted styling,
 * only after the user opens Pip's offer. The first inline edit turns that field into the
 * user's own value, which then overrides the ghost when executing.
 */

/** contracts field_id -> real DOM selectors (first match wins). */
export const FIELD_SELECTORS = {
  "followup-date": ['[data-pip-field="followup-date"]', "#followup-date", "#date"],
  "reminder-draft": ['[data-pip-field="reminder-draft"]', "#reminder-draft", "#body"],
};

export const GHOST_CSS =
  ".pip-ghost-active{color:#8a9a90 !important;font-style:italic;background:#f5f8ee !important;" +
  "outline:1px dashed #9fbf4a;outline-offset:1px}";

function selectorsFor(fieldId) {
  const safe = String(fieldId).replace(/[^a-zA-Z0-9_-]/g, "");
  return [...(FIELD_SELECTORS[fieldId] || []), '[data-pip-field="' + safe + '"]', "#" + safe];
}

export function findGhostElement(doc, fieldId) {
  for (const sel of selectorsFor(fieldId)) {
    const el = doc.querySelector?.(sel);
    if (el) return el;
  }
  return null;
}

function mute(el, on) {
  if (on) {
    el.classList?.add("pip-ghost-active");
    el.dataset.pipGhost = "true";
  } else {
    el.classList?.remove("pip-ghost-active");
    delete el.dataset.pipGhost;
    delete el.dataset.pipGhostValue;
  }
}

/**
 * One ghost session = one proposal for one invoice. Created when the user opens the offer.
 * Lifecycle: open() -> (user edits inline) -> accept() | dismiss().
 */
export function createGhostSession(doc, proposal) {
  const caseId = proposal?.case_id ?? "";
  const entries = [];
  let isOpen = false;

  for (const g of proposal?.ghost_fields || []) {
    if (!g || typeof g.field_id !== "string" || typeof g.value !== "string") continue;
    entries.push({
      fieldId: g.field_id,
      label: g.label || g.field_id,
      ghost: g.value,
      el: findGhostElement(doc, g.field_id),
      original: "",
      userEdited: false,
      ownValue: false,
      details: null,
      detailsWasOpen: false,
      onInput: null,
    });
  }

  function cleanup(restore) {
    for (const e of entries) {
      if (!e.el) continue;
      if (e.onInput) e.el.removeEventListener?.("input", e.onInput);
      e.onInput = null;
      if (restore && !e.userEdited && isOpen) e.el.value = e.original;
      mute(e.el, false);
      if (restore && e.details && !e.detailsWasOpen && !e.userEdited) e.details.open = false;
    }
    isOpen = false;
  }

  return {
    caseId,
    get isOpen() {
      return isOpen;
    },
    /** Render ghost values into the real fields. Returns the field_ids that show a ghost. */
    open() {
      if (isOpen) return this.shownFieldIds();
      isOpen = true;
      for (const e of entries) {
        if (!e.el) continue;
        e.original = e.el.value ?? "";
        const det = e.el.closest?.("details");
        if (det) {
          e.details = det;
          e.detailsWasOpen = Boolean(det.open);
          det.open = true;
        }
        if (e.original.trim() !== "") {
          // The user already wrote something here: never clobber it.
          e.ownValue = true;
          e.userEdited = true;
          continue;
        }
        e.el.value = e.ghost;
        e.el.dataset.pipGhostValue = e.ghost;
        mute(e.el, true);
        e.onInput = () => {
          e.userEdited = true;
          mute(e.el, false);
        };
        e.el.addEventListener?.("input", e.onInput);
      }
      return this.shownFieldIds();
    },
    shownFieldIds: () => entries.filter((e) => e.el && !e.ownValue).map((e) => e.fieldId),
    editedFieldIds: () => entries.filter((e) => e.userEdited).map((e) => e.fieldId),
    /** Final value per field_id: inline edit > ghost. Fields with no DOM element keep the ghost value. */
    values() {
      const out = {};
      for (const e of entries) {
        const v = e.el && isOpen ? String(e.el.value ?? "") : e.ghost;
        if (v !== "") out[e.fieldId] = v;
      }
      return out;
    },
    /** Commit: ghost values become normal field values; returns values for ExecutionRequest.edited_values. */
    accept() {
      const out = this.values();
      cleanup(false);
      return out;
    },
    /** Reject the preview: restore untouched fields; inline edits stay (they are the user's own text). */
    dismiss() {
      cleanup(true);
    },
  };
}

// ---- Back-compat helpers (original skeleton API) -------------------------------------------
const legacy = new WeakMap();
export function applyGhostFields(doc, ghostFields = []) {
  legacy.get(doc)?.dismiss();
  const s = createGhostSession(doc, { case_id: "", ghost_fields: ghostFields });
  legacy.set(doc, s);
  return s.open();
}
export function clearGhostFields(doc) {
  legacy.get(doc)?.dismiss();
  legacy.delete(doc);
}
