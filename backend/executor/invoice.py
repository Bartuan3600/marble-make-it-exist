"""An opt-in fast path for the two local practice invoices, in a private Chrome page."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack

from backend.executor.browser_adapter import BrowserDesktop
from backend.executor.desk import INVOICE_IDS, UPSTREAM, receipt_text

# All selectors belong to the stock Marble desk. No selectors, URLs or JavaScript
# come from the client or the model. Opening the desk leaves every case untouched.
DESK_URL = (UPSTREAM / "app/index.html").as_uri()
READY = """ids => active === null && el('case').hidden &&
    ['date', 'body', 'saveDate', 'saveDraft'].every(id => el(id) && !el(id).disabled) &&
    ids.every(id => records.filter(r => r.id === id && r.result === 'Open').length === 1 &&
      [...el('queue').children].filter(b => b.textContent.startsWith(id + ' · ')).length === 1)"""

# The final check and the one save run synchronously in the isolated page.
# Verify both the visible receipt and the value the desk actually stored.
SAVE = """({id, draft, value, expected}) => {
    if (active !== null || !el('case').hidden) return false;
    const matches = [...el('queue').children].filter(b => b.textContent.startsWith(id + ' · '));
    if (matches.length !== 1) return false;
    matches[0].click();
    if (active?.id !== id || active.result !== 'Open' || !el('heading').textContent.endsWith(' / ' + id))
        return false;
    el('read').click();
    el(draft ? 'draft' : 'follow').open = true;
    const field = el(draft ? 'body' : 'date');
    const save = el(draft ? 'saveDraft' : 'saveDate');
    if (!field.getClientRects().length || !save.getClientRects().length ||
        field.disabled || save.disabled || field.value) return false;
    field.value = value;
    if (field.value !== value) return false;
    save.click();
    return active.id === id && active[draft ? 'body' : 'date'] === value &&
        active.result === expected && el('status').textContent === 'Status: ' + expected &&
        el('notice').textContent === 'Saved locally.';
}"""


class InvoiceDesk:
    """One offline browser on its own thread. Playwright objects stay on that thread."""

    def __init__(self):
        self.worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix="invoice")
        self.stack = ExitStack()
        self.pending = None
        self.page = None
        self.usable = False

    def prepare(self):
        # Called under the executor lock. No proposal or user content is passed in.
        if self.pending is None or (self.pending.done() and not self.usable):
            self.pending = self.worker.submit(self._open)

    def _open(self):
        self.usable = False
        try:
            if self.page is None:
                self.page = self.stack.enter_context(BrowserDesktop()).new_page()
            self.page.goto(DESK_URL, timeout=5000)
            self.usable = self.page.evaluate(READY, sorted(INVOICE_IDS))
        except Exception:  # noqa: BLE001 - only this read-only phase can fall back to the screen
            self.stack.close()
            self.page = None

    def ready(self):
        if self.pending is None:
            return False
        self.pending.result()
        return self.usable

    def save(self, case_id, action, value, progress, check_active):
        if case_id not in INVOICE_IDS or action not in ("schedule_followup", "draft_reminder"):
            raise RuntimeError("Unknown invoice field.")
        return self.worker.submit(self._save, case_id, action, value, progress, check_active).result()

    def _save(self, case_id, action, value, progress, check_active):
        try:
            progress("Check " + case_id)
            if self.page.url != DESK_URL or not self.page.evaluate(READY, [case_id]):
                raise RuntimeError("The practice invoice changed. Review it again.")
            expected = receipt_text(action, case_id, value, None)
            draft = action == "draft_reminder"
            progress("Save draft" if draft else "Save follow-up")
            check_active()
            try:
                saved = self.page.evaluate(SAVE, {"id": case_id, "draft": draft, "value": value, "expected": expected})
            except Exception as exc:
                raise RuntimeError("Save outcome unknown. Check the desk before retrying.") from exc
            if not saved:
                raise RuntimeError("Could not verify the saved invoice. Check it before retrying.")
            try:
                frame = self.page.screenshot(timeout=2000)
            except Exception:  # noqa: BLE001 - the save is already verified
                frame = None
            progress("Verified on screen", frame)
            return expected
        finally:
            # The next request always sees a fresh copy. No save is ever retried.
            self._open()

    def close(self):
        self.worker.submit(self.stack.close).result()
        self.worker.shutdown()
