"""Edit a routine by sentence (#55).

The person's sentence is user input and the only text treated as an instruction. It becomes a
typed patch (a list of ops below); code validates every op and the whole card (cards.validate_card)
before anything is saved, and the person must say yes (engine.apply_edit) first.

  rename          {"op": "rename", "title": "..."}
  add_phrase      {"op": "add_phrase", "option": id, "phrase": "...", "list": "any" | "never_if"}
  remove_phrase   {"op": "remove_phrase", "phrase": "...", "option": id (optional)}
  set_workdays    {"op": "set_workdays", "option": id, "days": 1..10}   follow-up N workdays after the day
  add_draft_line  {"op": "add_draft_line", "option": id, "line": "..."}
  set_trust       {"op": "set_trust", "option": id, "choice": "always_ask" | "do_it_yourself"}
  forget_learned  {"op": "forget_learned", "option": id, "items": [learned ids]}

Offline, code reads only clear sentences; anything else returns a question, never a guess.
Live, an injectable interpreter maps the sentence to ONE op ({op, option, value}); code validates it.
An edit can never remove the send confirmation, add an action the engine does not know, or touch
anything but cue phrases, the follow-up offset, the title and draft lines.
"""
from __future__ import annotations

import copy
import re
from typing import Any, Dict, List, Optional, Tuple

from backend.recall import cards as cardlib
from backend.recall import trust as trustlib

OPS = ("rename", "add_phrase", "remove_phrase", "set_workdays", "add_draft_line", "set_trust", "forget_learned")
MAX_PHRASE = 60
MAX_LINE = 160
MAX_TITLE = 60
QUESTION = ("I can rename it, add or remove a phrase (in quotes), change how many workdays after the day to "
            "follow up, add a line to the draft, switch between asking first and doing it on its own, or forget "
            "what I learned. What should change?")
_NUM = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10}
Q = r"[\"“'‘]"
QE = r"[\"”'’]"
WHO = r"(?:they|the customer|customers|someone|it|the reply|a reply|the row)"
SAY = r"(?:say|says|write|writes|mention|mentions|reply|replies)"
RENAME_RE = re.compile(r"^\s*(?:please\s+)?(?:rename|call)\s+(?:it|this|the routine|this routine)?\s*(?:to|as)?\s*"
                       r"[\"“']?(?P<t>[^\"”]+?)[\"”']?\s*\.?\s*$", re.I)
ALWAYS_ASK_RE = re.compile(r"\b(?:always\s+ask|ask\s+(?:me\s+)?first|check\s+with\s+me(?:\s+first)?)\b", re.I)
DIY_RE = re.compile(r"\b(?:do\s+(?:[\w-]+\s+){0,3}?(?:yourself|on\s+your\s+own|without\s+asking)|"
                    r"don'?t\s+ask(?:\s+me)?(?:\s+first)?|do\s+not\s+ask(?:\s+me)?|no\s+need\s+to\s+ask|just\s+do\s+it)\b",
                    re.I)
WORKDAYS_RE = re.compile(r"\b(?P<n>\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten)\s+"
                         r"(?:work(?:ing)?\s*)?days?\s+(?:after|later than)\b", re.I)
NEXT_WORKDAY_RE = re.compile(r"\b(?:on\s+)?the\s+next\s+work(?:ing\s*)?day\b", re.I)
NEVER_RE = re.compile(r"\b(?:don'?t|do\s+not|never|stop)\s+(?P<what>.+?)\s+(?:when|if)\s+" + WHO + r"\s+" + SAY +
                      r"\s+" + Q + r"(?P<p>[^\"”'’]+)" + QE, re.I)
WHEN_RE = re.compile(r"\b(?:when|if)\s+" + WHO + r"\s+" + SAY + r"\s+" + Q + r"(?P<p>[^\"”'’]+)" + QE +
                     r"\s*,?\s*(?:then\s+|that\s+means\s+|it\s+means\s+|treat\s+it\s+as\s+|count\s+it\s+as\s+)?"
                     r"(?P<what>.+)", re.I)
TREAT_RE = re.compile(r"\b(?:treat|count)\s+" + Q + r"(?P<p>[^\"”'’]+)" + QE + r"\s+as\s+(?P<what>.+)", re.I)
REMOVE_RE = re.compile(r"\b(?:stop\s+treating|stop\s+counting|forget\s+the\s+(?:word|phrase)|remove\s+(?:the\s+"
                       r"(?:word|phrase)\s+)?|don'?t\s+count|no\s+longer\s+count)\s*" + Q + r"(?P<p>[^\"”'’]+)" + QE, re.I)
