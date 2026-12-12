"""A made-up quarter in an insurance broker's office, as a step log: three jobs that repeat, and plenty that does not."""
from __future__ import annotations

import json
from datetime import datetime, timedelta
from typing import Dict, List, Tuple

REPEATS = {"Commission log": "every month", "Delivery log": "every Monday", "Claims list": None}

_JOBS: Dict[str, Tuple[str, List[Tuple[str, str]]]] = {
    "Commission log": ("commission statement", [("Statement no.", "Statement"), ("Insurer", "Insurer"),
                                                ("Commission due", "Commission")]),
    "Delivery log": ("delivery note", [("Delivery note no.", "Note"), ("Sender", "From"), ("Order no.", "Order")]),
    "Claims list": ("claim form", [("Claim no.", "Claim"), ("Policy no.", "Policy")]),
    "Budget 2027": ("price list", [("Item", "Item"), ("Price", "Cost")]),
    "Guest list": ("registration form", [("Name", "Guest")]),
}


def quarter() -> List[str]:
    lines: List[str] = []

    def put(at: datetime, app: str, verb: str, what: str, edge: Tuple[str, str] = ("", "")) -> None:
        step = {"t": at.isoformat(), "app": app, "verb": verb, "what": what}
        lines.append(json.dumps({**step, **({"from": edge[0], "to": edge[1]} if edge[0] else {})}))

    def job(day: str, table: str, rows: int = 2, mail: bool = False) -> None:
        at = datetime.fromisoformat(day)
        kind, edges = _JOBS[table]
        for _ in range(rows):
            put(at, "Preview", "open", kind)
            for edge in edges:
                at += timedelta(seconds=20)
                put(at, "Numbers", "fill", table, edge)
        put(at, "Mail", "draft", "summary") if mail else put(at, "Numbers", "save", table)

    for day in ("2026-09-03T09:10", "2026-10-02T14:00", "2026-11-03T09:30", "2026-12-02T10:00"):
        job(day, "Commission log", rows=4, mail=True)
    for day in ("2026-11-09", "2026-11-16", "2026-11-23", "2026-11-30", "2026-12-07"):
        job(day + "T08:40", "Delivery log")
    for day in ("2026-10-06", "2026-10-28", "2026-11-04", "2026-12-09"):      # often, but with no rhythm
        job(day + "T11:00", "Claims list", rows=1)
    # Not a routine: a lot on one day, twice in total, and reading without filling anything.
    for hour in (9, 10, 11, 13, 14, 15):
        job(f"2026-11-12T{hour:02d}:00", "Budget 2027")
    for day in ("2026-10-12", "2026-12-01"):
        job(day + "T16:00", "Guest list")
    for day in ("2026-11-02", "2026-11-05", "2026-11-10", "2026-11-18", "2026-11-25", "2026-12-03"):
        put(datetime.fromisoformat(day + "T12:30"), "Preview", "open", "lunch menu")
    return lines
