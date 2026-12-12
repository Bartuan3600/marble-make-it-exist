"""Secret filters shared by step recording, watched-reply learning and suggested routines.

SECRET_TARGET: a field or window that holds a secret (password, PIN, token, card number ...).
SECRET_VALUE: a value that looks like one (13-19 digit card/account numbers, API keys, bearer tokens).
Moved here unchanged from engine.py (#58) so learning.py and suggest.py can use them too (#55).
"""
from __future__ import annotations

import re

SECRET_TARGET = re.compile(
    r"pass(?:word|code)?|\bpin\b|token|secret|api.?key|card.?number|\bcv[cv]2?\b|\biban\b|security.?code|\botp\b", re.I)
SECRET_VALUE = re.compile(r"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?\b|(?:\d[ -]?){13,19}|\b(?:sk-|gh[pousr]_|github_pat_|Bearer\s+)\S+", re.I)


def has_secret(text: str) -> bool:
    """True when `text` names a secret field or contains a secret-looking value."""
    t = str(text or "")
    return bool(SECRET_TARGET.search(t) or SECRET_VALUE.search(t))
