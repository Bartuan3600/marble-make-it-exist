"""What discovery may know about a working day: which kind of thing was opened, which label filled which column, when.

Never a value, a file name with its number, or a keystroke. Two sources:
* Eti's own files on this Mac: finished table runs (`table-runs.json`) and work learned by hand (`habits.json`).
* A step log, one JSON object per line. Nothing in the app writes one yet; the evaluation does.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Dict, FrozenSet, Iterable, List, Optional, Tuple

PIP = Path.home() / "Library/Application Support/Pip"
VERBS = ("open", "fill", "save", "draft")
KEYS = {"t", "app", "verb", "what", "from", "to"}
IDLE = timedelta(minutes=10)        # first guess


@dataclass(frozen=True)
class Step:
    at: datetime
    app: str
    verb: str
    what: str                               # "commission statement", "Commission log"
    edge: Optional[Tuple[str, str]] = None  # ("Commission due", "Commission")

    @property
    def shape(self) -> Tuple[str, str, str]:
        return (self.app, self.verb, self.what)


@dataclass(frozen=True)
class Episode:
    """One time the work was done: its steps in order, each once."""
    at: datetime
    shapes: Tuple[Tuple[str, str, str], ...]
    edges: FrozenSet[Tuple[str, str]]

    @property
    def target(self) -> Optional[str]:
        return next((what for _, verb, what in self.shapes if verb == "fill"), None)


def plain(text: Any) -> str:
    """Names without their numbers, so "Nordlicht 1101.pdf" of November and of December are one thing."""
    return " ".join(re.sub(r"\d+", "#", str(text)).split())[:80]


def read_log(lines: Iterable[str]) -> List[Step]:
    """A line with any other key is refused, not trimmed: nothing with a value may get in by accident."""
    out = []
    for line in filter(str.strip, lines):
        raw = json.loads(line)
        if not isinstance(raw, dict) or set(raw) - KEYS or raw.get("verb") not in VERBS:
            raise ValueError("This step has something discovery must not see.")
        edge = (plain(raw["from"]), plain(raw["to"])) if raw.get("from") and raw.get("to") else None
        out.append(Step(_time(raw["t"]), plain(raw["app"]), raw["verb"], plain(raw["what"]), edge))
    return sorted(out, key=lambda s: s.at)


def split(steps: List[Step]) -> List[Episode]:
    """A new episode starts after ten quiet minutes, or with the next thing opened after a save or a draft."""
    groups: List[List[Step]] = []
    for step in steps:
        last = groups[-1][-1] if groups else None
        if last is None or step.at - last.at > IDLE or (last.verb in ("save", "draft") and step.verb == "open"):
            groups.append([])
        groups[-1].append(step)
    return [Episode(g[0].at, tuple(dict.fromkeys(s.shape for s in g)), frozenset(s.edge for s in g if s.edge))
            for g in groups]


def history(folder: Path = PIP) -> List[Episode]:
    """What Eti kept anyway. Work that was taken back does not count."""
    out: Dict[Tuple[str, str], Episode] = {}

    def add(at: datetime, source: str, target: str, pairs: Iterable[Tuple[Any, Any]]) -> None:
        edges = frozenset((plain(a), plain(b)) for a, b in pairs)
        shapes = (("Document", "open", plain(source)), ("Table", "fill", plain(target)))
        out.setdefault((plain(target), at.date().isoformat()), Episode(at, shapes, edges))

    habits = _load(folder / "habits.json")
    for habit in habits.get("habits", []) if isinstance(habits, dict) else []:
        if habit.get("title"):
            for day in habit.get("days", []):
                add(_time(day + "T09:00:00"), habit["title"], habit["table"],
                    [(f["labels"][0], f["header"]) for f in habit.get("fields", [])])
    runs = _load(folder / "table-runs.json")
    for run in runs if isinstance(runs, list) else []:
        if run.get("outcome") == "done" and any(r.get("state") == "verified" for r in run.get("rows", [])):
            add(_time(run["startedAt"]), run["sourceTable"], run["table"],
                [(c["source"], c["destination"]) for c in run.get("columns", [])])
    return sorted(out.values(), key=lambda e: e.at)


def _load(path: Path) -> Any:
    try:
        return json.loads(path.read_text("utf-8"))
    except (OSError, ValueError):
        return None


def _time(text: str) -> datetime:
    at = datetime.fromisoformat(str(text).replace("Z", "+00:00"))
    return at.astimezone().replace(tzinfo=None) if at.tzinfo else at