FORGET_RE = re.compile(r"\b(?:forget|unlearn|undo)\s+(?:what\s+you(?:'ve|\s+have)?\s+learn(?:ed|t)|the\s+lessons?|"
                       r"what\s+i\s+taught\s+you|what\s+you\s+learned)(?:\s+(?:about|for)\s+(?P<what>.+))?", re.I)
LINE_RE = re.compile(r"\b(?:in\s+the\s+(?:reminder|draft|email)s?\s*,?\s+)?(?:also\s+)?(?:add|mention|include|say)\s+"
                     r"(?:the\s+line\s+|a\s+line\s+|that\s+)?(?P<line>.+)", re.I)
KEYWORDS = (
    (re.compile(r"\bfollow[\s-]?ups?\b|\bfollowup\b|\bschedule\b", re.I), "schedule_followup"),
    (re.compile(r"\breminders?\b|\bdrafts?\b|\bremind\b", re.I), "draft_reminder"),
    (re.compile(r"\b(?:stay\s+quiet|be\s+quiet|ignore|do\s+nothing|skip)\b", re.I), "none"),
    (re.compile(r"\broute\b|\bqueue\b", re.I), "route_purchase"),
)


def actionable(card: dict) -> List[dict]:
    return [o for o in card["options"] if not o.get("catch_all") and o["action"]["type"] != "none"]


def resolve(card: dict, text: str, pool: Optional[List[dict]] = None) -> Tuple[Optional[dict], Optional[str]]:
    """The option a sentence names -> (option, None) or (None, question)."""
    pool = pool if pool is not None else [o for o in card["options"] if not o.get("catch_all")]
    text = str(text or "")
    by_label = [o for o in pool if cardlib.find_phrase([o["label"]], text)]
    if len(by_label) > 1:  # "Vendor review (no alternative)" also contains "Vendor review": longest wins
        longest = max(len(o["label"]) for o in by_label)
        by_label = [o for o in by_label if len(o["label"]) == longest]
    if len(by_label) == 1:
        return by_label[0], None
    queues = [o for o in pool if o["action"].get("queue") and cardlib.find_phrase([o["action"]["queue"]], text)]
    if len({o["action"]["queue"] for o in queues}) == 1 and len(queues) == 1:
        return queues[0], None
    types = [t for rx, t in KEYWORDS if rx.search(text)]
    cands = [o for o in pool if o["action"]["type"] in types] if types else []
    if len(cands) == 1:
        return cands[0], None
    if not cands:
        acts = [o for o in pool if o["action"]["type"] != "none"]
        if not types and len(acts) == 1:
            return acts[0], None
        cands = pool if not types else []
    if not cands:
        return None, "Which part of the routine do you mean?"
    labels = [o["label"] for o in cands[:4]]
    return None, "Which one: " + (" or ".join(labels) if len(labels) <= 2 else ", ".join(labels[:-1]) + " or "
                                   + labels[-1]) + "?"


def _phrase(raw: str) -> Optional[str]:
    p = re.sub(r"\s+", " ", str(raw or "")).strip().strip(".,;:!?")
    if not p or len(p) > MAX_PHRASE or len(p) < 2 or p.lower().startswith("re:") or not re.search(r"[A-Za-z]", p):
        return None
    if re.search(r"[{}<>\\]", p):
        return None
    return p


def _line(raw: str) -> Optional[str]:
    """A quoted line is used as written; otherwise "Please also note: <what>." (same as a note)."""
    raw = re.sub(r"[\x00-\x1f\x7f<>\\]+", " ", str(raw or "")).replace("{", "(").replace("}", ")")
    raw = re.sub(r"\s+", " ", raw).strip()
    m = re.fullmatch(r"[\"“](.+)[\"”]\.?", raw)
    if m:
        t = m.group(1).strip()
        if not t or len(t) > MAX_LINE or not re.search(r"[A-Za-z]", t):
            return None
        return t + ("" if t[-1] in ".!?" else ".")
    t = raw.strip("\"“”'‘’ ").rstrip(".!?,;:")
    if not t or len(t) > MAX_LINE - 20 or not re.search(r"[A-Za-z]", t):
        return None
    return f"Please also note: {t}."


def _n(raw: str) -> int:
    raw = raw.lower()
    return int(raw) if raw.isdigit() else _NUM.get(raw, 0)


