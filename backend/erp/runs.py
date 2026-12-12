"""The rows to post come from Eti's own list of table runs: only rows that were written and read back."""
from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any, Dict, List

RUNS = Path.home() / "Library/Application Support/Pip/table-runs.json"
COLUMNS = {"statement": {"statement"}, "partner": {"insurer", "partner"}, "period": {"period"}, "amount": {"commission"}}
SAMPLE = [
    {"statement": "COM-1101", "partner": "Nordlicht", "period": "Nov 2026", "amount": "€1,240.00"},
    {"statement": "COM-1102", "partner": "Alpenrose", "period": "Nov 2026", "amount": "€860.50"},
    {"statement": "COM-1103", "partner": "Hafenblick", "period": "Nov 2026", "amount": "€2,315.00"},
    {"statement": "COM-1104", "partner": "Meridian", "period": "Nov 2026", "amount": "€640.00"},
]


def load(path: Path = RUNS) -> List[Dict[str, Any]]:
    """Newest first. A missing or broken file is an empty list."""
    try:
        runs = json.loads(path.read_text("utf-8"))
    except (OSError, ValueError):
        return []
    runs = [r for r in runs if isinstance(r, dict)] if isinstance(runs, list) else []
    return sorted(runs, key=lambda r: str(r.get("startedAt", "")), reverse=True)


def commission_rows(runs: List[Dict[str, Any]]) -> List[Dict[str, str]]:
    """The newest finished commission run that was not taken back, as rows for the ERP."""
    for run in runs:
        if run.get("outcome") != "done":
            continue
        names = [re.sub(r"\W+", " ", str(c.get("destination", ""))).strip().lower() for c in run.get("columns", [])]
        place = {key: next((i for i, n in enumerate(names) if n in wanted), None) for key, wanted in COLUMNS.items()}
        if None in place.values():
            continue
        return [{key: row["values"][i] for key, i in place.items()} for row in run.get("rows", [])
                if row.get("state") == "verified" and len(row.get("values", [])) == len(names)]
    return []
