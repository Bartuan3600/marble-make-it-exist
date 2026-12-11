"""Past-case test (#55): replay a routine, a learned rule or a card edit on the diary's past cases.

A past case = the reply text Pip judged (stored, bounded, in the diary's `cases` table) plus what
the person actually did: accepted / edited / finished the offered option, answered another option,
declined (no, wave-off, undo), or typed and saved a value by hand. Code replays the candidate on
the stored text offline (same facts, code checks and cue rules as the engine, no model) and
compares:

  person did option X        agree when Pip would pick X (or stay quiet when X is a quiet option)
  person declined X          agree when Pip would stay quiet; disagree when Pip would offer X again
  person typed + saved V     agree when Pip would produce the same value (date / queue)

Promotion (a suggested routine to active, an option to "does it on its own") needs at least
MIN_CASES relevant cases and agreement of at least MIN_AGREE (a ratio; user text never shows a
percent: "Right on 9 of 10 past cases.").
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from datetime import date
from typing import Any, Dict, Iterable, List, Optional, Tuple

from backend.recall import cards as cardlib
from backend.recall.dates import find_payment_date
from backend.recall.learning import LearningOverlay, normalise

MIN_CASES = 3
MIN_AGREE = 0.8
MAX_EXAMPLES = 5
QUIET = "quiet"


def min_cases() -> int:
    try:
        return max(1, int(os.environ.get("PIP_BACKTEST_MIN_CASES", "") or MIN_CASES))
    except ValueError:
        return MIN_CASES


@dataclass
class Prediction:
    option: Optional[dict]  # None = stays quiet (no rule, conflict, or a learned stop)
    value: Optional[str] = None  # follow-up date (ISO) or queue

    @property
    def key(self) -> str:
        if self.option is None or self.option["action"]["type"] == "none":
            return QUIET
        return self.option["id"]


def similar_key(chk: cardlib.OptionCheck, text: str) -> str:
    """Same as the engine: the option's cue phrases found, else its normalised quote."""
    hits = sorted(set(chk.cue_hits))
    if hits:
        return "|".join(normalise(h) for h in hits)
    return normalise(cardlib.quote_for(text, chk.quote_span) or "")


def predict(card: dict, text: str, today: date, use_items: Iterable[dict] = (),
            stop_items: Iterable[dict] = ()) -> Prediction:
    """What Pip would do offline on this text with this card (+ learned items). No model."""
    facts = cardlib.read_facts(card, text, today, None)
    limits = card.get("limits") or {}
    if any(facts.values.get(n) is None for n in limits.get("required_facts") or []):
        return Prediction(None)
    checks = [cardlib.check_option(o, text, facts) for o in card["options"]]
    by_id = {c.option["id"]: c for c in checks}
    for item in use_items:
        c = by_id.get(item.get("option_id"))
        if c is not None and c.code_ok and LearningOverlay.match(item, text):
            c.rule_ok = True
    matches = [c for c in checks if c.rule_ok]
    if not matches:
        return Prediction(None)
    top = max(c.option["precedence"] for c in matches)
    best = [c for c in matches if c.option["precedence"] == top]
    if len(best) > 1:
        return Prediction(None)
    chk = best[0]
    opt = chk.option
    if opt["action"]["type"] != "none":
        key = similar_key(chk, text)
        if any(i.get("option_id") == opt["id"] and LearningOverlay.stop_matches(i, key) for i in stop_items):
            return Prediction(None)
    value = None
    atype = opt["action"]["type"]
    if atype == "schedule_followup":
        base = facts.values.get(opt["action"]["date"]["next_workday_after"])
        if isinstance(base, date):
            value = cardlib.followup_for(opt["action"], base).isoformat()
    elif atype == "route_purchase":
        value = str(opt["action"].get("queue") or "")
    return Prediction(opt, value)


def verdict(case: Dict[str, Any], card: dict) -> Optional[Tuple[str, Any]]:
    """What the person did on this case, as seen from `card`: ("option", id) | ("declined", id) |
    ("typed", value) | None (unknown)."""
    outcome = case.get("outcome")
    if case.get("routine_id") == card["id"] and outcome:
        offered = case.get("offered_option")
        chosen = case.get("chosen_option")
        if outcome in ("accepted", "finished", "edited") and offered:
            return "option", offered
        if outcome == "answered" and chosen and chosen != "no":
            return "option", chosen
        if outcome in ("answered", "waved_off", "undone") and offered:
            return "declined", offered
    if case.get("typed_value") and case.get("typed_saved"):
        return "typed", str(case["typed_value"])
    return None


