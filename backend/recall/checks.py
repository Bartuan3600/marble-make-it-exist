"""Mistake-catcher (#101): before a save or send, compare what is about to go out with the case on screen.

Code-first and driven by the routine card + the case facts; no routine-specific code:

  wrong_case        the draft / target names a different case id than the case on screen
  wrong_customer    the draft is addressed to another customer of this session (or a named recipient)
  reply_rules_out   a reminder / follow-up for a reply the card treats as "stop" (already paid, asks for a
                    copy) or that hits the option's never_if (refused, disputed)
  date_mismatch     a follow-up in the past, on a weekend / closed day, or before the promised day
  amount_mismatch   an amount that differs from the amount the reply or invoice shows
  missing_piece     the draft lacks a piece the routine's template always has (case id, amount)

Each finding is one warning {kind, message, evidence_quote, suggestion, severity}. The message is one
short plain sentence; evidence_quote is exact text of the case (or of the draft when the case text has
none), bounded to QUOTE_MAX. A model may only POINT (kind + quote); `confirm_pointer` re-checks it here.
"""
from __future__ import annotations

import re
import string
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Tuple

from backend.recall import cards as cardlib
from backend.recall.dates import (CLOSED_DAYS, find_all_dates, find_payment_date, is_workday, next_workday,
                                  sentence_around, short_label)

KINDS = ("wrong_case", "wrong_customer", "reply_rules_out", "date_mismatch", "amount_mismatch", "missing_piece")
SEVERITY = {"wrong_case": "high", "wrong_customer": "high", "reply_rules_out": "high", "date_mismatch": "medium",
            "amount_mismatch": "medium", "missing_piece": "low"}
ACTIONS = ("save", "send")
QUOTE_MAX = 160
GENERIC_CASE_ID = r"\b[A-Z]{1,6}-\d{2,}\b"
GREETING_RE = re.compile(r"^\s*(?:hi|hello|dear|hey|good (?:morning|afternoon))\s+([^,\n!:]{2,60})", re.I)
MONEY_RE = re.compile(r"(?:€|eur\s*|\$|£)\s*(\d[\d,.]*\d|\d)|(\d[\d,.]*\d|\d)\s*(?:€|eur\b)", re.I)
DATE_KEYS = ("date", "followup", "follow-up", "due")
AMOUNT_KEYS = ("amount", "total", "sum")


def _norm(t: Any) -> str:
    return re.sub(r"\s+", " ", re.sub(r"[^\w ]+", " ", str(t or "").lower())).strip()


def bound(text: str, limit: int = QUOTE_MAX) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    return t if len(t) <= limit else t[: limit - 1].rstrip() + "…"


