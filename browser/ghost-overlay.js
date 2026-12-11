/**
 * Muted ghost-text preview helper for browser form fields (Marble Invoice Desk).
 * Applied only after the user opens Pip's pill offer.
 */
export function applyGhostFields(doc, ghostFields = []) {
  const applied = [];
  for (const field of ghostFields) {
    const el = doc.getElementById(field.field_id) || doc.querySelector(`[data-pip-field="${field.field_id}"]`);
    if (!el) continue;
    el.dataset.pipGhostValue = field.value;
    if ("placeholder" in el) {
      el.placeholder = field.value;
    }
    el.classList?.add("pip-ghost-active");
    applied.push(field.field_id);
  }
  return applied;
}

export function clearGhostFields(doc) {
  const nodes = doc.querySelectorAll?.(".pip-ghost-active") || [];
  for (const el of nodes) {
    delete el.dataset.pipGhostValue;
    el.classList?.remove("pip-ghost-active");
  }
}
