"""Stats from the diary (#55): real counts only, zero is a valid answer.

Counted per offer (proposal id), so a retried approval counts once. Repeat offers ("Same for the
other 3?") are not work: each target is its own offer. Returns counts, ids and routine names only,
never screen or note text.
"""
from __future__ import annotations

from collections import Counter
from datetime import date, timedelta
from typing import Any, Callable, Dict, List, Optional, Tuple

from backend.recall.repeat import is_repeat_entry

PERIODS = ("today", "week", "all")
METHOD = ("An estimate, not a measurement. Minutes saved = for each task done and not undone, the manual time of that action (the routine "
          "option's manual_seconds, else the routine's, else the length of the recorded manual run it was learned "
          "from), minus the run time the executor measured when it reported one; tasks without any manual time "
          "count 0 and are listed in tasks_without_estimate.")


def period_days(period: str, today: date) -> Tuple[Optional[str], Optional[str]]:
    if period not in PERIODS:
        raise ValueError(f"period must be one of {', '.join(PERIODS)}")
    if period == "today":
        return today.isoformat(), today.isoformat()
    if period == "week":
        return (today - timedelta(days=6)).isoformat(), today.isoformat()
    return None, None


def _pid(e: Dict[str, Any]) -> str:
    return str(e.get("proposal_id") or f"{e['session_id']}|{e['case_id']}|{e.get('option_id')}")


def compute(entries: List[Dict[str, Any]], all_entries: List[Dict[str, Any]], today: date,
            manual_seconds: Callable[[Optional[str], Optional[str]], Tuple[Optional[float], str]],
            routine_name: Callable[[Optional[str]], str]) -> Dict[str, Any]:
    offers = {_pid(e): e for e in entries if e["kind"] == "offered" and not is_repeat_entry(e)}
    done: Dict[str, Dict[str, Any]] = {}
    undone, run_ms, stopped = set(), {}, set()
    for e in entries:
        if is_repeat_entry(e) or not e.get("routine_id"):
            continue
        pid = _pid(e)
        if e["kind"] in ("accepted", "finished"):
            done.setdefault(pid, e)
            ms = (e.get("detail") or {}).get("run_ms")
            if e["kind"] == "finished" and isinstance(ms, (int, float)):
                run_ms[pid] = float(ms)
        elif e["kind"] == "undone" and pid in done:
            undone.add(pid)
        elif e["kind"] == "stopped":
            stopped.add(pid)
    finished = {_pid(e) for e in entries if e["kind"] == "finished"}
    for pid in stopped - finished:
        done.pop(pid, None)  # #101: a run that stopped before the end is not a task done
    auto = {p for p in done if (offers.get(p, {}).get("detail") or {}).get("auto")}
    asked = sum(1 for e in offers.values() if (e.get("detail") or {}).get("popup"))
    held: Counter = Counter(str(e.get("text") or "").split(" ")[0] for e in entries if e["kind"] == "held_back")
    seconds, without, sources = 0.0, 0, Counter()
    for pid, e in done.items():
        if pid in undone:
            continue
        sec, source = manual_seconds(e.get("routine_id"), e.get("option_id"))
        if sec is None:
            without += 1
            continue
        sources[source] += 1
        seconds += max(0.0, float(sec) - run_ms.get(pid, 0.0) / 1000.0)
    top = Counter(e.get("routine_id") for p, e in done.items() if p not in undone)
    n_done = len(done)
    by_type: Counter = Counter()
    by_routine_action: Counter = Counter()
    for p, e in done.items():
        atype = str(offers.get(p, e).get("action_type") or e.get("action_type") or "")
        by_type[atype] += 1
        by_routine_action[(e.get("routine_id"), atype)] += 1
    return {
        "tasks_done": n_done,
        "done_without_asking": len(auto),
        "asked": asked,
        "held_back": dict(held),
        "held_back_total": sum(held.values()),
        "undone": len(undone),
        "stopped": len(stopped),
        "undo_rate": round(len(undone) / n_done, 3) if n_done else 0.0,
        "minutes_saved": round(seconds / 60.0, 1),
        "minutes_saved_method": METHOD,
        "manual_time_sources": dict(sources),
        "tasks_without_estimate": without,
        "top_routines": [{"routine_id": r, "name": routine_name(r), "done": n} for r, n in top.most_common(3)],
        "done_by_action": dict(by_type),
        "done_by_routine_action": [{"routine_id": r, "action_type": a, "done": n}
                                   for (r, a), n in by_routine_action.items()],
        "day_streak": day_streak(all_entries, today),
    }


def day_streak(entries: List[Dict[str, Any]], today: date) -> int:
    """Days in a row with at least one task done, ending today (or yesterday when today has none yet)."""
    days = {e.get("day") for e in entries if e["kind"] in ("accepted", "finished") and not is_repeat_entry(e)
            and e.get("day")}
    d = today if today.isoformat() in days else today - timedelta(days=1)
    n = 0
    while d.isoformat() in days:
        n += 1
        d -= timedelta(days=1)
    return n
