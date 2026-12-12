"""A practice ERP: one entry form (the draft) and a list of postings. Fictional, in memory, for this Mac only.

It behaves like a real ledger where that matters for Eti: it wants its own formats (11/2026, 1240.00), it refuses a
statement that is posted already, and a posting is never deleted, only reversed by a second one.
"""
from __future__ import annotations

import re
import threading
from dataclasses import asdict, dataclass
from typing import Any, Dict, List, Optional

FIELDS = ("statement", "partner", "period", "amount")
LABELS = {"statement": "Statement no.", "partner": "Partner", "period": "Period", "amount": "Amount in EUR"}
_PERIOD = re.compile(r"(0[1-9]|1[0-2])/20\d\d")
_AMOUNT = re.compile(r"\d{1,9}\.\d\d")


class LedgerError(Exception):
    """The ERP refused, with a sentence for the person."""


@dataclass(frozen=True)
class Posting:
    number: int
    statement: str
    partner: str
    period: str
    amount: str
    reverses: Optional[int] = None      # this posting takes back another one
    reversed_by: Optional[int] = None   # and this one was taken back


class Ledger:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._draft: Dict[str, str] = dict.fromkeys(FIELDS, "")
        self._postings: List[Posting] = []
        self._next = 5001

    def state(self) -> Dict[str, Any]:
        with self._lock:
            return {"draft": dict(self._draft), "postings": [asdict(p) for p in self._postings]}

    def type(self, field: str, text: str) -> Dict[str, str]:
        if field not in FIELDS or not isinstance(text, str) or len(text) > 80:
            raise LedgerError("This field does not exist or the text is too long.")
        with self._lock:
            self._draft[field] = text
            return dict(self._draft)

    def clear(self) -> None:
        with self._lock:
            self._draft = dict.fromkeys(FIELDS, "")

    def post(self) -> Posting:
        """Posts what is in the form, as the button does."""
        with self._lock:
            draft = {k: v.strip() for k, v in self._draft.items()}
            missing = [LABELS[k] for k in FIELDS if not draft[k]]
            if missing:
                raise LedgerError(f"Missing: {', '.join(missing)}.")
            if not _PERIOD.fullmatch(draft["period"]):
                raise LedgerError("Period must look like 11/2026.")
            if not _AMOUNT.fullmatch(draft["amount"]) or float(draft["amount"]) == 0:
                raise LedgerError("Amount must look like 1240.00.")
            if any(p.statement == draft["statement"] and p.reverses is None and p.reversed_by is None
                   for p in self._postings):
                raise LedgerError(f"{draft['statement']} is posted already.")
            posting = self._add(Posting(self._next, **draft))
            self._draft = dict.fromkeys(FIELDS, "")
            return posting

    def reverse(self, number: int) -> Posting:
        with self._lock:
            index = next((i for i, p in enumerate(self._postings) if p.number == number), None)
            if index is None:
                raise LedgerError(f"There is no posting {number}.")
            old = self._postings[index]
            if old.reverses is not None or old.reversed_by is not None:
                raise LedgerError(f"Posting {number} cannot be reversed again.")
            back = self._add(Posting(self._next, old.statement, old.partner, old.period, "-" + old.amount, reverses=number))
            self._postings[index] = Posting(**{**asdict(old), "reversed_by": back.number})
            return back

    def _add(self, posting: Posting) -> Posting:
        self._postings.append(posting)
        self._next += 1
        return posting
