"""From episodes to proposals. Same table, similar steps, at least three different days. All numbers are first guesses."""
from __future__ import annotations

import hashlib
from dataclasses import dataclass
from statistics import median
from typing import List, Optional, Sequence, Tuple

from .steps import Episode

SIMILAR = 0.75
MIN_DAYS = 3        # six rows in one sitting are one time, not six
MIN_RHYTHM = 4      # say nothing about a rhythm before
WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")


@dataclass(frozen=True)
class Proposal:
    id: str
    title: str
    apps: Tuple[str, ...]
    fills: Tuple[str, ...]
    days: Tuple[str, ...]
    rhythm: Optional[str]       # "every month"; nil: too early to say, or no rhythm

    @property
    def reason(self) -> str:
        return f"You did this on {len(self.days)} days" + (f", {self.rhythm}" if self.rhythm else "")


def similarity(a: Episode, b: Episode) -> float:
    """Half the order of the steps, half which label fills which column. Another table is other work."""
    if not a.target or a.target != b.target or not a.edges or not b.edges:
        return 0.0
    order = 2 * _common(a.shapes, b.shapes) / (len(a.shapes) + len(b.shapes))
    return 0.5 * order + 0.5 * len(a.edges & b.edges) / len(a.edges | b.edges)


def _common(a: Sequence, b: Sequence) -> int:
    row = [0] * (len(b) + 1)
    for x in a:
        before = row[:]
        for i, y in enumerate(b):
            row[i + 1] = before[i] + 1 if x == y else max(before[i + 1], row[i])
    return row[-1]


def rhythm(days: Sequence[str]) -> Optional[str]:
    """Only a clear one. It is said to the person; it never starts anything."""
    from datetime import date
    dates = sorted({date.fromisoformat(d) for d in days})
    if len(dates) < MIN_RHYTHM:
        return None
    gaps = [(b - a).days for a, b in zip(dates, dates[1:])]
    middle = median(gaps)
    if median(abs(g - middle) for g in gaps) > 0.2 * middle or max(gaps) > 2 * middle + 3:
        return None
    if 27 <= middle <= 32:
        return "every month"
    if middle == 7 and len({d.weekday() for d in dates}) == 1:
        return f"every {WEEKDAYS[dates[0].weekday()]}"
    if middle == 7:
        return "every week"
    if middle == 1 and max(gaps) <= 4:
        return "nearly every working day"
    return None


def find(episodes: Sequence[Episode]) -> List[Proposal]:
    """Most often first. An episode joins a group only if it is similar to every member, so groups cannot drift."""
    groups: List[List[Episode]] = []
    for episode in sorted(episodes, key=lambda e: e.at):
        fitting = [(min(similarity(episode, other) for other in group), group) for group in groups]
        best = max(fitting, key=lambda f: f[0], default=(0.0, []))
        if best[0] >= SIMILAR:
            best[1].append(episode)
        elif episode.target and episode.edges:
            groups.append([episode])
    out = []
    for group in groups:
        days = tuple(sorted({e.at.date().isoformat() for e in group}))
        if len(days) < MIN_DAYS:
            continue
        newest = group[-1]
        source = next((what for _, verb, what in newest.shapes if verb == "open"), "")
        fills = tuple(sorted(to for _, to in newest.edges))
        out.append(Proposal(
            id=hashlib.sha256("\n".join((newest.target or "", *fills)).encode()).hexdigest()[:16],
            title=f"{source} → {newest.target}" if source else f"Fill {newest.target}",
            apps=tuple(dict.fromkeys(app for app, _, _ in newest.shapes)), fills=fills, days=days, rhythm=rhythm(days)))
    return sorted(out, key=lambda p: (-len(p.days), p.title))
