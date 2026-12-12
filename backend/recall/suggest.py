"""Suggested routines: a pattern Pip watched, kept quietly as a draft card (no pop-up).

Input: step entries from the session diary (StepEvent shape, contract PR #48) and the
last screen text Pip read for each case. A habit (#55: habit, not random clicking) counts only
when code sees, on SUGGEST_AFTER different cases:

  - the same start cue: the change happens in the same app + window (case ids and numbers
    stripped), and the screen shows the same trigger (a named day for dates; shared words
    for a constant);
  - the same end result: a value typed into the same field and then SAVED (a `save` step in
    the same app after the last `type`); typing without saving, browsing, clicking, or a
    one-off never counts;
  - a real action shape (below). Values code cannot derive never count.

  date_next_workday  the typed value is a date = next workday after a day named on screen
                     -> schedule_followup (next_workday_after the named day)
  const:<value>      the same constant ("logged") every time
                     -> route_purchase with queue <value> (the contract has no set_field yet)

Merge first: if a card already covers that place (where: app/window/case id) and has an
option with the same action shape, the watched runs become examples of that option
(learning "use" items, which ask once). Otherwise a draft card is generated: status
draft, trust ask_first, confirmed_by_user false, examples = the watched runs,
learned_from = their case ids. Nothing on screen is ever turned into an instruction:
screen words only become cue phrases that are matched, never obeyed.
"""
from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass, field
from datetime import date
from typing import Any, Callable, Dict, List, Optional, Tuple

from backend.recall import cards as cardlib
from backend.recall.dates import find_payment_date, next_workday
from backend.recall.privacy import has_secret

SUGGEST_AFTER = 2
ACTIVATE_AFTER = 3
EXPIRE_DAYS = 14
NAME_MAX_WORDS = 8
NAME_MAX_CHARS = 60
OPTION_ID = "watched_action"
STOPWORDS = set("""about above after again against also because been before being below between both but could
does doing down during each from further have having here hers herself himself into itself just more most myself
once only other ought ours ourselves over same should some such than that their theirs them themselves then there
these they this those through under until very were what when where which while whom with would your yours
yourself thanks thank hello regards best dear please""".split())
CASE_RE = re.compile(r"^([A-Z]{1,6})-\d+(?:[-/]\d+)*$")


@dataclass
class Run:
    """One saved change on one case: where it started, which field, what value."""
    case_id: str
    app: str
    window: str
    target: str
    value: str


@dataclass
class Pattern:
    signature: str
    shape: str  # date_next_workday | const
    app: str
    window: str
    target: str
    value: str  # the constant (const) or "" (date)
    cases: List[str] = field(default_factory=list)
    texts: Dict[str, str] = field(default_factory=dict)


def _norm(t: Any) -> str:
    return re.sub(r"\s+", " ", str(t or "")).strip()


def _window_stem(title: str) -> str:
    t = re.sub(r"\b[A-Z]{1,6}-\d+\b", " ", str(title or ""))
    t = re.sub(r"\d+", " ", t)
    return _norm(re.sub(r"[·|–—-]+\s*$", "", _norm(t)))


def shape_of(value: str, screen: str, today: date) -> Optional[Tuple[str, str]]:
    """(shape, value) for one typed value, or None when the fixed action set cannot express it."""
    value = _norm(value)
    if not value:
        return None
    typed = find_payment_date(value, today)
    if typed is not None:
        named = find_payment_date(screen or "", today)
        if named is not None and next_workday(named.value) == typed.value:
            return "date_next_workday", ""
        return None  # a date we cannot derive from the screen: not expressible, stay quiet
    if len(value) > 40 or not re.fullmatch(r"[\w .'/-]+", value):
        return None
    return "const", value


def saved_runs(steps: List[Dict[str, Any]], covered_cases: set = frozenset()) -> List[Run]:
    """One run per case: the last value typed and then saved in the same app. Steps without a
    case, typing without a save, and saves without a typed value are ignored."""
    by_case: Dict[str, List[Dict[str, Any]]] = {}
    for s in steps:
        cid = s.get("case_id") or ""
        if cid and cid not in covered_cases:
            by_case.setdefault(cid, []).append(s.get("detail") or {})
    runs = []
    for cid, ds in by_case.items():
        run = None
        typed: Optional[Dict[str, Any]] = None
        for d in ds:
            kind, app = d.get("kind"), _norm(d.get("app")).lower()
            if kind == "type" and d.get("value") and _norm(d.get("target")):
                typed = d
            elif kind == "save" and typed is not None and app == _norm(typed.get("app")).lower():
                run = Run(cid, _norm(typed.get("app")), _window_stem(typed.get("window") or ""),
                          _norm(typed.get("target"))[:40], _norm(typed.get("value")))
                typed = None  # the next change needs its own type + save
        if run is not None:
            runs.append(run)
    return runs


