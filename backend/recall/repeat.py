"""Repeat offers: "Same for the other 3?".

Code finds exact repeats in the session diary: the same accepted/finished action
(same card + option + action type) on 2 different cases, or on 1 case when the
notice lists similar open cases (`open_cases`). The offer only lists targets; it
never runs them as a batch. Each target gets its own notice, its own evidence run
and its own code check before anything happens.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple

REPEAT_PREFIX = "repeat:"  # diary option_id marker for repeat offers (kept apart from real offers)
UNDOABLE = ("schedule_followup", "route_purchase")  # the executor can undo these
MIN_DONE = 2


Shape = Tuple[str, str, str]  # (routine_id, option_id, action_type)


@dataclass
class RepeatPlan:
    shape: Shape
    done: List[str]
    targets: List[Dict[str, str]] = field(default_factory=list)  # [{case_id, label, checked}]
    trigger: str = "two_done"  # two_done | open_cases


def is_repeat_entry(e: Dict[str, Any]) -> bool:
    return str(e.get("option_id") or "").startswith(REPEAT_PREFIX)


def allowed(card: Optional[dict], option: Optional[dict]) -> bool:
    """Only actions that can be undone, or that wait for the person (send confirmation)."""
    if not card or not option:
        return False
    atype = option["action"]["type"]
    if atype in UNDOABLE:
        return True
    return atype == "draft_reminder" and bool((card.get("limits") or {}).get("confirm_before_sending"))


def done_shapes(entries: List[Dict[str, Any]]) -> Dict[Shape, List[str]]:
    """Shape -> case ids where it was accepted/finished and not undone (oldest first)."""
    state: Dict[Tuple[Shape, str], bool] = {}
    order: List[Tuple[Shape, str]] = []
    last_shape: Dict[str, Shape] = {}
    for e in entries:
        if is_repeat_entry(e) or not e.get("case_id"):
            continue
        if e["kind"] in ("accepted", "finished") and e.get("routine_id") and e.get("option_id"):
            shape = (e["routine_id"], e["option_id"], e.get("action_type") or "")
            key = (shape, e["case_id"])
            if key not in state:
                order.append(key)
            state[key] = True
            last_shape[e["case_id"]] = shape
        elif e["kind"] == "undone" and e["case_id"] in last_shape:
            state[(last_shape[e["case_id"]], e["case_id"])] = False
    out: Dict[Shape, List[str]] = {}
    for shape, case_id in order:
        if state[(shape, case_id)]:
            out.setdefault(shape, []).append(case_id)
    return out


def declined(entries: List[Dict[str, Any]], shape: Shape) -> bool:
    marker = REPEAT_PREFIX + shape[1]
    return any(e.get("option_id") == marker and e.get("routine_id") == shape[0] and (
        e["kind"] == "waved_off" or (e["kind"] == "answered" and e["text"].lower().startswith("answered: no")))
        for e in entries)


def offered_cases(entries: List[Dict[str, Any]], shape: Shape) -> List[str]:
    """Cases where Pip offered the same option this session (in order)."""
    out: List[str] = []
    for e in entries:
        if e["kind"] == "offered" and not is_repeat_entry(e) and e.get("routine_id") == shape[0] \
                and e.get("option_id") == shape[1] and e["case_id"] and e["case_id"] not in out:
            out.append(e["case_id"])
    return out


def touched(entries: List[Dict[str, Any]], case_id: str) -> bool:
    """The person already acted on or waved off this case (any option)."""
    return any(e["case_id"] == case_id and not is_repeat_entry(e)
               and e["kind"] in ("accepted", "finished", "waved_off", "answered") for e in entries)


def open_cases_of(event: Dict[str, Any]) -> List[Dict[str, str]]:
    out = []
    for c in event.get("open_cases") or []:
        if isinstance(c, dict) and str(c.get("case_id") or "").strip():
            cid = str(c["case_id"]).strip()
            out.append({"case_id": cid, "label": str(c.get("label") or cid).strip()[:60] or cid})
        elif isinstance(c, str) and c.strip():
            out.append({"case_id": c.strip(), "label": c.strip()})
    return out


def plan(entries: List[Dict[str, Any]], open_cases: List[Dict[str, str]]) -> Optional[RepeatPlan]:
    """The newest repeatable shape with at least one target left, else None."""
    shapes = done_shapes(entries)
    best: Optional[RepeatPlan] = None
    for shape, done in shapes.items():
        if declined(entries, shape):
            continue
        targets: List[Dict[str, str]] = []
        seen = set(done)
        if len(done) >= MIN_DONE:
            for cid in offered_cases(entries, shape):
                if cid not in seen and not touched(entries, cid):
                    targets.append({"case_id": cid, "label": cid})
                    seen.add(cid)
        trigger = "two_done"
        if open_cases:
            for c in open_cases:
                if c["case_id"] not in seen and not touched(entries, c["case_id"]):
                    targets.append(dict(c))
                    seen.add(c["case_id"])
            if len(done) < MIN_DONE:
                trigger = "open_cases"
        elif len(done) < MIN_DONE:
            continue
        if targets:
            best = RepeatPlan(shape, list(done), targets, trigger)  # later shapes win (most recent work)
    return best
