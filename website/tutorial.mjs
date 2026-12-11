// Guided tutorial: a pure state machine (no DOM). app.mjs paints it; tests drive it directly.
// Rules: Watch starts OFF · one Pip pill · INV-204 edit -> save -> Undo · INV-118 stays draft-only.
// Nothing here talks to a network, a mail transport or another app.
import { CASES, caseById } from "./data.mjs";

export const MIN_PAUSE_MS = 600;
export const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

export function initialState() {
  return {
    watch: false,
    active: "INV-204",
    read: {},
    typing: false,
    quiet: null,
    offer: null,      // { caseId }
    card: false,      // details (Trust Card) open
    edit: null,       // value in the card's editable field
    pending: null,    // "saving" while Pip "works" (Brille)
    confirm: null,    // { caseId, draft } for INV-118
    records: { "INV-204": { followup: null }, "INV-118": { draft: null, status: "open" } },
    undo: null,       // { caseId, prev }
    receipt: null,    // { caseId, text, kind }
    waved: [],
    progress: { watch: false, review204: false, saved204: false, undo204: false, draft118: false },
  };
}

const clearOffer = (s) => ({ ...s, offer: null, card: false, edit: null, pending: null, confirm: null });

export function reduce(state, action) {
  const s = state;
  switch (action.type) {
    case "toggleWatch": {
      const watch = !s.watch;
      const next = watch ? { ...s, watch } : clearOffer({ ...s, watch, quiet: null });
      return { ...next, progress: { ...next.progress, watch: next.progress.watch || watch } };
    }
    case "select": {
      if (!caseById(action.id) || action.id === s.active) return s;
      return clearOffer({ ...s, active: action.id, quiet: null, receipt: s.receipt });
    }
    case "read":
      return { ...s, read: { ...s.read, [s.active]: !s.read[s.active] } };
    case "typing":
      return { ...s, typing: Boolean(action.typing), quiet: action.typing && s.watch ? "typing" : s.quiet };
    case "pause": {
      if (!s.watch || s.offer || s.confirm || s.pending) return s;
      if (!s.read[s.active]) return { ...s, quiet: "no_reply" };
      if (s.typing) return { ...s, quiet: "typing" };
      if ((Number(action.ms) || 0) < MIN_PAUSE_MS) return { ...s, quiet: "too_soon" };
      if (s.waved.includes(s.active)) return { ...s, quiet: "waved" };
      if (isHandled(s, s.active)) return { ...s, quiet: "handled" };
      return { ...s, quiet: null, offer: { caseId: s.active }, receipt: null };
    }
    case "review": {
      if (!s.offer || s.card) return s;
      const c = caseById(s.offer.caseId);
      return {
        ...s, card: true, edit: s.edit ?? c.proposal.field.value,
        progress: { ...s.progress, review204: s.progress.review204 || c.id === "INV-204" },
      };
    }
    case "closeCard":
      return s.card ? { ...s, card: false } : s;
    case "edit":
      return s.card && !s.pending && !s.confirm ? { ...s, edit: String(action.value ?? "") } : s;
    case "save": {
      if (!s.card || !s.offer || s.pending || s.confirm || !canSave(s)) return s;
      const c = caseById(s.offer.caseId);
      if (c.kind === "draft") return { ...s, confirm: { caseId: c.id, draft: s.edit } };
      return { ...s, pending: "saving" };
    }
    case "finishSave": {
      if (s.pending !== "saving" || !s.offer) return s;
      const id = s.offer.caseId;
      const prev = s.records[id];
      return {
        ...clearOffer(s),
        records: { ...s.records, [id]: { ...prev, followup: s.edit } },
        undo: { caseId: id, prev },
        receipt: { caseId: id, kind: "saved", text: "Follow-up on " + s.edit + " · Saved locally (practice)" },
        progress: { ...s.progress, saved204: s.progress.saved204 || id === "INV-204" },
      };
    }
    case "keepDraft":
    case "confirmSend": {
      if (!s.confirm) return s;
      const id = s.confirm.caseId;
      const prev = s.records[id];
      const text = action.type === "keepDraft"
        ? "Draft kept in this tab. Nothing was sent."
        : "Practice only: nothing was sent. This page has no mail transport, so " + id + " stays a draft.";
      return {
        ...clearOffer(s),
        records: { ...s.records, [id]: { draft: s.confirm.draft, status: "draft" } },
        undo: { caseId: id, prev },
        receipt: { caseId: id, kind: "draft", text },
        progress: { ...s.progress, draft118: true },
      };
    }
    case "undo": {
      if (!s.undo) return s;
      const id = s.undo.caseId;
      return {
        ...s,
        records: { ...s.records, [id]: s.undo.prev },
        undo: null,
        receipt: { caseId: id, kind: "undone", text: "Undone. " + id + " is back to how it was." },
        progress: { ...s.progress, undo204: s.progress.undo204 || id === "INV-204" },
      };
    }
    case "waveOff": {
      if (s.confirm) return reduce(s, { type: "keepDraft" });
      if (s.card) return { ...s, card: false };
      if (s.offer) return { ...clearOffer(s), waved: [...s.waved, s.offer.caseId], quiet: "waved" };
      return s;
    }
    case "reset":
      return initialState();
    default:
      return s;
  }
}