def parse(card: dict, text: str, learned: List[Dict[str, Any]]) -> Tuple[List[Dict[str, Any]], Optional[str]]:
    """Offline: clear sentences only -> (ops, question). ([], None) means "unclear" (a model may try)."""
    text = re.sub(r"\s+", " ", str(text or "")).strip()
    if not text:
        return [], QUESTION
    m = RENAME_RE.match(text)
    if m:
        return [{"op": "rename", "title": m.group("t")}], None
    m = REMOVE_RE.search(text)
    if m:
        return [{"op": "remove_phrase", "phrase": m.group("p")}], None
    m = NEVER_RE.search(text)
    if m:
        opt, q = resolve(card, m.group("what"), actionable(card))
        return ([{"op": "add_phrase", "option": opt["id"], "phrase": m.group("p"), "list": "never_if"}], None) \
            if opt else ([], q)
    m = WHEN_RE.search(text) or TREAT_RE.search(text)
    if m:
        opt, q = resolve(card, m.group("what"))
        return ([{"op": "add_phrase", "option": opt["id"], "phrase": m.group("p"), "list": "any"}], None) \
            if opt else ([], q)
    m = FORGET_RE.search(text)
    if m:
        what = m.group("what") or ""
        opt, q = resolve(card, what) if what else (None, None)
        if what and opt is None:
            return [], q
        items = [i["id"] for i in learned if i.get("card_id") == card["id"] and i.get("kind") != "trust"
                 and i.get("status") in ("active", "pending") and (opt is None or i.get("option_id") == opt["id"])]
        if not items:
            return [], "I have not learned anything about that yet."
        return [{"op": "forget_learned", "option": opt["id"] if opt else None, "items": items}], None
    follow = [o for o in card["options"] if o["action"]["type"] == "schedule_followup"]
    m = WORKDAYS_RE.search(text)
    if m or NEXT_WORKDAY_RE.search(text):
        if not follow:
            return [], "This routine sets no follow-up dates."
        opt, q = resolve(card, text, follow)
        if opt is None:
            return [], q
        n = _n(m.group("n")) if m else 1
        return [{"op": "set_workdays", "option": opt["id"], "days": n}], None
    if ALWAYS_ASK_RE.search(text) or DIY_RE.search(text):
        choice = "do_it_yourself" if DIY_RE.search(text) else "always_ask"
        pool = actionable(card)
        opt, q = resolve(card, text, pool)
        if opt is None and choice == "do_it_yourself":  # every part it could mean must ask: say why, do not ask which
            types = [t for rx, t in KEYWORDS if rx.search(text)]
            named = [o for o in pool if o["action"]["type"] in types]
            reasons = {trustlib.never_auto_reason(card, o) for o in named}
            if named and len(reasons) == 1 and None not in reasons:
                why = trustlib.NEVER_TEXT[reasons.pop()]
                return [], why[0].upper() + why[1:] + "."
        return ([{"op": "set_trust", "option": opt["id"], "choice": choice}], None) if opt else ([], q)
    m = LINE_RE.search(text)
    drafts = [o for o in card["options"] if o["action"]["type"] == "draft_reminder"]
    if m and drafts:
        opt, _ = resolve(card, text, drafts)
        line = m.group("line")
        for o in drafts:  # "... to the reminder" / "... in the draft": drop the place words from the line
            line = re.sub(r"\s+(?:to|in)\s+(?:the\s+)?(?:" + re.escape(o["label"]) + r"|reminders?|drafts?|emails?)\s*\.?$",
                          "", line, flags=re.I)
        targets = [opt] if opt else drafts
        return [{"op": "add_draft_line", "option": o["id"], "line": line} for o in targets], None
    return [], None


