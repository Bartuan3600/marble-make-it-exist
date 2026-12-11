"""Session diary: short, append-only notes per session (what Pip noticed, offered, held back,
and what the person did). Used as context and for code checks ("already done", "declined").

Storage: stdlib sqlite, path from PIP_DIARY_PATH (default ":memory:"). Thread-safe.
Only short lines are stored (MAX_TEXT chars); never screenshots or full page text.
"""
from __future__ import annotations

import os
import re
import sqlite3
import threading
import time
from collections import OrderedDict
from typing import Any, Dict, List, Optional, Tuple

KINDS = ("noticed", "offered", "held_back", "accepted", "waved_off", "edited", "answered", "finished", "undone",
         "learned")
OUTCOME_KINDS = ("accepted", "edited", "answered", "finished", "undone", "waved_off")
MAX_TEXT = 160

_SCHEMA = """
CREATE TABLE IF NOT EXISTS diary (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id  TEXT NOT NULL,
    ts_ms       INTEGER NOT NULL,
    case_id     TEXT NOT NULL,
    kind        TEXT NOT NULL,
    text        TEXT NOT NULL,
    routine_id  TEXT,
    option_id   TEXT,
    action_type TEXT,
    proposal_id TEXT
);
CREATE INDEX IF NOT EXISTS diary_session ON diary(session_id, id);
"""


def short(text: Any, limit: int = MAX_TEXT) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    return t if len(t) <= limit else t[: limit - 1].rstrip() + "…"


class SessionDiary:
    def __init__(self, path: Optional[str] = None) -> None:
        self.path = path or os.environ.get("PIP_DIARY_PATH", "").strip() or ":memory:"
        self._lock = threading.RLock()
        # Latest offers with their reply text, for learning. Memory only, never written to disk.
        self._recent: "OrderedDict[Tuple[str, str], dict]" = OrderedDict()
        self._conn = sqlite3.connect(self.path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.executescript(_SCHEMA)
            self._conn.commit()

    def add(self, session_id: str, case_id: str, kind: str, text: str = "", *, routine_id: Optional[str] = None,
            option_id: Optional[str] = None, action_type: Optional[str] = None,
            proposal_id: Optional[str] = None) -> Optional[dict]:
        """Append one line. An exact repeat of the session's previous line is skipped."""
        if kind not in KINDS:
            raise ValueError(f"unknown diary kind {kind!r} (allowed: {', '.join(KINDS)})")
        row = {
            "session_id": str(session_id or ""), "ts_ms": int(time.time() * 1000), "case_id": str(case_id or ""),
            "kind": kind, "text": short(text), "routine_id": routine_id, "option_id": option_id,
            "action_type": action_type, "proposal_id": proposal_id,
        }
        with self._lock:
            last = self._conn.execute(
                "SELECT case_id, kind, text, option_id FROM diary WHERE session_id=? ORDER BY id DESC LIMIT 1",
                (row["session_id"],),
            ).fetchone()
            if last and (last["case_id"], last["kind"], last["text"], last["option_id"]) == (
                    row["case_id"], kind, row["text"], option_id) and kind in ("noticed", "held_back"):
                return None
            with self._conn:
                self._conn.execute(
                    "INSERT INTO diary (session_id, ts_ms, case_id, kind, text, routine_id, option_id, action_type,"
                    " proposal_id) VALUES (:session_id, :ts_ms, :case_id, :kind, :text, :routine_id, :option_id,"
                    " :action_type, :proposal_id)", row)
        return row

    def entries(self, session_id: str, case_id: Optional[str] = None, limit: Optional[int] = None) -> List[Dict[str, Any]]:
        """Oldest first; with `limit`, the most recent `limit` entries."""
        sql, args = "SELECT * FROM diary WHERE session_id=?", [str(session_id or "")]
        if case_id is not None:
            sql += " AND case_id=?"
            args.append(str(case_id))
        sql += " ORDER BY id DESC"
        if limit:
            sql += f" LIMIT {int(limit)}"
        with self._lock:
            rows = [dict(r) for r in self._conn.execute(sql, args).fetchall()]
        return list(reversed(rows))

    def lines(self, session_id: str, limit: int = 20) -> List[str]:
        """Compact lines for the model's context, e.g. 'INV-204 offered: Follow up INV-204? (promises_date)'."""
        out = []
        for e in self.entries(session_id, limit=limit):
            tail = f" ({e['option_id']})" if e.get("option_id") else ""
            out.append(short(f"{e['case_id'] or '-'} {e['kind']}: {e['text']}{tail}"))
        return out

    def last_offer(self, session_id: str, case_id: str) -> Optional[Dict[str, Any]]:
        offers = [e for e in self.entries(session_id, case_id) if e["kind"] == "offered"]
        return offers[-1] if offers else None

    def find_offer(self, session_id: str, proposal_id: str) -> Optional[Dict[str, Any]]:
        for e in reversed(self.entries(session_id)):
            if e["kind"] == "offered" and e.get("proposal_id") == proposal_id:
                return e
        return None

    # ------------------------------------------------- recent offers (memory)
    def remember_offer(self, session_id: str, case_id: str, info: dict) -> None:
        with self._lock:
            key = (str(session_id or ""), str(case_id or ""))
            self._recent.pop(key, None)
            self._recent[key] = dict(info)
            while len(self._recent) > 500:
                self._recent.popitem(last=False)

    def recent_offer(self, session_id: str, case_id: str) -> Optional[dict]:
        with self._lock:
            info = self._recent.get((str(session_id or ""), str(case_id or "")))
            return dict(info) if info else None


_SHARED: Dict[str, SessionDiary] = {}
_SHARED_LOCK = threading.Lock()


def shared_diary(path: Optional[str] = None) -> SessionDiary:
    """One diary per path for the whole process, so engines created per request share it."""
    key = path or os.environ.get("PIP_DIARY_PATH", "").strip() or ":memory:"
    with _SHARED_LOCK:
        if key not in _SHARED:
            _SHARED[key] = SessionDiary(key)
        return _SHARED[key]


def reset_shared() -> None:
    """Tests only: forget the process-wide diaries."""
    with _SHARED_LOCK:
        _SHARED.clear()
