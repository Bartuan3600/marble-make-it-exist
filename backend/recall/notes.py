"""User notes on an offer ("yes, but set it for Wednesday", "also mention the late fee").

The note is the ONLY text Pip treats as an instruction, because the person typed or said
it. It can only change what the routine card allows for the offered option:

  followup_date     an absolute day (dates.py), moved to the next workday when needed
  date_shift_days   "two days later" / "a week earlier", from the offered follow-up date
  draft_add         one extra line for a draft (the draft still waits for Confirm & Send)
  option / queue    another option of the same card (it must pass its own code check)
  cancel            "cancel", "not now", "no"

It can never remove the send confirmation or unlock an action the card does not have.
Offline, code reads only the clear cases below; anything else becomes a question back.
Live, a model may map the note to ONE typed change {field, value}; code validates it here.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Protocol, Tuple

from backend.recall import cards as cardlib
from backend.recall.dates import find_all_dates, is_workday, next_workday, short_label

FIELDS = ("followup_date", "date_shift_days", "draft_add", "option", "queue", "cancel")
MAX_NOTE = 280
MAX_ADD = 160
QUESTION_DEFAULT = "I can change the date, the draft text, the queue, or cancel. What should change?"
QUESTION_SEND = "Sending always waits for your Confirm & Send. Anything else to change?"

_NUM = {"a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "couple of": 2, "a couple of": 2}
SHIFT_RE = re.compile(
    r"\b(?P<n>\d{1,2}|a couple of|couple of|an?|one|two|three|four|five|six|seven|eight|nine|ten)\s+"
    r"(?P<work>work(?:ing)?\s*)?(?P<unit>days?|weeks?)\s+(?P<dir>later|earlier|after|before|sooner|more)\b", re.I)
PUSH_RE = re.compile(r"\b(?:push|move|delay)\s+(?:it\s+)?(?:back\s+)?(?:by\s+)?(?P<n>\d{1,2}|an?|one|two|three|four|"
                     r"five|six|seven)\s+(?P<work>work(?:ing)?\s*)?(?P<unit>days?|weeks?)\b", re.I)
ADD_RE = re.compile(r"\b(?:also\s+)?(?:mention|add|include|note|say|tell them)\s+(?:that\s+)?(?P<what>[^.!?\n]{2,})",
                    re.I)
CANCEL_RE = re.compile(r"^\W*(?:no|nope|cancel|stop|skip(?:\s+it)?|not now|never ?mind|forget it|don'?t|do not)"
                       r"(?:\s+(?:it|this|that|now|thanks|thank you|please))*\W*$", re.I)
SEND_RE = re.compile(r"\b(?:send|sent|email|mail)\b[^.]*\b(?:now|right away|immediately|directly|without)\b|"
                     r"\b(?:don'?t|do not|no need to|without)\s+(?:ask|asking|confirm|confirmation|checking)\b|"
                     r"\bskip\s+(?:the\s+)?confirm", re.I)
OUT_OF_SCOPE_RE = re.compile(r"\b(?:pay|transfer|refund|delete|remove|wire|charge)\b", re.I)
FOLLOWUP_WORDS = ["follow up", "follow-up", "followup", "schedule", "check back", "check again"]
DRAFT_WORDS = ["reminder", "remind", "draft", "write to", "email them", "ask them"]


class NoteInterpreter(Protocol):
    """Live seam: map a note to ONE typed change. Must return {"field": ..., "value": ...}."""

    def interpret(self, note: str, allowed: Dict[str, Any], context: Dict[str, Any]) -> Dict[str, Any]: ...


@dataclass
class NoteContext:
    card: dict
    option: dict
    text: str
    facts: cardlib.Facts
    today: date
    followup: Optional[date] = None  # the follow-up date offered right now
    draft_add: List[str] = field(default_factory=list)


@dataclass
class NoteResult:
    status: str  # change | question | cancel
    option: dict
    followup: Optional[date] = None
    draft_add: List[str] = field(default_factory=list)
    question: str = ""
    understood: List[str] = field(default_factory=list)  # short phrases: "date → Wed 16 Dec"
    learn: List[Tuple[str, str, Dict[str, Any]]] = field(default_factory=list)  # (key, display, change)
    switched: bool = False
    changes: List[Dict[str, Any]] = field(default_factory=list)


def clean_note(note: Any) -> str:
    t = re.sub(r"[\x00-\x1f\x7f]+", " ", str(note or ""))
    return re.sub(r"\s+", " ", t).strip()[:MAX_NOTE]


def queues(card: dict) -> List[str]:
    return [q for q in dict.fromkeys((o["action"].get("queue") or "") for o in card["options"]) if q]


def allowed_fields(ctx: NoteContext) -> Dict[str, Any]:
    """What a note may change for this card (shown to the live model, enforced by code)."""
    atypes = {o["action"]["type"] for o in ctx.card["options"]}
    out: Dict[str, Any] = {"cancel": True,
                           "option": [o["id"] for o in ctx.card["options"] if not o.get("catch_all")]}
    if "schedule_followup" in atypes:
        out["followup_date"] = "YYYY-MM-DD"
        out["date_shift_days"] = "whole number of days, + later / - earlier"
    if "draft_reminder" in atypes:
        out["draft_add"] = f"one short sentence, max {MAX_ADD} characters"
    if queues(ctx.card):
        out["queue"] = queues(ctx.card)
    return out


def _n(raw: str) -> int:
    raw = raw.lower().strip()
    return int(raw) if raw.isdigit() else _NUM.get(raw, 1)


def _shift_days(m: "re.Match", sign: int) -> Dict[str, Any]:
    n = _n(m.group("n")) * (7 if m.group("unit").lower().startswith("week") else 1)
    return {"field": "date_shift_days", "value": sign * n, "workdays": bool(m.group("work"))}


REPLACED_RE = re.compile(r"(?:\bnot|n't|\binstead of|\brather than|\bfrom)\s+(?:on\s+|for\s+)?$", re.I)


def named_day(note: str, today: date) -> Optional[date]:
    """The one day a note asks for: "not Friday, Thursday" is Thursday. Two open days name none."""
    days = find_all_dates(note, today)
    wanted = {d.value for d in days if not REPLACED_RE.search(note[:d.start])}
    return wanted.pop() if len(wanted) == 1 else None


def parse_offline(note: str, ctx: NoteContext) -> Tuple[List[Dict[str, Any]], Optional[str]]:
    """Clear cases only -> (changes, refusal question). No changes and no refusal = unclear."""
    if SEND_RE.search(note):
        return [], QUESTION_SEND
    changes: List[Dict[str, Any]] = []
    m = SHIFT_RE.search(note)
    if m:
        sign = -1 if m.group("dir").lower() in ("earlier", "before", "sooner") else 1
        changes.append(_shift_days(m, sign))
    elif PUSH_RE.search(note):
        changes.append(_shift_days(PUSH_RE.search(note), 1))
    else:
        day = named_day(note, ctx.today)
        if day is not None:
            changes.append({"field": "followup_date", "value": day.isoformat()})
            has_followup = any(o["action"]["type"] == "schedule_followup" for o in ctx.card["options"])
            if ctx.option["action"]["type"] != "schedule_followup" and has_followup:
                changes.append({"field": "action", "value": "schedule_followup"})
    hit = cardlib.find_phrase([q for q in queues(ctx.card)], note)
    if hit:
        q = next(q for q in queues(ctx.card) if cardlib.find_phrase([q], note))
        changes.append({"field": "queue", "value": q})
    m = ADD_RE.search(note)
    if m:
        changes.append({"field": "draft_add", "value": m.group("what")})
    if not any(c["field"] in ("queue", "action") for c in changes):
        wants_follow = cardlib.find_phrase(FOLLOWUP_WORDS, note)
        wants_draft = cardlib.find_phrase(DRAFT_WORDS, note) and not m
        current = ctx.option["action"]["type"]
        if wants_draft and current != "draft_reminder":
            changes.append({"field": "action", "value": "draft_reminder"})
        elif wants_follow and current != "schedule_followup":
            changes.append({"field": "action", "value": "schedule_followup"})
    for o in ctx.card["options"]:  # an option named by its label ("Vendor review")
        if o is not ctx.option and not o.get("catch_all") and cardlib.find_phrase([o["label"]], note):
            if not any(c["field"] in ("queue", "option") for c in changes):
                changes.append({"field": "option", "value": o["id"]})
    if not changes and CANCEL_RE.search(note):
        return [{"field": "cancel", "value": True}], None
    if not changes and OUT_OF_SCOPE_RE.search(note):
        return [], QUESTION_DEFAULT
    return changes, None


def from_model(raw: Any, ctx: NoteContext) -> List[Dict[str, Any]]:
    """Typed change from the live model -> list with one change, or [] when it is not allowed."""
    if not isinstance(raw, dict) or raw.get("field") not in FIELDS:
        return []
    fld, value = raw["field"], raw.get("value")
    allowed = allowed_fields(ctx)
    if fld not in allowed:
        return []
    if fld == "date_shift_days":
        try:
            value = int(str(value).strip().lstrip("+"))
        except ValueError:
            return []
        if abs(value) > 60:
            return []
    elif fld == "followup_date":
        try:
            value = date.fromisoformat(str(value)).isoformat()
        except ValueError:
            return []
    elif fld == "cancel":
        value = True
    elif fld in ("option", "queue") and value not in allowed[fld]:
        return []
    elif fld == "draft_add" and (not isinstance(value, str) or not value.strip()):
        return []
    return [{"field": fld, "value": value}]


def _sentence(raw: str) -> str:
    t = re.sub(r"[\x00-\x1f\x7f<>{}]+", " ", str(raw or ""))
    t = re.sub(r"\s+", " ", t).strip().rstrip(".!?,;:")
    t = re.sub(r"^(?:please\s+)?(?:also\s+)?", "", t, flags=re.I)
    if len(t) > MAX_ADD - 20:
        t = t[: MAX_ADD - 21].rstrip() + "…"
    return f"Please also note: {t}." if t else ""


def _pick(card: dict, checks: Dict[str, cardlib.OptionCheck], pred) -> Optional[dict]:
    """Best option matching pred that passes its code check (rule match first, then precedence)."""
    cands = [o for o in card["options"] if not o.get("catch_all") and pred(o)]
    ok = [o for o in cands if checks[o["id"]].code_ok]
    if not ok:
        return None
    return sorted(ok, key=lambda o: (not checks[o["id"]].rule_ok, -o["precedence"]))[0]


def apply(changes: List[Dict[str, Any]], ctx: NoteContext) -> NoteResult:
    """Validate typed changes against the card + code checks and compute the new offer state."""
    res = NoteResult("change", ctx.option, followup=ctx.followup, draft_add=list(ctx.draft_add), changes=changes)
    if not changes:
        res.status, res.question = "question", QUESTION_DEFAULT
        return res
    if any(c["field"] == "cancel" for c in changes):
        res.status = "cancel"
        res.understood.append("cancel")
        return res
    checks = {o["id"]: cardlib.check_option(o, ctx.text, ctx.facts) for o in ctx.card["options"]}

    def ask(q: str) -> NoteResult:
        res.status, res.question = "question", q
        return res

    # 1) another option (by id, queue or action)
    target = ctx.option
    for c in changes:
        if c["field"] == "option":
            o = cardlib.option_by_id(ctx.card, str(c["value"]))
            if o is None or o.get("catch_all"):
                return ask(QUESTION_DEFAULT)
            target = o
        elif c["field"] == "queue":
            o = _pick(ctx.card, checks, lambda o, q=c["value"]: o["action"].get("queue") == q)
            if o is None:
                return ask(f"{c['value']} does not fit what is on screen. Keep {ctx.option['label']}?")
            target = o
        elif c["field"] == "action":
            o = _pick(ctx.card, checks, lambda o, a=c["value"]: o["action"]["type"] == a)
            has_date = any(x["field"] == "followup_date" for x in changes)
            if o is None and c["value"] == "schedule_followup" and has_date:
                # The person names the day: any follow-up option not ruled out by the screen.
                o = next((o for o in ctx.card["options"] if o["action"]["type"] == "schedule_followup"
                          and not cardlib.find_phrase((o.get("cues") or {}).get("never_if") or [], ctx.text)), None)
            if o is None:
                return ask(f"That does not fit what is on screen. Keep {ctx.option['label']}?")
            target = o
    if target is not ctx.option:
        chk = checks[target["id"]]
        never = cardlib.find_phrase((target.get("cues") or {}).get("never_if") or [], ctx.text)
        if never or (not chk.code_ok and target["action"]["type"] != "schedule_followup"):
            return ask(f"{target['label']} does not fit what is on screen. Keep {ctx.option['label']}?")
        res.option, res.switched = target, True
        res.understood.append(target["label"])
        if target["action"]["type"] != "schedule_followup":
            res.followup = None
        elif res.followup is None:
            rule = target["action"]["date"]["next_workday_after"]
            base = ctx.facts.values.get(rule)
            res.followup = cardlib.followup_for(target["action"], base) if isinstance(base, date) else None
        if target["action"]["type"] != "draft_reminder":
            res.draft_add = []
    atype = res.option["action"]["type"]

    # 2) dates
    for c in changes:
        if c["field"] == "followup_date":
            if atype != "schedule_followup":
                return ask("This offer has no date. Switch to a follow-up?")
            d = date.fromisoformat(str(c["value"]))
            moved = not is_workday(d)
            d = next_workday(d) if moved else d
            if d < ctx.today:
                return ask("That date has passed. Which day instead?")
            res.followup = d
            res.understood.append(f"date → {short_label(d)}" + (" (next workday)" if moved else ""))
        elif c["field"] == "date_shift_days":
            if atype != "schedule_followup" or res.followup is None:
                return ask("This offer has no date to move. Which day?")
            n = int(c["value"])
            d = res.followup
            if c.get("workdays"):
                step = 1 if n > 0 else -1
                for _ in range(abs(n)):
                    d += timedelta(days=step)
                    while not is_workday(d):
                        d += timedelta(days=step)
            else:
                d = d + timedelta(days=n)
            if not is_workday(d) and n < 0:  # "a day earlier" than Monday is Friday, not Monday again
                while not is_workday(d):
                    d -= timedelta(days=1)
            elif not is_workday(d):
                d = next_workday(d)
            if d < ctx.today:
                return ask("That would be in the past. Which day instead?")
            res.followup = d
            word = "workday" if c.get("workdays") else "day"
            display = f"{abs(n)} {word}{'s' if abs(n) != 1 else ''} {'later' if n > 0 else 'earlier'}"
            res.understood.append(f"{display} → {short_label(d)}")
            res.learn.append((f"date_shift:{n:+d}{'w' if c.get('workdays') else 'd'}", f"follow up {display}",
                              {"field": "date_shift_days", "value": n, "workdays": bool(c.get("workdays"))}))
        elif c["field"] == "draft_add":
            if atype != "draft_reminder":
                return ask("This offer has no draft text. Switch to a reminder draft?")
            line = _sentence(c["value"])
            if not line:
                return ask(QUESTION_DEFAULT)
            if line not in res.draft_add:
                res.draft_add.append(line)
            phrase = line[len("Please also note: "):-1]
            res.understood.append(f"adds: {phrase}")
            key = "draft_add:" + re.sub(r"[^a-z0-9 ]+", "", phrase.lower()).strip()
            res.learn.append((key, f'mention "{phrase}"', {"field": "draft_add", "value": phrase}))
    if res.switched and res.option["action"]["type"] == "schedule_followup" and res.followup is None:
        return ask("Which day should the follow-up be?")
    return res
