"""Share a routine (#101): a portable card without anything personal, and its import as a draft.

export(card) keeps what to notice and the kind of action: name, question, where, facts, workflow,
options (cues, actions, templates, flags), limits, thresholds and `words`. It drops everything that
belongs to one person: learned items, trust state, examples (team or watched), case ids and rollout
ids (`learned_from`), origins and notes (they name people), case records, manual_seconds, the
suggested-routine lifecycle, and the cue words a watched routine took from screens. Every string
goes through the secret filters; a card that fails is refused.

to_card(data) validates an incoming portable dict and builds a draft card that asks first:
status draft, confirmed_by_user false, trust ask_first, send confirmation kept on, a fresh id when
the id or title is taken. fit(card, cases) replays it on the receiver's own past cases.
"""
from __future__ import annotations

import json
import re
from datetime import date
from typing import Any, Dict, Iterable, List, Optional, Set

from backend.recall import backtest as backtestlib
from backend.recall import cards as cardlib
from backend.recall.privacy import has_secret

FORMAT = "pip-routine"
SCHEMA_VERSION = 1
MAX_BYTES = 64_000
MAX_OPTIONS = 12
FIT_LAST = 10
ORIGIN = "shared routine"
PLACEHOLDER_NOTE = "placeholder: a shared routine carries no examples; the past-case test on your own cases checks it"

WHERE_KEYS = ("surfaces", "workflow_hint", "case_id_pattern", "signals", "min_score")
SIGNAL_KEYS = ("apps", "windows", "urls", "text")
FACT_KEYS = ("name", "type", "description", "find", "case_sensitive", "strip_words", "first_of", "of", "in", "list",
             "except", "status")
OPTION_KEYS = ("id", "label", "when", "precedence", "cues", "action", "why", "pill", "what", "ask", "alternatives",
               "catch_all", "always_ask", "safe_when_unsure", "operator_must_confirm", "quote_must_have_cue",
               "quote_from", "does")
CUE_KEYS = ("any", "unclear_if", "never_if", "facts")
LIMIT_KEYS = ("screen_flag", "text_required", "hidden_reason", "required_facts", "missing_facts_reason",
              "confirm_before_sending", "popups_per_hour")


class ShareError(ValueError):
    """A plain one-sentence reason; `errors` lists validation problems (for the API, not the person)."""

    def __init__(self, message: str, errors: Optional[List[str]] = None) -> None:
        super().__init__(message)
        self.errors = list(errors or [])


def _copy(obj: Any) -> Any:
    return json.loads(json.dumps(obj))


def _pick(obj: Any, keys: Iterable[str]) -> Dict[str, Any]:
    return {k: _copy(obj[k]) for k in keys if isinstance(obj, dict) and k in obj}


def strings(obj: Any) -> Iterable[str]:
    if isinstance(obj, str):
        yield obj
    elif isinstance(obj, dict):
        for k, v in obj.items():
            yield str(k)
            yield from strings(v)
    elif isinstance(obj, list):
        for v in obj:
            yield from strings(v)


def secret_free(obj: Any) -> bool:
    return not any(has_secret(s) for s in strings(obj))


def _esc(t: str) -> str:
    return str(t).replace("{", "(").replace("}", ")")


def _where(where: dict, watched: bool) -> Dict[str, Any]:
    out = _pick(where, WHERE_KEYS)
    sig = _pick(where.get("signals") or {}, SIGNAL_KEYS)
    if watched:
        sig.pop("text", None)  # words a watched routine took from the person's screens
        out.pop("case_id_pattern", None)  # built from the person's own case ids (a prefix can be a customer)
        room = len(sig.get("apps") or []) + len(sig.get("windows") or []) + len(sig.get("urls") or [])
        out["min_score"] = max(1, min(int(out.get("min_score") or 1), room or 1))
    if sig:
        out["signals"] = sig
    else:
        out.pop("signals", None)
    return out


def _option(o: dict, watched: bool) -> Dict[str, Any]:
    out = _pick(o, OPTION_KEYS)
    if o.get("catch_all"):
        out.pop("cues", None)
        return out
    cues = _pick(o.get("cues") or {}, CUE_KEYS)
    if watched:
        cues.pop("any", None)  # cue words of a watched routine come from screens
        if not cues.get("facts"):
            raise ShareError("This routine learned its words from your screens, so I cannot share it. "
                             "Describe it to your colleague in a sentence instead.")
    out["cues"] = cues
    if watched or "{past_feedback}" in str(o.get("why") or ""):
        out["why"] = _esc(o["when"])  # past feedback and watched counts belong to this person
    return out


def export(card: dict) -> Dict[str, Any]:
    """The portable dict, or ShareError when something personal or secret would leave."""
    watched = (card.get("suggested") or {}).get("origin") in ("watched", "taught")
    data: Dict[str, Any] = {
        "format": FORMAT, "schema_version": SCHEMA_VERSION, "id": slug(card["title"]) if watched else card["id"],
        "name": card["title"],
        "question": card["question"], "ask_model": bool(card.get("ask_model")),
        "where": _where(card["where"], watched),
        "facts": [_pick(f, FACT_KEYS) for f in card["facts"]],
        "workflow": {"nodes": [_pick(n, ("id", "label")) for n in card["workflow"]["nodes"]],
                     "edges": [_pick(e, ("from", "to", "condition")) for e in card["workflow"]["edges"]],
                     **_pick(card["workflow"], ("open_question", "read_pause_after_node"))},
        "options": [_option(o, watched) for o in card["options"]],
        "limits": _pick(card.get("limits") or {}, LIMIT_KEYS),
        "thresholds": _pick(card["thresholds"], ("offer", "ask")),
    }
    if card.get("words"):
        data["words"] = _pick(card["words"], ("item", "items"))
    if not secret_free(data):
        raise ShareError("It contains something that looks like a password or a key, so I will not share it.")
    try:
        to_card(data, set(), set(), date(2026, 1, 1), 3)  # what leaves must import cleanly
    except ShareError as exc:
        raise ShareError("This routine would not arrive complete, so I will not share it.", exc.errors)
    return data