def from_model(raw: Any, card: dict, learned: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The live model's ONE typed change {op, option, value} -> ops (validated later), [] if not allowed."""
    if not isinstance(raw, dict) or raw.get("op") not in OPS + ("add_never_phrase",):
        return []
    op, option, value = raw["op"], str(raw.get("option") or ""), raw.get("value")
    if op == "rename":
        return [{"op": op, "title": str(value or "")}]
    if op in ("add_phrase", "add_never_phrase"):
        return [{"op": "add_phrase", "option": option, "phrase": str(value or ""),
                 "list": "never_if" if op == "add_never_phrase" else "any"}]
    if op == "remove_phrase":
        return [{"op": op, "phrase": str(value or ""), "option": option or None}]
    if op == "set_workdays":
        try:
            return [{"op": op, "option": option, "days": int(str(value).strip())}]
        except ValueError:
            return []
    if op == "add_draft_line":
        return [{"op": op, "option": option, "line": str(value or "")}]
    if op == "set_trust":
        return [{"op": op, "option": option, "choice": str(value or "")}]
    if op == "forget_learned":
        items = [i["id"] for i in learned if i.get("card_id") == card["id"] and i.get("option_id") == option
                 and i.get("kind") != "trust" and i.get("status") in ("active", "pending")]
        return [{"op": op, "option": option, "items": items}] if items else []
    return []


def apply(card: dict, ops: List[Dict[str, Any]], learned: List[Dict[str, Any]]) -> Tuple[Optional[dict], List[Dict[str, Any]], Optional[str]]:
    """Validate + apply -> (new card or None, side ops (trust, forget), question). The card is fully validated."""
    after = copy.deepcopy(card)
    side: List[Dict[str, Any]] = []
    if not ops:
        return None, [], QUESTION
    for op in ops:
        kind = op.get("op")
        if kind not in OPS:
            return None, [], QUESTION
        opt = cardlib.option_by_id(after, str(op.get("option") or "")) if op.get("option") else None
        if kind == "rename":
            title = re.sub(r"[^\w '’&/-]+", " ", str(op.get("title") or ""))
            title = re.sub(r"\s+", " ", title).strip()[:MAX_TITLE]
            if len(title) < 3:
                return None, [], "What should the new name be?"
            after["title"] = title
        elif kind == "add_phrase":
            phrase = _phrase(op.get("phrase"))
            if opt is None or opt.get("catch_all") or phrase is None or op.get("list") not in ("any", "never_if"):
                return None, [], "Which words should count? Please put them in quotes."
            cues = opt.setdefault("cues", {})
            other = "never_if" if op["list"] == "any" else "any"
            if any(p.lower() == phrase.lower() for p in cues.get(other) or []):
                return None, [], f'"{phrase}" already means the opposite for {opt["label"]}. Remove it there first?'
            lst = cues.setdefault(op["list"], [])
            if any(p.lower() == phrase.lower() for p in lst):
                return None, [], f'"{phrase}" is already there.'
            lst.append(phrase)
        elif kind == "remove_phrase":
            phrase = _phrase(op.get("phrase"))
            hit = False
            for o in after["options"]:
                if op.get("option") and o["id"] != op["option"]:
                    continue
                for key in ("any", "never_if", "unclear_if"):
                    lst = (o.get("cues") or {}).get(key)
                    if lst and phrase and any(p.lower() == phrase.lower() for p in lst):
                        o["cues"][key] = [p for p in lst if p.lower() != phrase.lower()]
                        if not o["cues"][key]:
                            del o["cues"][key]
                        hit = True
            if not hit:
                return None, [], "I do not use those words in this routine."
        elif kind == "set_workdays":
            days = op.get("days")
            if opt is None or opt["action"]["type"] != "schedule_followup" or not isinstance(days, int) \
                    or not 1 <= days <= cardlib.WORKDAYS_MAX:
                return None, [], f"How many workdays after the day (1 to {cardlib.WORKDAYS_MAX})?"
            if days == 1:
                opt["action"]["date"].pop("workdays_after", None)
            else:
                opt["action"]["date"]["workdays_after"] = days
        elif kind == "add_draft_line":
            line = _line(op.get("line"))
            if opt is None or opt["action"]["type"] != "draft_reminder" or line is None:
                return None, [], "What should the draft also say?"
            body = opt["action"]["template"].rstrip()
            if line in body:
                return None, [], "The draft already says that."
            parts = body.rsplit("\n\n", 1)
            opt["action"]["template"] = (parts[0] + "\n\n" + line + "\n\n" + parts[1]) if len(parts) == 2 \
                else body + "\n\n" + line
        elif kind == "set_trust":
            if opt is None or op.get("choice") not in trustlib.CHOICES or opt["action"]["type"] == "none":
                return None, [], "Which part should ask first or run on its own?"
            never = trustlib.never_auto_reason(card, opt)
            if op["choice"] == "do_it_yourself" and never:
                return None, [], f"{opt['label']}: {trustlib.NEVER_TEXT[never]}."
            side.append(dict(op))
        elif kind == "forget_learned":
            mine = {i["id"] for i in learned if i.get("card_id") == card["id"]}
            items = [i for i in op.get("items") or [] if i in mine]
            if not items:
                return None, [], "I have not learned anything about that yet."
            side.append({"op": kind, "option": op.get("option"), "items": items})
    guard = _guard(card, after)
    if guard:
        return None, [], guard
    try:
        cardlib.validate_card(after, after["id"])
    except cardlib.CardError:
        return None, [], "That change would break the routine, so I left it as it is. Say it another way?"
    return after, side, None


def _guard(before: dict, after: dict) -> Optional[str]:
    """Never remove a send confirmation, never add or change an action, never change ids or status."""
    if (before.get("limits") or {}).get("confirm_before_sending") and \
            not (after.get("limits") or {}).get("confirm_before_sending"):
        return "Sending always waits for your click."
    shape = lambda c: [(o["id"], o["action"]["type"], o["action"].get("queue")) for o in c["options"]]  # noqa: E731
    if shape(before) != shape(after) or before["id"] != after["id"] or before.get("status") != after.get("status"):
        return "I can only change words, dates, the name and draft lines."
    return None
