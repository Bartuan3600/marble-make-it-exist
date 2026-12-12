"""Posts rows Eti already filled and checked into the ERP. Plain code, no model.

One yes covers exactly the rows of one plan. Every field is read back before the Post button, every posting after it.
The first thing that does not match stops the run. Undo reverses only this run's postings, newest first.
"""
from __future__ import annotations

import json
import re
import threading
import time
import unicodedata
import urllib.error
import urllib.request
import uuid
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, Iterable, List, Mapping, Optional, Protocol, Tuple

from backend.loopback import is_local, open_url

from .ledger import FIELDS, LABELS, Ledger, LedgerError

_MONTHS = {name: number for number, names in enumerate((
    "jan january januar", "feb february februar", "mar march mär märz maerz", "apr april", "may mai", "jun june juni",
    "jul july juli", "aug august", "sep sept september", "oct october okt oktober", "nov november",
    "dec december dez dezember"), 1) for name in names.split()}


def erp_period(text: str) -> Optional[str]:
    """"Nov 2026", "November 2026", "11/2026" and "2026-11" are 11/2026. nil for anything else: never guess."""
    text = " ".join(unicodedata.normalize("NFC", text).split())
    if m := re.fullmatch(r"([^\W\d_]+)\.? (20\d\d)", text):
        month = _MONTHS.get(m[1].lower())
        return f"{month:02d}/{m[2]}" if month else None
    if m := re.fullmatch(r"(\d{1,2})[/.](20\d\d)", text):
        month, year = int(m[1]), m[2]
    elif m := re.fullmatch(r"(20\d\d)-(\d\d)", text):
        month, year = int(m[2]), m[1]
    else:
        return None
    return f"{month:02d}/{year}" if 1 <= month <= 12 else None


def erp_amount(text: str) -> Optional[str]:
    """"€1,240.00" and "1.240,00 €" are 1240.00. Another currency, a minus or an unclear number is nil."""
    number = re.sub(r"^(?:€|EUR)|(?:€|EUR)$", "", "".join(unicodedata.normalize("NFKC", text).split()))
    if re.fullmatch(r"\d{1,9}", number):
        return f"{int(number)}.00"
    for group, point in ((",", "."), (".", ",")):
        g, p = re.escape(group), re.escape(point)
        if re.fullmatch(rf"(?:\d{{1,3}}(?:{g}\d{{3}})+|\d{{1,9}}){p}\d\d", number):
            whole, cents = number.replace(group, "").split(point)
            return f"{int(whole)}.{cents}"
    return None


class ERP(Protocol):
    """What Eti needs from an ERP. A real one gets its own adapter; the rules above it stay the same."""
    def state(self) -> Dict[str, Any]: ...
    def type(self, field: str, text: str) -> Any: ...
    def clear(self) -> Any: ...
    def post(self) -> Any: ...
    def reverse(self, number: int) -> Any: ...


class HttpERP:
    """The practice ERP over HTTP on this Mac."""
    def __init__(self, url: str) -> None:
        if not is_local(url):
            raise ValueError("The practice ERP runs on this Mac only.")
        self.url = url.rstrip("/")

    def _ask(self, path: str, body: Optional[Dict[str, Any]] = None) -> Any:
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.url + path, data, {"Content-Type": "application/json"})
        try:
            with open_url(request, 5) as reply:
                return json.loads(reply.read())
        except urllib.error.HTTPError as error:
            with error:
                try:
                    reason = json.loads(error.read()).get("error")
                except (ValueError, AttributeError):
                    reason = None
            raise LedgerError(reason or "The ERP refused.") from None

    def state(self) -> Dict[str, Any]: return self._ask("/api/state")
    def type(self, field: str, text: str) -> Any: return self._ask("/api/type", {"field": field, "text": text})
    def clear(self) -> Any: return self._ask("/api/clear", {})
    def post(self) -> Any: return self._ask("/api/post", {})
    def reverse(self, number: int) -> Any: return self._ask("/api/reverse", {"number": number})


@dataclass
class Line:
    values: Dict[str, str]              # in the ERP's own formats
    state: str = "pending"              # pending | posted | unsure | reversed
    number: Optional[int] = None


@dataclass
class Plan:
    lines: List[Line]
    left_out: List[Tuple[str, str]]     # statement, why
    id: str = field(default_factory=lambda: uuid.uuid4().hex)


@dataclass
class Result:
    outcome: str                        # done | stopped | failed
    message: str
    lines: List[Line]


def _open_postings(state: Mapping[str, Any]) -> Dict[str, Dict[str, Any]]:
    return {p["statement"]: p for p in state["postings"] if p["reverses"] is None and p["reversed_by"] is None}


def _matches(posting: Mapping[str, Any], values: Mapping[str, str]) -> bool:
    return all(posting[k] == values[k] for k in FIELDS)


