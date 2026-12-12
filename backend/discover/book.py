"""What the person answered to "Is this your work?". Nothing is approved by itself, and a no holds."""
from __future__ import annotations

import json
import os
import tempfile
from datetime import date, timedelta
from pathlib import Path
from typing import Dict, Iterable, List

from .find import Proposal

QUIET = timedelta(days=14)


class Book:
    def __init__(self, path: Path) -> None:
        self.path = path
        try:
            saved = json.loads(path.read_text("utf-8"))
        except (OSError, ValueError):
            saved = {}
        self._answers: Dict[str, Dict[str, str]] = saved if isinstance(saved, dict) else {}

    def open(self, found: Iterable[Proposal], today: date) -> List[Proposal]:
        """To ask now. After a no: in two weeks at the earliest, and only if the person did the work again."""
        return [p for p in found if self._may_ask(p, today)]

    def _may_ask(self, proposal: Proposal, today: date) -> bool:
        answer = self._answers.get(proposal.id)
        if answer is None:
            return True
        if answer["said"] == "yes":
            return False
        return today >= date.fromisoformat(answer["on"]) + QUIET and proposal.days[-1] > answer["on"]

    def approved(self, found: Iterable[Proposal]) -> List[Proposal]:
        return [p for p in found if self._answers.get(p.id, {}).get("said") == "yes"]

    def answer(self, proposal: Proposal, yes: bool, today: date) -> None:
        self._put({**self._answers, proposal.id: {"said": "yes" if yes else "no", "on": today.isoformat()}})

    def forget(self, proposal: Proposal) -> None:
        self._put({k: v for k, v in self._answers.items() if k != proposal.id})

    def _put(self, answers: Dict[str, Dict[str, str]]) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        handle, name = tempfile.mkstemp(dir=self.path.parent)     # private (0600) from the start
        try:
            with os.fdopen(handle, "w", encoding="utf-8") as file:
                json.dump(answers, file)
            os.replace(name, self.path)
        except BaseException:
            Path(name).unlink(missing_ok=True)
            raise
        self._answers = answers