def _is_quiet(card: dict, option_id: str) -> bool:
    o = cardlib.option_by_id(card, option_id)
    return o is None or o["action"]["type"] == "none"


def judge(card: dict, pred: Prediction, did: Tuple[str, Any], today: Optional[date] = None) -> Optional[bool]:
    kind, what = did
    if kind == "option":
        if _is_quiet(card, what):
            return pred.key == QUIET
        return pred.key == what
    if kind == "declined":
        if pred.key == what:
            return False
        return True if pred.key == QUIET else None
    if kind == "typed":
        if pred.key == QUIET:
            return False
        if pred.option["action"]["type"] == "schedule_followup":
            typed = find_payment_date(str(what), today or cardlib.EXAMPLE_TODAY)
            return typed is not None and pred.value == typed.value.isoformat()
        return str(pred.value or "").strip().lower() == str(what).strip().lower()
    return None


def _day(case: Dict[str, Any]) -> date:
    try:
        return date.fromisoformat(str(case.get("day")))
    except ValueError:
        return cardlib.EXAMPLE_TODAY


def _describe(card: dict, pred: Prediction) -> str:
    if pred.key == QUIET:
        return "stay quiet"
    label = pred.option["label"]
    return f"{label} ({pred.value})" if pred.value else label


def _did_text(card: dict, did: Tuple[str, Any]) -> str:
    kind, what = did
    if kind == "typed":
        return "typed the value by hand"
    o = cardlib.option_by_id(card, what)
    label = o["label"] if o else str(what)
    return ("said no to " if kind == "declined" else "") + label


def replay(card: dict, cases: List[Dict[str, Any]], *, focus_option: Optional[str] = None,
           base_card: Optional[dict] = None, use_items: Iterable[dict] = (), stop_items: Iterable[dict] = (),
           base_use: Iterable[dict] = (), base_stop: Iterable[dict] = (), typed_target: Optional[str] = None,
           need: Optional[int] = None, threshold: float = MIN_AGREE) -> Dict[str, Any]:
    """-> {cases, agree, disagree, examples, passed, summary}. Relevant cases: the prediction changed
    (with base_card), or it touches `focus_option`, or (neither given) every case with a known outcome."""
    use_items, stop_items, base_use, base_stop = list(use_items), list(stop_items), list(base_use), list(base_stop)
    agree = disagree = 0
    examples: List[Dict[str, Any]] = []
    for case in cases:
        text = str(case.get("text") or "")
        did = verdict(case, card)
        if not text.strip() or did is None:
            continue
        if did[0] == "typed" and typed_target is not None and \
                str(case.get("typed_target") or "").strip().lower() != typed_target.strip().lower():
            continue
        today = _day(case)
        pred = predict(card, text, today, use_items, stop_items)
        relevant = base_card is None and focus_option is None
        if base_card is not None:
            before = predict(base_card, text, today, base_use, base_stop)
            relevant = relevant or before.key != pred.key or before.value != pred.value
        if focus_option is not None:
            relevant = relevant or pred.key == focus_option or (did[0] in ("option", "declined")
                                                                and did[1] == focus_option) or did[0] == "typed"
        if not relevant:
            continue
        ok = judge(card, pred, did, today)
        if ok is None:
            continue
        agree += ok
        disagree += not ok
        if len(examples) < MAX_EXAMPLES and (not ok or len(examples) < 2):
            # ids and labels only: never the screen text (#55 / #58)
            examples.append({"case_id": case.get("case_id"), "pip_would": _describe(card, pred),
                             "you_did": _did_text(card, did), "agree": bool(ok)})
    n = agree + disagree
    need = need if need is not None else min_cases()
    passed = n >= need and agree >= threshold * n
    return {"cases": n, "agree": agree, "disagree": disagree, "examples": examples, "passed": passed,
            "needed_cases": need, "summary": summary_line(agree, n)}


def summary_line(agree: int, n: int) -> str:
    if n == 0:
        return "No past cases to check yet."
    return f"Right on {agree} of {n} past case{'s' if n != 1 else ''}."


def blocks(result: Dict[str, Any], threshold: float = MIN_AGREE) -> bool:
    """For rules that would turn on by themselves: past cases clearly disagree."""
    return result["disagree"] >= 1 and result["agree"] < threshold * result["cases"]
