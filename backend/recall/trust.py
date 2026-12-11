"""Trust ladder per routine option (#55): ask_first -> auto.

An option starts as "ask first". After N accepts without edits in a row (card `trust_after` or
option `auto_after`, default 3), when its past-case test passes and the action can be undone,
it does its work on its own and the UI shows a done-note ("Done: Follow up Mon 14 Dec · Undo").
One undo, edit or decline drops it back to ask first and needs a fresh streak.

Never auto: anything that sends (requires_send_confirmation), anything not undoable, options
that always ask or need the operator, suggested (draft) routines, an unsure decision, or when
a note or learning changed the card since the last accept (the card fingerprint changed).
The person can set each option to "always ask" or "do it yourself" (the never list still holds).

State lives in the learned overlay (learning.py `trust`), never in the repo cards.
"""
from __future__ import annotations

import hashlib
import json
from typing import Any, Dict, Optional

from backend.recall import cards as cardlib
from backend.recall.repeat import UNDOABLE

ASK_FIRST = "ask_first"
AUTO = "auto"
CHOICES = ("always_ask", "do_it_yourself")
NEVER_TEXT = {
    "sends": "it sends something, so it always waits for your click",
    "not_undoable": "it cannot be undone, so it always asks",
    "always_asks": "this one always asks first",
    "needs_operator": "this one needs your OK in the middle",
    "draft_routine": "a suggested routine asks first until you turn it on",
    "routine_off": "this routine is off",
}
MAX_COUNTED = 20


def trust_id(card_id: str, option_id: str) -> str:
    return f"trust:{card_id}:{option_id}"


def parse_id(item_id: str) -> Optional[tuple]:
    parts = str(item_id or "").split(":")
    return (parts[1], parts[2]) if len(parts) == 3 and parts[0] == "trust" else None


def fingerprint(card: dict, learned_bump: int) -> str:
    """What the option's behaviour depends on: card content (not title, where, version or the suggested
    lifecycle counters) plus the number of active learned items."""
    content = {k: card.get(k) for k in ("facts", "options", "limits", "thresholds", "trust", "ask_model")}
    raw = json.dumps(content, sort_keys=True, ensure_ascii=False) + f"|learned={learned_bump}"
    return hashlib.sha1(raw.encode("utf-8")).hexdigest()[:12]


def never_auto_reason(card: dict, option: dict) -> Optional[str]:
    atype = option["action"]["type"]
    if atype == "draft_reminder":
        return "sends"
    if atype not in UNDOABLE:
        return "not_undoable"
    if option.get("always_ask") or option.get("catch_all"):
        return "always_asks"
    if option.get("operator_must_confirm"):
        return "needs_operator"
    if card.get("status") == "draft":
        return "draft_routine"
    if card.get("status") != "active":
        return "routine_off"
    return None


def default_entry(card: dict, option: dict) -> Dict[str, Any]:
    return {"id": trust_id(card["id"], option["id"]), "card_id": card["id"], "routine_id": card["id"],
            "option_id": option["id"], "kind": "trust", "state": ASK_FIRST, "streak": 0, "choice": None,
            "fingerprint": None, "learned_from": [], "counted": [], "blocked_by": None, "backtest": None}


def entry_for(stored: Dict[str, Any], card: dict, option: dict) -> Dict[str, Any]:
    e = default_entry(card, option)
    e.update({k: v for k, v in (stored or {}).items() if k in e})
    return e


def is_auto(entry: Dict[str, Any], card: dict, option: dict, fp: str) -> bool:
    return entry["state"] == AUTO and never_auto_reason(card, option) is None and entry.get("fingerprint") == fp \
        and entry.get("choice") != "always_ask"


def public(entry: Dict[str, Any], card: dict, option: dict, fp: str) -> Dict[str, Any]:
    """For list_learned / get_routine / describe_routine."""
    auto = is_auto(entry, card, option, fp)
    never = never_auto_reason(card, option)
    out = {
        "id": entry["id"], "kind": "trust", "card_id": card["id"], "routine_id": card["id"],
        "option_id": option["id"], "name": f"{option['label']}: " + ("does this on its own" if auto else "asks first"),
        "state": AUTO if auto else ASK_FIRST, "status": "active" if (auto or entry.get("choice")) else "observed",
        "streak": int(entry.get("streak") or 0), "needed": cardlib.trust_after(card, option),
        "choice": entry.get("choice"), "learned_from": list(entry.get("learned_from") or []),
        "can_be_auto": never is None,
    }
    if never:
        out["never_auto"] = never
    if entry.get("state") == AUTO and not auto and entry.get("fingerprint") != fp:
        out["blocked_by"] = "card_changed"
    elif entry.get("blocked_by"):
        out["blocked_by"] = entry["blocked_by"]
    if entry.get("backtest"):
        out["backtest"] = entry["backtest"]
    return out
