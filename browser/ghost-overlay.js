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

// Soft Ambient warm palette (no teal): Honey Gold #F4D36B, Warm Ochre #B08734, Deep Bronze #6B4E08,
// Butter Cream #F5EFA6, Deep Espresso #3B2D03 on warm cream surfaces.
export const GHOST_CSS =
  ".pip-ghost-active{color:#6B4E08 !important;font-style:italic;background:#FBF7EC !important;" +
  "outline:1px dashed #B08734;outline-offset:1px;border-radius:8px}" +
  ".pip-ghost-invalid{background:#F5EFA6 !important;outline:2px solid #B08734 !important;outline-offset:1px;border-radius:8px}" +
  ".pip-edit-cue{display:block;margin-top:6px;padding:6px 10px;width:fit-content;max-width:100%;" +
  "font-size:13px;line-height:1.35;color:#3B2D03;background:#F5EFA6;border:1px solid #F4D36B;" +
  "border-left:3px solid #B08734;border-radius:10px}" +
  ".pip-edit-cue[hidden]{display:none}";

const DATE_RE = /^(\d{4})-(\d{2})-(\d{2})$/;

/** A real calendar date in YYYY-MM-DD form (what <input type="date"> holds). */
export function isValidDateValue(v) {
  const m = DATE_RE.exec(String(v ?? "").trim());
  if (!m) return false;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const dt = new Date(Date.UTC(y, mo - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}

/** Browser DOM parent (parentElement / parentNode); the old fake-only ".parent" stays as last resort. */
const parentOf = (n) => n?.parentElement || n?.parentNode || n?.parent || null;

const isDateField = (fieldId) => /date/i.test(String(fieldId));

/** Short inline cue for a user-edited field that cannot be approved yet (null = approvable). */
export function fieldProblem(fieldId, value, el = null) {
  const v = String(value ?? "");
  const date = isDateField(fieldId);
  if (v.trim() === "") return date ? "Enter a valid follow-up date before running." : "Enter a reminder draft before running.";
  if (date) {
    if (!isValidDateValue(v)) return "Enter a valid follow-up date (YYYY-MM-DD).";
    const min = el?.getAttribute?.("min");
    const max = el?.getAttribute?.("max");
    if ((min && isValidDateValue(min) && v.trim() < min) || (max && isValidDateValue(max) && v.trim() > max)) {
      return "Enter a follow-up date" + (min ? " from " + min : "") + (max ? " to " + max : "") + ".";
    }
  }
  return null;
}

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
      cue: null,
    });
  }

  function currentValue(e) {
    return e.el && isOpen ? String(e.el.value ?? "") : e.ghost;
  }

  /** The user's explicit edit, or null while the field still shows the untouched suggestion. */
  function userValue(e) {
    if (!e.el || !isOpen) return null;
    if (e.userEdited || e.ownValue) return String(e.el.value ?? "");
    return null;
  }

  function showCue(e, text) {
    if (!e.el) return;
    if (text === null) {
      e.el.classList?.remove("pip-ghost-invalid");
      if (e.cue) e.cue.hidden = true;
      return;
    }
    e.el.classList?.add("pip-ghost-invalid");
    if (!e.cue && typeof e.el.ownerDocument?.createElement === "function") {
      const c = e.el.ownerDocument.createElement("div");
      c.className = "pip-edit-cue";
      c.setAttribute?.("role", "status");
      c.dataset.pipCue = e.fieldId;
      // Place the cue right below the field (or its wrapping <label>), using the real DOM parent links.
      const label = e.el.closest?.("label");
      const anchor = label && parentOf(label) ? label : e.el;
      const host = parentOf(anchor);
      if (typeof anchor.after === "function") anchor.after(c);
      else if (host?.insertBefore) host.insertBefore(c, anchor.nextSibling ?? null);
      else host?.append?.(c);
      e.cue = c;
    }
    if (e.cue) {
      e.cue.textContent = text;
      e.cue.hidden = false;
    }
  }

  function listen(e) {
    e.el.addEventListener?.("input", e.onInput);
    e.el.addEventListener?.("change", e.onInput);
  }

  function removeCue(e) {
    e.el?.classList?.remove("pip-ghost-invalid");
    e.cue?.remove?.();
    e.cue = null;
  }

  function problems() {
    const out = [];
    for (const e of entries) {
      const uv = userValue(e);
      if (uv === null) continue;
      const problem = fieldProblem(e.fieldId, uv, e.el);
      if (problem) out.push({ field_id: e.fieldId, label: e.label, value: uv, cue: problem });
    }
    return out;
  }

  function syncCues() {
    const bad = new Map(problems().map((x) => [x.field_id, x.cue]));
    for (const e of entries) if (e.el && isOpen) showCue(e, bad.get(e.fieldId) ?? null);
  }

  function cleanup(restore) {
    for (const e of entries) {
      if (!e.el) continue;
      if (e.onInput) {
        e.el.removeEventListener?.("input", e.onInput);
        e.el.removeEventListener?.("change", e.onInput);
      }
      e.onInput = null;
      removeCue(e);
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
        if (e.original.trim() !== "" || (e.userEdited && e.original !== e.ghost)) {
          // The user already wrote something here (or explicitly cleared it earlier): never clobber it.
          e.ownValue = true;
          e.userEdited = true;
          e.onInput = () => {
            e.userEdited = true;
            syncCues();
          };
          listen(e);
          continue;
        }
        e.el.value = e.ghost;
        e.el.dataset.pipGhostValue = e.ghost;
        mute(e.el, true);
        e.onInput = () => {
          e.userEdited = true;
          mute(e.el, false);
          syncCues();
        };
        listen(e);
      }
      syncCues();
      return this.shownFieldIds();
    },
    /**
     * Carry the user's explicit edits (field_id -> value) into a freshly opened session, e.g. after the
     * preview was closed and reopened. A cleared field stays cleared instead of getting the ghost back.
     */
    restoreEdits(edits) {
      if (!isOpen || !edits) return;
      for (const e of entries) {
        if (!e.el || !(e.fieldId in edits)) continue;
        e.el.value = edits[e.fieldId];
        e.userEdited = true;
        e.ownValue = true;
        mute(e.el, false);
      }
      syncCues();
    },
    /**
     * A document-level capture listener sees an input / change event BEFORE the field's own handler.
     * The owner calls this first so the edit (typing, paste, clear) is already the pending value when the
     * review card is refreshed. Returns true when the event came from one of this session's fields.
     */
    noteInput(target) {
      if (!isOpen || !target) return false;
      const e = entries.find((x) => x.el && (x.el === target || x.el.contains?.(target)));
      if (!e) return false;
      e.userEdited = true;
      mute(e.el, false);
      syncCues();
      return true;
    },
    shownFieldIds: () => entries.filter((e) => e.el && !e.ownValue).map((e) => e.fieldId),
    editedFieldIds: () => entries.filter((e) => e.userEdited).map((e) => e.fieldId),
    /**
     * Final value per field_id: inline edit > ghost. Fields with no DOM element keep the ghost value.
     * An explicitly cleared / edited field keeps its own value, even when empty (distinct from untouched).
     */
    values() {
      const out = {};
      for (const e of entries) {
        const uv = userValue(e);
        if (uv !== null) {
          out[e.fieldId] = uv;
          continue;
        }
        const v = currentValue(e);
        if (v !== "") out[e.fieldId] = v;
      }
      return out;
    },
    /** Explicit user edits (field_id -> current value, may be ""), for carrying across close / reopen. */
    userEdits() {
      const out = {};
      for (const e of entries) {
        const uv = userValue(e);
        if (uv !== null) out[e.fieldId] = uv;
      }
      return out;
    },
    /** Edited fields that are empty, whitespace-only or invalid: approval must wait for a valid edit. */
    problems,
    syncCues,
    /** Commit: ghost values become normal field values; returns values for ExecutionRequest.edited_values. */
    accept() {
      const out = {};
      for (const [k, v] of Object.entries(this.values())) if (v !== "") out[k] = v;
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
