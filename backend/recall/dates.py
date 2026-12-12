"""Deterministic payment-date parsing for customer replies.

Code, not the model, owns dates: find a concrete payment date in a reply,
resolve its year against `today`, and compute the next workday after it.
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import date, timedelta
from typing import Optional

MONTHS = {
    "january": 1, "jan": 1,
    "february": 2, "feb": 2,
    "march": 3, "mar": 3,
    "april": 4, "apr": 4,
    "may": 5,
    "june": 6, "jun": 6,
    "july": 7, "jul": 7,
    "august": 8, "aug": 8,
    "september": 9, "sept": 9, "sep": 9,
    "october": 10, "oct": 10,
    "november": 11, "nov": 11,
    "december": 12, "dec": 12,
}
WEEKDAYS = {
    "monday": 0, "mon": 0,
    "tuesday": 1, "tue": 1, "tues": 1,
    "wednesday": 2, "wed": 2,
    "thursday": 3, "thu": 3, "thurs": 3,
    "friday": 4, "fri": 4,
    "saturday": 5, "sat": 5,
    "sunday": 6, "sun": 6,
}
_MONTH = r"(?P<month>" + "|".join(sorted(MONTHS, key=len, reverse=True)) + r")\.?"
_WEEKDAY_FULL = r"(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)"
_DAY = r"(?P<day>\d{1,2})(?:st|nd|rd|th)?"
_YEAR = r"(?:,?\s+(?P<year>\d{4}))?"

# "11 December", "Friday, 11 Dec 2026", "11th of December"
DAY_MONTH_RE = re.compile(
    r"\b(?:" + _WEEKDAY_FULL + r",?\s+)?" + _DAY + r"\s+(?:of\s+)?" + _MONTH + r"(?![a-z])" + _YEAR,
    re.I,
)
# "December 11", "Dec 11th, 2026", "December the 11th"
MONTH_DAY_RE = re.compile(r"\b" + _MONTH + r"\s+(?:the\s+)?" + _DAY + r"\b" + _YEAR, re.I)
ISO_RE = re.compile(r"\b(?P<year>\d{4})-(?P<month>\d{2})-(?P<day>\d{2})\b")
SLASH_RE = re.compile(r"(?<![\d/])(\d{1,2})/(\d{1,2})/(\d{4}|\d{2})(?![\d/])")
# bare weekday without a day number: "on Friday", "next Tuesday"
BARE_WEEKDAY_RE = re.compile(
    r"\b(?:(?P<qual>this|next|on|by|coming)\s+)?(?P<wd>" + _WEEKDAY_FULL + r")\b", re.I
)
RELATIVE_RE = re.compile(
    r"\b(?:(?P<week>a|one|1)\s+week\s+from\s+|(?P<next>(?:the\s+)?day\s+after\s+(?=tomorrow)))?(?P<rel>today|tomorrow)\b", re.I)
# A weekday written right before a date: "Tuesday, 11 December", "Friday the 18th".
WEEKDAY_PREFIX_RE = re.compile(
    r"\b(" + "|".join(sorted(WEEKDAYS, key=len, reverse=True)) + r")\.?,?\s+(?:the\s+)?$", re.I)
# Arithmetic on another day that code does not resolve: "two weeks from", "the day before", "the Monday after".
OFFSET_RE = re.compile(
    r"\b(?:(?:\w+\s+)?(?:days?|workdays?|weeks?|weekends?|fortnight|months?)|" + _WEEKDAY_FULL
    + r")\s+(?:from|after|before|following)\s+(?:(?:this|next|coming|on|the)\s+)*$", re.I)
LOOK_BACK = 80  # characters before a day that can qualify it; keeps long threads fast
WEEK_AFTER_RE = re.compile(r"\s+(?:week|fortnight)\b", re.I)  # "Friday week"
# "the 22nd" with no month (#101): the month is implied only when exactly one such day falls in the
# next IMPLIED_WINDOW_DAYS days (today included); otherwise the reply names no day code can pin down.
ORDINAL_RE = re.compile(
    r"\bthe\s+(?P<day>\d{1,2})(?:st|nd|rd|th)\b(?!\s+(?:of\s+)?(?:" + "|".join(sorted(MONTHS, key=len, reverse=True))
    + r")(?![a-z]))", re.I)
IMPLIED_WINDOW_DAYS = 31

# Roll a month/day without a year into next year if it would be this far in the past.
ROLLOVER_DAYS = 183


@dataclass
class DateMatch:
    value: date
    start: int
    end: int
    kind: str  # "explicit" | "weekday" | "relative" | "iso"


def _resolve_year(month: int, day: int, year: Optional[int], today: date) -> Optional[date]:
    try:
        if year:
            return date(year, month, day)
        candidate = date(today.year, month, day)
    except ValueError:
        return None
    if (today - candidate).days > ROLLOVER_DAYS:
        try:
            candidate = date(today.year + 1, month, day)
        except ValueError:
            return None
    return candidate


def implied_month(day: int, today: date) -> Optional[date]:
    """The only date with this day of the month in the next IMPLIED_WINDOW_DAYS days, else None (unclear)."""
    hits = [today + timedelta(days=i) for i in range(IMPLIED_WINDOW_DAYS) if (today + timedelta(days=i)).day == day]
    return hits[0] if len(hits) == 1 else None


def _concrete(text: str, today: date, unclear: Optional[list] = None) -> list:
    """Dates with a day number: '11 December', 'Dec 22nd', ISO, and 'the 22nd' (implied month).
    A day that contradicts its own weekday, or only anchors another day, is not a date: its span
    goes to `unclear`, so nothing inside it is read as a day either."""
    out: list = []
    for rx in (DAY_MONTH_RE, MONTH_DAY_RE):
        for m in rx.finditer(text):
            month = MONTHS[m.group("month").lower().rstrip(".")]
            year = int(m.group("year")) if m.group("year") else None
            value = _resolve_year(month, int(m.group("day")), year, today)
            if value:
                out.append(DateMatch(value, m.start(), m.end(), "explicit"))
    for m in ISO_RE.finditer(text):
        try:
            value = date(int(m.group("year")), int(m.group("month")), int(m.group("day")))
        except ValueError:
            continue
        out.append(DateMatch(value, m.start(), m.end(), "iso"))
    for m in SLASH_RE.finditer(text):
        a, b, year = map(int, m.groups())
        # Mail crosses locales. Only accept a unique reading, never guess 03/04.
        if a != b and a <= 12 and b <= 12:
            continue
        if len(m[3]) == 2:
            if year != today.year % 100:
                continue
            year = today.year
        try:
            value = date(year, min(a, b), max(a, b))
        except ValueError:
            continue
        out.append(DateMatch(value, m.start(), m.end(), "explicit"))
    for m in ORDINAL_RE.finditer(text):
        if any(c.start <= m.start("day") < c.end for c in out):
            continue  # already part of an explicit date
        value = implied_month(int(m.group("day")), today)
        if value:
            out.append(DateMatch(value, m.start(), m.end(), "implied_month"))
    return _settle(out, text, [] if unclear is None else unclear)


def _settle(found: list, text: str, unclear: list) -> list:
    out: list = []
    for m in found:
        near = max(0, m.start - LOOK_BACK)
        offset = OFFSET_RE.search(text, near, m.start)
        if offset:
            unclear.append((offset.start(), m.end))
            continue
        if m.kind not in ("weekday", "relative"):
            named = WEEKDAY_PREFIX_RE.search(text, near, m.start) or re.match(_WEEKDAY_FULL, text[m.start:m.end], re.I)
            if named:
                word = named.group(1) if named.re is WEEKDAY_PREFIX_RE else named.group()
                start = named.start() if named.re is WEEKDAY_PREFIX_RE else m.start
                if WEEKDAYS[word.lower()] != m.value.weekday():
                    unclear.append((start, m.end))
                    continue
                m = DateMatch(m.value, start, m.end, m.kind)
        elif m.kind == "weekday":
            week = WEEK_AFTER_RE.match(text, m.end)
            if week:
                unclear.append((m.start, week.end()))
                continue
        out.append(m)
    return out


def _loose(text: str, today: date, unclear: Optional[list] = None) -> list:
    """Days without a day number: today / tomorrow / the day after tomorrow / (next) Friday."""
    out: list = []
    unclear = [] if unclear is None else unclear
    for m in RELATIVE_RE.finditer(text):
        offset = int(m.group("rel").lower() == "tomorrow") + (7 if m.group("week") else 0) + int(bool(m.group("next")))
        out.append(DateMatch(today + timedelta(days=offset), m.start(), m.end(), "relative"))
    for m in BARE_WEEKDAY_RE.finditer(text):
        target = WEEKDAYS[m.group("wd").lower()]
        qual = (m.group("qual") or "").lower()
        ahead = (target - today.weekday()) % 7
        if ahead == 0 and qual != "this":
            ahead = 7
        out.append(DateMatch(today + timedelta(days=ahead), m.start(), m.end(), "weekday"))
    out = _settle(out, text, unclear)
    return [m for m in out if not any(a < m.end and m.start < b for a, b in unclear)]


def find_payment_date(text: str, today: date) -> Optional[DateMatch]:
    """Return the first concrete date named in `text`, or None for vague replies."""
    if not text:
        return None
    unclear: list = []
    candidates = _concrete(text, today, unclear)
    if candidates:
        return min(candidates, key=lambda c: c.start)
    candidates = _loose(text, today, unclear)
    if candidates:
        return min(candidates, key=lambda c: c.start)
    return None


def find_all_dates(text: str, today: date) -> list:
    """Every day named in `text` (concrete and loose), oldest position first. A loose day inside a
    concrete one ('Friday, 11 December') is the same mention and is dropped."""
    if not text:
        return []
    unclear: list = []
    concrete = _concrete(text, today, unclear)
    loose = [m for m in _loose(text, today, unclear) if not any(c.start <= m.start < c.end or m.start <= c.start < m.end
                                                       for c in concrete)]
    return sorted(concrete + loose, key=lambda c: c.start)


# Days most offices are closed around the year end (month, day): Christmas Eve to
# Boxing Day, New Year's Eve and New Year's Day. A follow-up never lands on them.
CLOSED_DAYS = frozenset({(12, 24), (12, 25), (12, 26), (12, 31), (1, 1)})


def is_workday(d: date) -> bool:
    return d.weekday() < 5 and (d.month, d.day) not in CLOSED_DAYS


def next_workday(after: date) -> date:
    """First workday (Mon-Fri, not a CLOSED_DAYS date) strictly after `after`."""
    d = after + timedelta(days=1)
    while not is_workday(d):
        d += timedelta(days=1)
    return d


def short_label(d: date) -> str:
    """'Mon 14 Dec' (locale independent)."""
    return f"{d.strftime('%a')} {d.day} {d.strftime('%b')}"


_BOUNDARY = re.compile(r"[.!?\n]")


def sentence_around(text: str, start: int, end: int) -> str:
    """Verbatim sentence of `text` containing [start, end). Always a substring of text."""
    left = 0
    for m in _BOUNDARY.finditer(text, 0, start):
        left = m.end()
    right = len(text)
    # end-1: a match may already include the sentence's final dot ("11 December.")
    m = _BOUNDARY.search(text, max(start, end - 1))
    if m:
        right = m.end() if m.group() != "\n" else m.start()
    sentence = text[left:right].strip()
    return sentence or text.strip()