export function isHandled(s, id) {
  const r = s.records[id];
  return id === "INV-204" ? Boolean(r.followup) : r.status === "draft";
}

export function canSave(s) {
  if (!s.offer || s.edit == null) return false;
  const c = caseById(s.offer.caseId);
  return c.kind === "followup" ? DATE_RE.test(s.edit) && !Number.isNaN(Date.parse(s.edit)) : s.edit.trim().length > 0;
}

/** Mascot accessory state: sleeping (Watch off) · idle (Normal) · peek/asking (Lupe) · working (Brille) · done. */
export function mascotState(s) {
  if (!s.watch) return "sleeping";
  if (s.pending) return "working";
  if (s.confirm) return "asking";
  if (s.card) return "working";
  if (s.offer) return "peek";
  if (s.receipt && s.receipt.kind !== "undone") return "done";
  return "idle";
}

const QUIET = {
  typing: "Waiting while you type",
  no_reply: "Watching quietly",
  too_soon: "Watching quietly",
  waved: "Quiet for this invoice until Reset",
  handled: "Nothing left to do here",
};

/** The one Pip pill. Returns plain data; app.mjs paints it. */
export function pillView(s) {
  if (!s.watch) return { visible: false, text: "", badge: null, actions: [] };
  if (s.pending) return { visible: true, text: "Saving the follow-up…", badge: "Simulated", actions: [] };
  if (s.confirm) return { visible: true, text: "Send it, or keep it as a draft?", badge: "Simulated", actions: [] };
  if (s.offer) {
    const c = caseById(s.offer.caseId);
    return {
      visible: true, text: c.proposal.pillText, badge: "Simulated", hint: "Alt ↑",
      actions: s.card ? [] : [{ id: "review", label: "Review", primary: true }, { id: "waveOff", label: "Not now" }],
    };
  }
  if (s.receipt) {
    return { visible: true, text: s.receipt.text, badge: "Simulated", actions: s.undo ? [{ id: "undo", label: "Undo" }] : [] };
  }
  return { visible: true, text: QUIET[s.quiet] || "Watching quietly", badge: null, actions: [] };
}

/** Next step of the guided walkthrough. */
export const GUIDE = Object.freeze([
  { key: "watch", text: "Turn Watch on to wake Pip (or press Ctrl Shift Space)." },
  { key: "review204", text: "On INV-204, read the latest reply, pause, then choose Review." },
  { key: "saved204", text: "Change the follow-up date (try 16 December) and Save." },
  { key: "undo204", text: "Choose Undo to put INV-204 back." },
  { key: "draft118", text: "Open INV-118, review the reminder draft, then Keep draft or Confirm & Send (nothing is sent)." },
]);

export function guideStep(s) {
  const i = GUIDE.findIndex((g) => !s.progress[g.key]);
  return i === -1 ? { index: GUIDE.length, done: true, text: "Tutorial complete. Reset to try again." } : { index: i, done: false, text: GUIDE[i].text };
}

/** Keyboard map. Enter and Tab never approve anything. */
export function keyToAction(e, s) {
  const key = e.key;
  const inField = Boolean(e.inField);
  if (e.ctrlKey && e.shiftKey && (key === " " || e.code === "Space")) return { type: "toggleWatch" };
  if (key === "Escape") return s.confirm || s.card || s.offer ? { type: "waveOff" } : null;
  if (inField) return null;
  if (e.altKey && key === "ArrowUp") return s.card ? { type: "closeCard" } : s.offer ? { type: "review" } : null;
  return null;
}

export { CASES };