class Poster:
    """One job at a time. `pace`: seconds after each field, so a person can follow and press Stop."""
    def __init__(self, erp: ERP, pace: float = 0.0, tell: Callable[[str], None] = lambda _: None) -> None:
        self.erp, self.pace, self.tell = erp, pace, tell
        self._stop = threading.Event()
        self._used: set = set()
        self._lock = threading.Lock()

    def plan(self, rows: Iterable[Mapping[str, str]]) -> Plan:
        """Reads only. What is unclear or already in the ERP is left to the person, with the reason."""
        there, lines, left, seen = _open_postings(self.erp.state()), [], [], set()
        for row in rows:
            name = str(row.get("statement", "")).strip()
            values = {"statement": name, "partner": str(row.get("partner", "")).strip(),
                      "period": erp_period(str(row.get("period", ""))), "amount": erp_amount(str(row.get("amount", "")))}
            bad = [LABELS[k] for k in FIELDS if not values[k]]
            if bad:
                left.append((name or "A row", f"unclear: {', '.join(bad)}"))
            elif name in seen:
                left.append((name, "twice in the list"))
            elif name in there:
                same = _matches(there[name], values)  # type: ignore[arg-type]
                left.append((name, "posted already" if same else "posted already with other values, please check"))
            else:
                lines.append(Line(values))            # type: ignore[arg-type]
            seen.add(name)
        return Plan(lines, left)

    def stop(self) -> None:
        self._stop.set()

    def run(self, plan: Plan, approved: str) -> Result:
        """`approved` is the id of the plan the person said yes to. A yes works once, for that plan only."""
        with self._lock:
            if approved != plan.id or plan.id in self._used or not plan.lines:
                return Result("failed", "This plan has no fresh yes. Nothing was posted.", plan.lines)
            self._used.add(plan.id)
            self._stop.clear()
            try:
                if any(self.erp.state()["draft"].values()):
                    return Result("failed", "Someone is typing in the form. Nothing was posted.", plan.lines)
                for index, line in enumerate(plan.lines, 1):
                    self.tell(f"{line.values['statement']} · {index} of {len(plan.lines)}")
                    problem = self._enter(line)
                    if problem:
                        outcome = "stopped" if problem == "Stopped." else "failed"
                        done = sum(x.state == "posted" for x in plan.lines)
                        return Result(outcome, f"{problem} {done} of {len(plan.lines)} posted.", plan.lines)
            except (OSError, LedgerError, ValueError) as error:
                done = sum(x.state == "posted" for x in plan.lines)
                return Result("failed", f"{error} {done} of {len(plan.lines)} posted.", plan.lines)
            return Result("done", f"{len(plan.lines)} posted, each one read back.", plan.lines)

    def _enter(self, line: Line) -> Optional[str]:
        """nil: posted and read back. Otherwise why the run ends here."""
        typed = dict.fromkeys(FIELDS, "")
        for name in FIELDS:
            if self._stop.is_set():
                self._tidy(typed)
                return "Stopped."
            if self.erp.state()["draft"] != typed:
                return "Someone changed the form, so I left it."
            self.erp.type(name, line.values[name])
            typed[name] = line.values[name]
            time.sleep(self.pace)
        if self._stop.is_set():
            self._tidy(typed)
            return "Stopped."
        if self.erp.state()["draft"] != typed:
            return "Someone changed the form, so I left it."
        try:
            self.erp.post()
        except LedgerError:
            self._tidy(typed)       # refused: nothing was posted
            raise
        except OSError:
            pass                    # no answer: never post again, look what is there
        line.state = "unsure"
        found = _open_postings(self.erp.state()).get(line.values["statement"])
        if found is None or not _matches(found, line.values):
            return f"{line.values['statement']} does not read back. Please check it in the ERP."
        line.state, line.number = "posted", found["number"]
        time.sleep(self.pace)
        return None

    def _tidy(self, typed: Dict[str, str]) -> None:
        """Empties the form, but only of what this run typed."""
        if self.erp.state()["draft"] == typed:
            self.erp.clear()

    def undo(self, result: Result) -> Result:
        """Reverses this run. All its postings are checked first: one changed posting, and nothing is touched."""
        with self._lock:
            mine = [x for x in result.lines if x.state == "posted"]
            try:
                there = _open_postings(self.erp.state())
                for line in mine:
                    found = there.get(line.values["statement"])
                    if not found or found["number"] != line.number or not _matches(found, line.values):
                        return Result("failed", f"{line.values['statement']} was changed in the ERP, so I left all of them.",
                                      result.lines)
                for line in reversed(mine):
                    self.erp.reverse(line.number or 0)
                    if line.values["statement"] in _open_postings(self.erp.state()):
                        return Result("failed", f"{line.values['statement']} is still open. Please check it.", result.lines)
                    line.state = "reversed"
            except (OSError, LedgerError, ValueError) as error:
                return Result("failed", str(error), result.lines)
            return Result("done", f"{len(mine)} reversed.", result.lines)


__all__ = ["ERP", "HttpERP", "Ledger", "Line", "Plan", "Poster", "Result", "erp_amount", "erp_period"]