def find_patterns(steps: List[Dict[str, Any]], screens: Dict[str, Dict[str, Any]], covered_cases: set,
                  today: date, after: int = SUGGEST_AFTER) -> List[Pattern]:
    """Saved runs grouped by start (app + window) + field + shape; a group counts on >= `after` cases
    when the screens share the start cue (named day, or common words for a constant)."""
    groups: Dict[str, Pattern] = {}
    for r in saved_runs(steps, covered_cases):
        text = (screens.get(r.case_id) or {}).get("text") or ""
        got = shape_of(r.value, text, today)
        if got is None or not text.strip():
            continue
        shape, value = got
        sig = "|".join([r.app.lower(), r.target.lower(), shape, value.lower(), r.window.lower()])
        p = groups.get(sig)
        if p is None:
            p = groups[sig] = Pattern(sig, shape, r.app, r.window, r.target, value)
        p.cases.append(r.case_id)
        p.texts[r.case_id] = text
    out = []
    for p in groups.values():
        if len(p.cases) < after:
            continue
        if p.shape == "const" and not cue_words(list(p.texts.values())):
            continue  # no shared start cue on screen: not a habit
        out.append(p)
    return out


def taught_pattern(steps: List[Dict[str, Any]], screens: Dict[str, Dict[str, Any]], today: date) -> Optional[Pattern]:
    """Teach by showing: the one saved change between start_teaching and stop_teaching."""
    runs = saved_runs(steps)
    if not runs:
        return None
    r = runs[-1]
    text = (screens.get(r.case_id) or {}).get("text") or ""
    got = shape_of(r.value, text, today)
    if got is None or not text.strip():
        return None
    shape, value = got
    sig = "|".join([r.app.lower(), r.target.lower(), shape, value.lower(), r.window.lower()])
    return Pattern(sig, shape, r.app, r.window, r.target, value, [r.case_id], {r.case_id: text})


def covering_card(cards: List[dict], p: Pattern) -> Optional[dict]:
    """A live card for the same place: its app/window signals or its case id pattern fit."""
    for c in cards:
        w = c["where"]
        sig = w.get("signals") or {}
        place = " ".join([p.app, p.window])
        if any(cardlib.find_phrase([x], place) for x in (sig.get("apps") or []) + (sig.get("windows") or [])):
            return c
        pat = w.get("case_id_pattern")
        if pat and all(re.search(pat, cid) for cid in p.cases):
            return c
    return None


def same_shape_option(card: dict, p: Pattern) -> Optional[dict]:
    for o in card["options"]:
        a = o["action"]
        if p.shape == "date_next_workday" and a["type"] == "schedule_followup":
            return o
        if p.shape == "const" and a["type"] == "route_purchase" and str(a.get("queue", "")).lower() == p.value.lower():
            return o
    return None


def cue_words(texts: List[str], limit: int = 3) -> List[str]:
    """Words (4+ letters) on every watched screen, rarest-looking first. Matched only, never obeyed."""
    sets = []
    for t in texts:
        words = re.findall(r"[A-Za-z][A-Za-z']{3,}", t or "")
        sets.append({w.lower() for w in words if w.lower() not in STOPWORDS and not has_secret(w)})
    if not sets:
        return []
    common = set.intersection(*sets)
    return sorted(common, key=lambda w: (-len(w), w))[:limit]


def sanitise_name(raw: Any, fallback: str) -> str:
    t = re.sub(r"[^\w '’-]+", " ", str(raw or ""))
    words = t.split()[:NAME_MAX_WORDS]
    name = " ".join(words)[:NAME_MAX_CHARS].strip()
    if not name or len(name) < 4:
        return fallback
    return name[0].upper() + name[1:]


def template_name(p: Pattern, cues: List[str]) -> str:
    if p.shape == "date_next_workday":
        return "Follow up when customer names a date"
    words = f"Set {p.target or 'field'} to {p.value}".split()
    if cues and len(words) + 2 <= NAME_MAX_WORDS:
        words += ["when", cues[0]]
    return sanitise_name(" ".join(words), "Repeat a watched step")


def _esc(t: str) -> str:
    return str(t).replace("{", "(").replace("}", ")")


def _case_pattern(cases: List[str]) -> Optional[str]:
    prefixes = {m.group(1) for m in (CASE_RE.match(c) for c in cases) if m}
    if len(prefixes) == 1 and all(CASE_RE.match(c) for c in cases):
        return r"\b" + re.escape(prefixes.pop()) + r"-\d+(?:[-/]\d+)*\b"
    return None