# ----------------------------------------------------------------- import
def slug(text: str) -> str:
    s = re.sub(r"[^a-z0-9_-]+", "-", str(text or "").lower()).strip("-_")
    return s[:48].strip("-_") or "shared-routine"


def to_card(data: Any, taken_ids: Set[str], taken_titles: Set[str], today: date, activate_after: int) -> dict:
    """A validated draft card from a portable dict. Raises ShareError with a plain reason."""
    if not isinstance(data, dict):
        raise ShareError("That is not a shared routine.")
    try:
        size = len(json.dumps(data))
    except (TypeError, ValueError):
        raise ShareError("That is not a shared routine.")
    if size > MAX_BYTES:
        raise ShareError("That routine is too big to add.")
    if data.get("format", FORMAT) != FORMAT or data.get("schema_version") != SCHEMA_VERSION:
        raise ShareError("That routine was made by a different version, so I cannot add it.")
    if not secret_free(data):
        raise ShareError("It contains something that looks like a password or a key, so I did not add it.")
    options = data.get("options")
    if not isinstance(options, list) or not 2 <= len(options) <= MAX_OPTIONS + 1:
        raise ShareError("That routine has no usable options.")
    base = slug(data.get("id") or data.get("name"))
    rid, n = base, 1
    while rid in taken_ids:
        rid = f"{base}-shared" if n == 1 else f"{base}-shared-{n}"
        n += 1
    title = str(data.get("name") or "").strip()[:60] or "Shared routine"
    if title.lower() in taken_titles:
        title = (title[:50] + " (shared)")
    opts = []
    for o in options:
        if not isinstance(o, dict):
            raise ShareError("That routine is not complete, so I did not add it.", ["option is not an object"])
        oo = _pick(o, OPTION_KEYS)
        if not oo.get("catch_all"):
            oo["origin"] = ORIGIN
            oo["examples"] = [{"says": "", "expect": oo.get("id"), "source": ORIGIN, "notes": PLACEHOLDER_NOTE}]
        opts.append(oo)
    limits = _pick(data.get("limits") or {}, LIMIT_KEYS)
    if any(((o.get("action") or {}).get("type") == "draft_reminder") for o in opts if isinstance(o, dict)):
        limits["confirm_before_sending"] = True  # never arrives with send confirmation removed
    card: Dict[str, Any] = {
        "schema_version": 1, "id": rid, "version": 1, "status": "draft", "trust": "ask_first",
        "confirmed_by_user": False, "learned_from": [], "title": title,
        "question": data.get("question"), "ask_model": data.get("ask_model") is True,
        "where": _pick(data.get("where") or {}, WHERE_KEYS) if isinstance(data.get("where"), dict) else data.get("where"),
        "workflow": data.get("workflow"),
        "facts": [_pick(f, FACT_KEYS) if isinstance(f, dict) else f for f in data.get("facts") or []],
        "options": opts, "limits": limits, "thresholds": data.get("thresholds"),
        "suggested": {"origin": "shared", "shared_from": slug(data.get("id") or ""), "signature": f"shared:{rid}",
                      "accepts": 0, "activate_after": int(activate_after), "created_on": today.isoformat(),
                      "last_used": today.isoformat()},
    }
    if isinstance(data.get("words"), dict):
        card["words"] = _pick(data["words"], ("item", "items"))
    if isinstance(card["where"], dict) and isinstance(card["where"].get("signals"), dict):
        card["where"]["signals"] = _pick(card["where"]["signals"], SIGNAL_KEYS)
    try:
        return cardlib.validate_card(card, rid)
    except cardlib.CardError as exc:
        raise ShareError("That routine is not complete, so I did not add it.", [str(exc)[:2000]])


def fit(card: dict, cases: List[Dict[str, Any]], origin_ids: Set[str], last: int = FIT_LAST) -> Dict[str, Any]:
    """Replay the shared routine on the receiver's own last `last` past cases of this kind of work (same
    routine id it came from, its case id pattern, or its apps). A case fits when Pip would agree with what
    the person did, or (outcome unknown) when one option clearly applies. Counts only, no text."""
    where = card.get("where") or {}
    pat = where.get("case_id_pattern")
    apps = [a.lower() for a in ((where.get("signals") or {}).get("apps") or [])]
    mine = []
    for c in cases:
        if not str(c.get("text") or "").strip():
            continue
        if (c.get("routine_id") in origin_ids or (pat and re.search(pat, str(c.get("case_id") or "")))
                or (apps and str(c.get("app") or "").lower() in apps)):
            mine.append(c)
    mine = mine[-last:]
    fits = agree = disagree = 0
    for c in mine:
        view = dict(card, id=c["routine_id"]) if c.get("routine_id") in origin_ids else card
        day = backtestlib._day(c)
        pred = backtestlib.predict(card, str(c["text"]), day)
        did = backtestlib.verdict(c, view)
        ok = backtestlib.judge(view, pred, did, day) if did is not None else None
        if ok is None:
            fits += pred.option is not None and not pred.option.get("catch_all")
            continue
        agree += ok
        disagree += not ok
        fits += ok
    n = len(mine)
    summary = "No past cases yet." if n == 0 else f"Fits {fits} of your last {n} case{'s' if n != 1 else ''}."
    return {"cases": n, "fits": fits, "agree": agree, "disagree": disagree, "summary": summary}
