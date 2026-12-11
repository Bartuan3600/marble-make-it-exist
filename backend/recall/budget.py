"""Adaptive quiet budget (#55): how many interruptions per rolling hour, from the person's answers.

The budget holds back interruptions only, never work: done-notes of things Pip may do on its
own and replies to a note do not count (their diary offers carry popup False). The hourly limit
rises by one after STREAK_UP accepted pop-ups in a row and falls by one after WAVE_DOWN wave-offs
(or "no") in a row, within [min(LOW, base), max(HIGH, base)]. Only answers to pop-ups from the
last LOOKBACK_MS on the scenario clock count. Learning questions never pop up on their own.
"""
from __future__ import annotations

from typing import Any, Dict, List

from backend.recall.repeat import is_repeat_entry

STREAK_UP = 3
WAVE_DOWN = 2
LOW, HIGH = 1, 6
LOOKBACK_MS = 24 * 3_600_000


def adapt(base: int, entries: List[Dict[str, Any]], now_ms: int) -> Dict[str, Any]:
    """-> {"base", "limit", "accepts_in_row", "wave_offs_in_row", "answers"} from one session's diary."""
    lo, hi = min(LOW, base), max(HIGH, base)
    popups = {e.get("proposal_id"): e for e in entries if e["kind"] == "offered" and e.get("proposal_id")
              and (e.get("detail") or {}).get("popup")}
    limit, acc, wav, seen, answers = base, 0, 0, set(), 0
    for e in entries:
        pid = e.get("proposal_id")
        if pid not in popups or pid in seen or now_ms - int(e.get("ts_ms") or 0) > LOOKBACK_MS:
            continue
        text = str(e.get("text") or "").lower()
        if e["kind"] in ("accepted", "finished") or (e["kind"] == "answered" and not text.startswith("answered: no")):
            if is_repeat_entry(e) and e["kind"] == "finished":
                continue
            acc, wav = acc + 1, 0
            if acc >= STREAK_UP:
                limit, acc = min(hi, limit + 1), 0
        elif e["kind"] == "waved_off" or (e["kind"] == "answered" and text.startswith("answered: no")):
            wav, acc = wav + 1, 0
            if wav >= WAVE_DOWN:
                limit, wav = max(lo, limit - 1), 0
        else:
            continue
        seen.add(pid)
        answers += 1
    return {"base": base, "limit": limit, "accepts_in_row": acc, "wave_offs_in_row": wav, "answers": answers}