def quote_of(text: str, needle: str) -> Optional[str]:
    """The verbatim sentence of `text` that holds `needle` (case-insensitive), bounded; None if absent."""
    if not text or not needle:
        return None
    i = text.lower().find(str(needle).lower())
    if i < 0:
        return None
    q = sentence_around(text, i, i + len(needle))
    if len(q) > QUOTE_MAX:  # keep it exact: a window of the text around the needle
        left = max(0, i - (QUOTE_MAX - len(needle)) // 2)
        q = text[left:left + QUOTE_MAX].strip()
    return q if q and q in text else None


def money_values(text: str) -> List[float]:
    out = []
    for m in MONEY_RE.finditer(text or ""):
        v = cardlib._to_number(m.group(1) or m.group(2))
        if v is not None and v not in out:
            out.append(v)
    return out


def money_label(v: float) -> str:
    return f"€{v:,.2f}".replace(".00", "") if v != int(v) else f"€{int(v):,}"


def parse_day(value: Any, today: date) -> Optional[date]:
    raw = str(value or "").strip()
    try:
        return date.fromisoformat(raw[:10])
    except ValueError:
        m = find_payment_date(raw, today)
        return m.value if m else None


def _case_pattern(card: Optional[dict]) -> str:
    return ((card or {}).get("where") or {}).get("case_id_pattern") or GENERIC_CASE_ID


def _warn(kind: str, message: str, quote: Optional[str], suggestion: Optional[str]) -> Dict[str, Any]:
    return {"kind": kind, "message": message, "evidence_quote": bound(quote) if quote else None,
            "suggestion": suggestion, "severity": SEVERITY[kind]}


class Ctx:
    """Everything one check needs, read once."""

    def __init__(self, event: Dict[str, Any], card: Optional[dict], today: date,
                 other_customers: List[str]) -> None:
        self.event, self.card, self.today = event, card, today
        self.case_id = str(event.get("case_id") or "").strip()
        title = str(event.get("case_title") or "").strip()
        self.text = str(event.get("visible_text") or "")
        self.draft = str(event.get("draft_text") or "")
        vals = event.get("values") or {}
        self.values = {str(k): str(v) for k, v in vals.items() if isinstance(v, (str, int, float))} \
            if isinstance(vals, dict) else {}
        self.action = str(event.get("action") or "save")
        self.action_type = str(event.get("action_type") or ("draft_reminder" if self.draft.strip() else (
            "schedule_followup" if self.date_value() else "")))
        self.facts = cardlib.read_facts(card, self.text, today, None) if card else cardlib.Facts()
        customer = self.facts.values.get("customer") if card else None
        self.customer = title if title and title != self.case_id else str(customer or "").strip()
        self.others = [o for o in other_customers if o and _norm(o) != _norm(self.customer)]
        self.outgoing = "\n".join([self.draft] + list(self.values.values()) +
                                  [str(event.get("target_case_id") or ""), str(event.get("recipient") or "")])

    def date_value(self) -> Optional[Tuple[str, str]]:
        for k, v in (self.values or {}).items():
            if any(w in k.lower() for w in DATE_KEYS):
                return k, v
        return None

    def amount_values(self) -> List[float]:
        out = [v for k, raw in self.values.items() if any(w in k.lower() for w in AMOUNT_KEYS)
               for v in [cardlib._to_number(re.sub(r"[^\d,.]", "", raw))] if v is not None]
        return out + [v for v in money_values(self.draft) if v not in out]

    def case_quote(self, *needles: str) -> Optional[str]:
        for n in needles:
            q = quote_of(self.text, n)
            if q:
                return q
        return None


# ------------------------------------------------------------------ checks
def check_wrong_case(c: Ctx) -> Optional[Dict[str, Any]]:
    if not c.case_id:
        return None
    rx = re.compile(_case_pattern(c.card))
    target = str(c.event.get("target_case_id") or "").strip()
    named = [m.group(0) for m in rx.finditer(c.outgoing)]
    wrong = [n for n in dict.fromkeys(named) if n != c.case_id]
    if target and target != c.case_id:
        wrong = [target] + [w for w in wrong if w != target]
    elif not wrong or c.case_id in named:
        return None
    other = wrong[0]
    quote = c.case_quote(c.case_id) or quote_of(c.draft, other)
    return _warn("wrong_case", f"This is about {other}, but the case on screen is {c.case_id}.", quote, c.case_id)


def greeting_name(draft: str) -> Optional[str]:
    m = GREETING_RE.match(draft or "")
    return m.group(1).strip() if m else None


def _same_name(a: str, b: str) -> bool:
    na, nb = _norm(a), _norm(b)
    return bool(na and nb) and (na == nb or na in nb or nb in na)


def check_wrong_customer(c: Ctx) -> Optional[Dict[str, Any]]:
    if not c.customer:
        return None
    recipient = str(c.event.get("recipient") or "").strip()
    names = [n for n in (recipient if "@" not in recipient else "", greeting_name(c.draft)) if n]
    if not names or _norm(c.customer) in _norm(c.outgoing):
        return None
    for name in names:
        if _same_name(name, c.customer):
            return None
        known_other = any(_same_name(name, o) for o in c.others)
        if known_other or (name == recipient and recipient):
            quote = c.case_quote(c.customer) or quote_of(c.draft, name)
            return _warn("wrong_customer", f"This is addressed to {name}, but this case is {c.customer}.", quote,
                         c.customer)
    return None


def _option_for(card: dict, action_type: str) -> Optional[dict]:
    return next((o for o in card["options"] if o["action"]["type"] == action_type and not o.get("catch_all")), None)


def check_reply_rules_out(c: Ctx) -> Optional[Dict[str, Any]]:
    if c.card is None or c.action_type not in ("draft_reminder", "schedule_followup") or not c.text.strip():
        return None
    what = "reminder" if c.action_type == "draft_reminder" else "follow-up"
    checks = [cardlib.check_option(o, c.text, c.facts) for o in c.card["options"]]
    for chk in sorted(checks, key=lambda k: -k.option["precedence"]):
        o = chk.option
        if chk.rule_ok and not o.get("catch_all") and o["action"]["type"] == "none":
            quote = cardlib.quote_for(c.text, chk.quote_span)
            return _warn("reply_rules_out", f'The reply looks like "{o["label"]}", so this {what} may not fit.',
                         quote, f"No {what}")
    for o in c.card["options"]:
        if o["action"]["type"] != c.action_type or o.get("catch_all"):
            continue
        hit = cardlib.find_phrase(((o.get("cues") or {}).get("never_if")) or [], c.text)
        if hit:
            quote = cardlib.quote_for(c.text, (hit[1], hit[2]))
            return _warn("reply_rules_out", f'The reply says "{c.text[hit[1]:hit[2]]}", so this {what} may not fit.',
                         quote, f"No {what}")
    return None


def _date_fact(card: Optional[dict]) -> Optional[str]:
    for o in (card or {}).get("options") or []:
        if o["action"]["type"] == "schedule_followup":
            return o["action"]["date"]["next_workday_after"]
    return None


def pip_followup(c: Ctx) -> Optional[date]:
    """The day Pip would use: the card's rule on the promised day; None without one."""
    name = _date_fact(c.card)
    promised = c.facts.values.get(name) if name else None
    if not isinstance(promised, date):
        return None
    opt = _option_for(c.card, "schedule_followup")
    return cardlib.followup_for(opt["action"], promised)


def check_date(c: Ctx) -> Optional[Dict[str, Any]]:
    got = c.date_value()
    if not got:
        return None
    day = parse_day(got[1], c.today)
    if day is None:
        return None
    name = _date_fact(c.card)
    promised = c.facts.values.get(name) if name else None
    pip = pip_followup(c)
    quote = cardlib.quote_for(c.text, c.facts.spans.get(name)) if name and name in c.facts.spans else None
    fallback = next_workday(max(day, c.today) - timedelta(days=1))
    suggestion = pip if pip is not None and pip >= c.today else fallback
    if day < c.today:
        return _warn("date_mismatch", f"{short_label(day)} has already passed.", quote, suggestion.isoformat())
    if isinstance(promised, date) and day <= promised:
        return _warn("date_mismatch", f"The reply promises {short_label(promised)}, so {short_label(day)} is too early.",
                     quote, suggestion.isoformat())
    if not is_workday(day):
        why = "a closed day" if (day.month, day.day) in CLOSED_DAYS else "a weekend day"
        return _warn("date_mismatch", f"{short_label(day)} is {why}.", quote, next_workday(day).isoformat())
    return None


def check_amount(c: Ctx) -> Optional[Dict[str, Any]]:
    out = c.amount_values()
    if not out:
        return None
    fact = c.facts.values.get("amount") if c.card else None
    screen = [float(fact)] if isinstance(fact, (int, float)) else money_values(c.text)
    if len(screen) != 1:
        return None  # no single amount on screen to compare with: stay quiet
    want = screen[0]
    for v in out:
        if abs(v - want) > 0.005:
            span = c.facts.spans.get("amount") if isinstance(fact, (int, float)) else None
            quote = cardlib.quote_for(c.text, span) if span else c.case_quote(*_money_needles(c.text, want))
            return _warn("amount_mismatch", f"This says {money_label(v)}, but the case shows {money_label(want)}.",
                         quote, money_label(want))
    return None


def _money_needles(text: str, want: float) -> List[str]:
    return [m.group(0) for m in MONEY_RE.finditer(text or "")
            if cardlib._to_number(m.group(1) or m.group(2)) == want]


def check_missing_piece(c: Ctx) -> Optional[Dict[str, Any]]:
    if c.card is None or not c.draft.strip() or c.action_type != "draft_reminder":
        return None
    names = set()
    for o in c.card["options"]:
        tpl = (o.get("action") or {}).get("template")
        if tpl:
            names |= {f for _, f, _, _ in string.Formatter().parse(tpl) if f}
    if "case_id" in names and c.case_id and c.case_id not in c.draft:
        return _warn("missing_piece", f"The draft does not mention {c.case_id}.", c.case_quote(c.case_id), c.case_id)
    money = {f["name"] for f in c.card["facts"] if f["type"] == "money"}
    for n in sorted(names & money):
        v = c.facts.values.get(n)
        if isinstance(v, (int, float)) and all(abs(x - v) > 0.005 for x in money_values(c.draft)):
            span = c.facts.spans.get(n)
            return _warn("missing_piece", f"The draft does not mention the amount {money_label(v)}.",
                         cardlib.quote_for(c.text, span) if span else None, money_label(v))
    return None


CHECKS = (("wrong_case", check_wrong_case), ("wrong_customer", check_wrong_customer),
          ("reply_rules_out", check_reply_rules_out), ("date_mismatch", check_date),
          ("amount_mismatch", check_amount), ("missing_piece", check_missing_piece))


def run_all(c: Ctx) -> List[Dict[str, Any]]:
    """Every finding, most serious kind first (at most one per kind)."""
    out = []
    for _, fn in CHECKS:
        w = fn(c)
        if w is not None:
            out.append(w)
    return out


# --------------------------------------------------------- live pointer
def confirm_pointer(c: Ctx, raw: Any) -> Optional[Dict[str, Any]]:
    """The model may only point: {kind, quote}. Code confirms it against the texts or drops it."""
    if not isinstance(raw, dict):
        return None
    kind, quote = str(raw.get("kind") or ""), str(raw.get("quote") or "").strip()
    if kind not in KINDS or not quote or len(quote) > 300 or quote not in c.outgoing:
        return None  # the quote must be exact text of what is about to go out
    if kind == "wrong_case":
        ids = [m.group(0) for m in re.finditer(_case_pattern(c.card), quote)]
        other = next((i for i in ids if i != c.case_id), None)
        if c.case_id and other and other not in c.text:
            return _warn(kind, f"This is about {other}, but the case on screen is {c.case_id}.",
                         c.case_quote(c.case_id) or quote, c.case_id)
    elif kind == "wrong_customer":
        if (c.customer and c.customer in c.text and _norm(c.customer) not in _norm(c.outgoing)
                and _norm(quote) not in _norm(c.text) and not _same_name(quote, c.customer)
                and re.fullmatch(r"[A-Z][\w&'.-]*(?:\s+[A-Z&][\w&'.-]*){0,4}", quote)):
            return _warn(kind, f"This is addressed to {quote}, but this case is {c.customer}.",
                         c.case_quote(c.customer), c.customer)
    elif kind == "amount_mismatch":
        said, shown = money_values(quote), money_values(c.text)
        odd = [v for v in said if v not in shown]
        if odd and shown:
            return _warn(kind, f"This says {money_label(odd[0])}, but the case shows "
                               f"{' or '.join(money_label(v) for v in shown[:2])}.",
                         c.case_quote(*_money_needles(c.text, shown[0])), money_label(shown[0]))
    elif kind == "date_mismatch":
        said = {m.value for m in find_all_dates(quote, c.today)}
        shown = {m.value for m in find_all_dates(c.text, c.today)}
        if len(said) == 1 and shown and not said & shown:
            d = next(iter(said))
            s = sorted(shown)[0]
            return _warn(kind, f"This says {short_label(d)}, but the reply says {short_label(s)}.",
                         c.case_quote(*[c.text[m.start:m.end] for m in find_all_dates(c.text, c.today)]),
                         s.isoformat())
    return None  # reply_rules_out and missing_piece are code-only