def draft_card(p: Pattern, name: str, today: date, activate_after: int = ACTIVATE_AFTER) -> dict:
    """A valid draft card (cards.validate_card) for one watched pattern."""
    # Cue words from watched screens stay in the local overlay card (owner decision #55); spans get the status only.
    cues = cue_words(list(p.texts.values()))
    rid = f"suggested-{hashlib.sha256(p.signature.encode()).hexdigest()[:16]}"
    n = len(p.cases)
    label = name if len(name) <= cardlib.LABEL_MAX else name[: cardlib.LABEL_MAX - 1].rstrip() + "…"
    signals: Dict[str, List[str]] = {}
    if p.app:
        signals["apps"] = [p.app]
    if p.window and len(p.window) >= 3:
        signals["windows"] = [p.window[:60]]
    if cues:
        signals["text"] = cues
    case_pat = _case_pattern(p.cases)
    where: Dict[str, Any] = {"surfaces": ["desktop"], "workflow_hint": "unknown", "signals": signals,
                             "min_score": 2 if (signals.get("apps") or case_pat) else 1}
    if case_pat:
        where["case_id_pattern"] = case_pat
    examples = []
    for cid in p.cases:
        named = find_payment_date(p.texts.get(cid) or "", today) if p.shape == "date_next_workday" else None
        evidence = named.value.isoformat() if named else " ".join(cues[:3]) or p.target or p.value
        examples.append({"case_id": cid, "says": evidence, "expect": OPTION_ID, "source": "watched run"})
    if p.shape == "date_next_workday":
        facts = [{"name": "named_date", "type": "date", "description": "A day named on screen"}]
        option = {
            "cues": {"facts": [{"fact": "named_date", "is": "present"}]},
            "quote_from": "named_date",
            "action": {"type": "schedule_followup", "date": {"next_workday_after": "named_date"}},
            "pill": "Follow up {followup_date_label}",
            "what": "Follow up {case_id}: {followup_date_label}",
            "ask": "Follow up {followup_date_label}",
            "why": f"You did this on {n} cases: a day is named → follow up the next workday",
        }
        when = "A day is named on screen; you set the follow-up to the next workday after it."
    else:
        facts = []
        target, value = _esc(p.target or "field"), _esc(p.value)
        option = {
            "cues": {"any": cues or [p.target or p.value]},
            "quote_from": "cue",
            "action": {"type": "route_purchase", "queue": p.value},
            "pill": f"{target[:14]} → {value[:14]} for {{case_id}}",
            "what": f"Set {target} of {{case_id}} → {value}",
            "ask": f"{target[:14]} → {value[:14]} for {{case_id}}",
            "why": f"You did this on {n} cases in {_esc(p.app or 'this app')}",
        }
        when = f"You set {target} to {value} on screens like these."
    option.update({"id": OPTION_ID, "label": label, "when": when, "precedence": 10, "safe_when_unsure": True,
                   "learned_from": list(p.cases), "examples": examples})
    card = {
        "schema_version": 1, "id": rid, "version": 1, "status": "draft", "trust": "ask_first",
        "confirmed_by_user": False, "learned_from": list(p.cases), "title": name,
        "question": f"Is this the moment for: {name}?", "ask_model": False, "where": where,
        "workflow": {"nodes": [{"id": "read", "label": "Read the screen"}, {"id": "act", "label": label}],
                     "edges": [{"from": "read", "to": "act", "condition": OPTION_ID}]},
        "facts": facts,
        "options": [option, {"id": "none_of_these", "label": "None of these", "when": "Nothing fits.",
                             "precedence": 0, "catch_all": True,
                             "action": {"type": "none", "silent_reason": "no_option_fits"},
                             "why": "no option fits"}],
        "limits": {"text_required": True, "hidden_reason": "no_readable_text"},
        "thresholds": {"offer": 0.8, "ask": 0.5},
        "suggested": {"signature": p.signature, "accepts": 0, "activate_after": int(activate_after),
                      "created_on": today.isoformat(), "last_used": today.isoformat(), "origin": "watched",
                      "app": p.app},
    }
    return cardlib.validate_card(card, rid)


def name_for(p: Pattern, namer: Optional[Callable[[Dict[str, Any]], str]]) -> Tuple[str, str]:
    """(name, decided_by). Live: the model writes it (max 8 words), code sanitises; else a template."""
    cues = cue_words(list(p.texts.values())) if p.shape == "const" else []
    fallback = template_name(p, cues)
    if namer is None:
        return fallback, "rules"
    try:
        raw = namer({"shape": p.shape, "app": p.app, "field": p.target, "value": p.value, "cues": cues,
                     "cases": len(p.cases)})
    except Exception:
        return fallback, "rules"
    name = sanitise_name(raw, "")
    return (name, "model") if name else (fallback, "rules")


def expired(card: dict, today: date, days: int) -> bool:
    meta = card.get("suggested") or {}
    try:
        last = date.fromisoformat(str(meta.get("last_used") or meta.get("created_on")))
    except ValueError:
        return False
    return card.get("status") == "draft" and (today - last).days > days
