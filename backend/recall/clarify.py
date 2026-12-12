"""Read-only follow-up study. One owner per opted-in session and routine.

Call begin before observing a result, increasing the revision on every switch
or edit. Keep the forecast internal. A question is offered only in a review.
The caller owns consent, read-back and any separate approval of the draft.
"""
from __future__ import annotations

from dataclasses import dataclass
from datetime import date, timedelta
from typing import Optional

from .dates import next_workday, short_label


def _next_monday(day: date) -> date:
    return day + timedelta(days=7 - day.weekday())


@dataclass(frozen=True)
class Forecast:
    case: str
    revision: int
    promised: date
    dates: tuple[date, ...]

    @property
    def wait_for(self) -> str:
        if len(self.dates) == 2:
            return "A verified manual follow-up on this case separates the two rules."
        return "Wait for a manual case where next workday and next Monday differ."


@dataclass(frozen=True)
class Question:
    choices: tuple[date, date]

    @property
    def text(self) -> str:
        first, second = self.choices
        return f"Follow up {short_label(first)} or {short_label(second)}?"


class FollowUps:
    """Single-threaded. A contradiction suspends the study until a fresh one is started."""

    def __init__(self) -> None:
        self._rules = (next_workday, _next_monday)
        self._seen: set[str] = set()
        self._quiet: set[str] = set()
        self._revision = -1
        self._current: Optional[Forecast] = None
        self._question: Optional[Question] = None
        self.hits = self.misses = 0

    @property
    def evidence(self) -> int:
        return len(self._seen)

    @property
    def on_hold(self) -> bool:
        return not self._rules

    def cancel(self) -> None:
        """Invalidate outstanding handles on pause, close or task switch."""
        self._current = None
        self._question = None

    def begin(self, case: str, revision: int, promised: date) -> Optional[Forecast]:
        if revision <= self._revision:
            return None
        self.cancel()
        self._revision = revision
        if not case.strip() or type(promised) is not date:
            return None
        dates = tuple(dict.fromkeys(rule(promised) for rule in self._rules))
        self._current = Forecast(case.strip(), revision, promised, dates)
        return self._current

    def observe(self, forecast: Forecast, actual: Optional[date], *, source: str, verified: bool) -> bool:
        """Only score an independent action observed after a hidden forecast."""
        if (forecast is None or forecast is not self._current or self.on_hold
                or forecast.case in self._seen or forecast.case in self._quiet
                or source != "manual" or verified is not True or type(actual) is not date):
            return False
        if self.evidence and len(forecast.dates) == 1:
            if forecast.dates[0] == actual:
                self.hits += 1
            else:
                self.misses += 1
        self._rules = tuple(rule for rule in self._rules if rule(forecast.promised) == actual)
        self._seen.add(forecast.case)
        self.cancel()
        return True

    def dismiss(self, forecast: Forecast) -> None:
        if forecast is not None and forecast is self._current:
            self._quiet.add(forecast.case)
            self.cancel()

    def ask(self, forecast: Forecast, *, reviewing: bool, typing: bool = False,
            outcome_pending: bool = False) -> Optional[Question]:
        if (forecast is None or forecast is not self._current or not self.evidence
                or forecast.case in self._quiet or forecast.case in self._seen
                or len(forecast.dates) != 2 or not reviewing or typing or outcome_pending):
            return None
        self._quiet.add(forecast.case)  # Showing choices can influence the outcome.
        first, second = forecast.dates
        self._question = Question((first, second))
        return self._question

    def answer(self, question: Question, choice: Optional[date]) -> Optional[date]:
        """Return a draft date only. None skips. Match the exact in-memory handle."""
        if question is None or question is not self._question:
            return None
        if choice is not None and choice not in question.choices:
            return None
        self.cancel()
        return choice
