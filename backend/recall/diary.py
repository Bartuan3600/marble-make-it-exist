"""Session diary: short, append-only notes per session (what Pip noticed, offered, held back,
and what the person did). Used as context and for code checks ("already done", "declined").

Storage: stdlib sqlite, path from PIP_DIARY_PATH (default ":memory:"). Thread-safe.
Only short lines are stored (MAX_TEXT chars); never screenshots or full page text.

Past cases (#55, for past-case tests): one row per session + case with ids only: the scenario
day, routine, the option Pip offered, what the person actually did (accepted / edited /
answered X / declined / undone, or a typed + saved field) and a hash of the judged text. The
text itself (max CASE_TEXT chars) and the typed value stay in process memory, like the recent
offers: never on disk, never in traces. Bounded to MAX_CASES (oldest dropped).
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import threading
import time
from collections import OrderedDict
from typing import Any, Dict, List, Optional, Tuple

from .context import RecentContext

KINDS = ("noticed", "offered", "held_back", "accepted", "waved_off", "edited", "answered", "finished", "undone",
         "learned", "note", "step", "teach", "warned", "dismissed", "stopped", "reminder_approved")
STEP_KINDS = ("open", "read", "click", "type", "save", "switch")  # StepEvent.kind (contract PR #48)
MAX_ROWS = int(os.environ.get("PIP_DIARY_MAX_ROWS", "") or 20000)  # cap for the in-memory diary
OUTCOME_KINDS = ("accepted", "edited", "answered", "finished", "undone", "waved_off")
MAX_TEXT = 160
MAX_CASES = int(os.environ.get("PIP_DIARY_MAX_CASES", "") or 1000)
CASE_TEXT = 600
MAX_DECISIONS = 500
DECISION_TTL_MS = 600_000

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
    proposal_id TEXT,
    detail      TEXT
);
CREATE INDEX IF NOT EXISTS diary_session ON diary(session_id, id);
CREATE INDEX IF NOT EXISTS diary_proposal ON diary(proposal_id, kind);
CREATE TABLE IF NOT EXISTS cases (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id     TEXT NOT NULL,
    case_id        TEXT NOT NULL,
    ts_ms          INTEGER NOT NULL,
    day            TEXT,
    routine_id     TEXT,
    app            TEXT,
    text_fp        TEXT,
    offered_option TEXT,
    outcome        TEXT,
    chosen_option  TEXT,
    typed_target   TEXT,
    typed_saved    INTEGER DEFAULT 0,
    UNIQUE(session_id, case_id)
);
"""


def short(text: Any, limit: int = MAX_TEXT) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    return t if len(t) <= limit else t[: limit - 1].rstrip() + "…"


def _detail_json(detail: Optional[dict]) -> Optional[str]:
    """Short JSON: every value clipped to 120 chars; None when still too long."""
    if not detail:
        return None
    clipped = {str(k)[:40]: (short(v, 120) if isinstance(v, str) else v) for k, v in detail.items()
               if isinstance(v, (str, int, float, bool)) or v is None}
    raw = json.dumps(clipped, ensure_ascii=False)
    return raw if len(raw) <= 600 else None


class SessionDiary:
    def __init__(self, path: Optional[str] = None) -> None:
        self.path = path or os.environ.get("PIP_DIARY_PATH", "").strip() or ":memory:"
        self._lock = threading.RLock()
        # Latest offers with their reply text, for learning. Memory only, never written to disk.
        self._recent: "OrderedDict[Tuple[str, str], dict]" = OrderedDict()
        # Last readable screen text per session + case (for suggested routines). Memory only.
        self.context = RecentContext()
        # Prepared decisions (model answers) keyed by session/case/text/card/overlay version. Memory only.
        self._decisions: "OrderedDict[str, dict]" = OrderedDict()
        # Past-case text and typed values (#55). Memory only, never written to disk.
        self._case_text: "OrderedDict[Tuple[str, str], dict]" = OrderedDict()
        self.max_rows = MAX_ROWS if self.path == ":memory:" else 0
        self._inserts = 0
        self._conn = sqlite3.connect(self.path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.executescript(_SCHEMA)
            cols = {r[1] for r in self._conn.execute("PRAGMA table_info(diary)").fetchall()}
            if "detail" not in cols:  # diaries written before #41
                self._conn.execute("ALTER TABLE diary ADD COLUMN detail TEXT")
            if "day" not in cols:  # diaries written before #55: scenario day of each line
                self._conn.execute("ALTER TABLE diary ADD COLUMN day TEXT")
            self._conn.commit()

    def add(self, session_id: str, case_id: str, kind: str, text: str = "", *, routine_id: Optional[str] = None,
            option_id: Optional[str] = None, action_type: Optional[str] = None,
            proposal_id: Optional[str] = None, detail: Optional[dict] = None,
            ts_ms: Optional[int] = None, day: Optional[str] = None) -> Optional[dict]:
        """Append one line. Count each proposal's outcome once, even on a delayed retry.
        `detail`: small structured data (step metadata), stored as JSON, max 600 chars."""
        if kind not in KINDS:
            raise ValueError(f"unknown diary kind {kind!r} (allowed: {', '.join(KINDS)})")
        row = {
            "session_id": str(session_id or ""), "ts_ms": int(ts_ms if ts_ms is not None else time.time() * 1000), "case_id": str(case_id or ""),
            "kind": kind, "text": short(text), "routine_id": routine_id, "option_id": option_id,
            "action_type": action_type, "proposal_id": proposal_id,
            "detail": _detail_json(detail), "day": day,
        }
        with self._lock:
            if proposal_id and kind in OUTCOME_KINDS and self._conn.execute(
                "SELECT 1 FROM diary WHERE proposal_id=? AND kind=? AND session_id=? AND case_id=? LIMIT 1",
                (proposal_id, kind, row["session_id"], row["case_id"]),
            ).fetchone():
                return None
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
                    " proposal_id, detail, day) VALUES (:session_id, :ts_ms, :case_id, :kind, :text, :routine_id,"
                    " :option_id, :action_type, :proposal_id, :detail, :day)", row)
                self._inserts += 1
                if self.max_rows and self._inserts % 100 == 0:
                    self._trim()
        return row

    def reminder_pending(self, session_id: str, case_id: str) -> bool:
        with self._lock:
            return self._conn.execute("""
                SELECT 1 FROM diary a
                WHERE a.session_id=? AND a.case_id=? AND a.kind='reminder_approved'
                  AND NOT EXISTS (SELECT 1 FROM diary r WHERE r.proposal_id=a.proposal_id
                                  AND r.kind IN ('finished','stopped')) LIMIT 1
            """, (session_id, case_id)).fetchone() is not None

    def verified_reminders(self) -> int:
        """Across this private diary, excluding examples, other executors and reversed saves."""
        with self._lock:
            return self._conn.execute("""
                SELECT count(*) FROM diary a
                WHERE a.kind='reminder_approved'
                  AND EXISTS (SELECT 1 FROM diary f WHERE f.proposal_id=a.proposal_id AND f.kind='finished')
                  AND NOT EXISTS (SELECT 1 FROM diary u WHERE u.proposal_id=a.proposal_id AND u.kind='undone')
            """).fetchone()[0]

    def reminder_receipt(self, event: dict, day: str) -> Optional[dict]:
        """Append a verified result to the original approval, even after switching Mail messages.

        The diary is the only ledger. Never use outcome_offer's legacy most-recent-case fallback.
        Serialize the read and insert across both threads and SQLite connections.
        """
        pid, kind = event["proposal_id"], event["kind"]
        with self._lock, self._conn:
            self._conn.execute("BEGIN IMMEDIATE")
            rows = {r["kind"]: r for r in self._conn.execute(
                "SELECT * FROM diary WHERE proposal_id=? AND kind IN ('reminder_approved','finished','undone','stopped')",
                (pid,))}
            approval = rows.get("reminder_approved")
            if not approval or approval["case_id"] != event["case_id"]:
                return None
            expected = json.loads(approval["detail"])
            if any(expected[k] != event[k] for k in ("offer_id", "revision")):
                return None
            metadata = dict(routine_id=approval["routine_id"], option_id=approval["option_id"],
                            action_type=approval["action_type"], proposal_id=pid, day=day)
            saved = rows.get("finished")
            if kind == "not_saved":
                if saved:
                    return None
                if "stopped" not in rows:
                    self.add(approval["session_id"], approval["case_id"], "stopped", "Reminder not saved", **metadata)
                return {"ok": True, "kind": kind, "verified_count": self.verified_reminders()}
            if "stopped" in rows or expected["due_date"] != event["due_date"]:
                return None
            item = hashlib.sha256(event["item_id"].encode()).hexdigest()
            elapsed = event.get("elapsed_ms")
            if saved:
                detail = json.loads(saved["detail"] or "{}")
                if detail.get("item_hash") != item or (kind == "finished" and "undone" in rows):
                    return None
                elapsed = detail.get("run_ms")
            elif kind == "undone" or self._conn.execute(
                "SELECT 1 FROM diary WHERE kind='finished' AND instr(detail,?)>0 LIMIT 1", (item,)
            ).fetchone():
                return None  # The same EventKit item cannot verify a second proposal.
            if kind not in rows:
                detail = {"item_hash": item}
                if kind == "finished" and elapsed is not None:
                    detail["run_ms"] = elapsed
                self.add(approval["session_id"], approval["case_id"], kind, "Apple Reminder " + kind,
                         detail=detail, **metadata)
            result = {"ok": True, "kind": kind, "verified_count": self.verified_reminders()}
            if kind == "finished" and elapsed is not None:
                result["elapsed_ms"] = elapsed
            return result

    def _trim(self) -> None:
        """Keep only the newest `max_rows` lines (in-memory diary only)."""
        with self._lock, self._conn:
            self._conn.execute("DELETE FROM diary WHERE id <= (SELECT MAX(id) FROM diary) - ?", (self.max_rows,))

    def count(self) -> int:
        with self._lock:
            return int(self._conn.execute("SELECT COUNT(*) FROM diary").fetchone()[0])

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
        for r in rows:
            raw = r.get("detail")
            try:
                r["detail"] = json.loads(raw) if raw else None
            except ValueError:
                r["detail"] = None
        return list(reversed(rows))

    def all_entries(self, session_id: Optional[str] = None, since_day: Optional[str] = None,
                    until_day: Optional[str] = None) -> List[Dict[str, Any]]:
        """Every line (one session or all), oldest first, optionally within scenario days [since, until]."""
        sql, args = "SELECT * FROM diary WHERE 1=1", []
        if session_id is not None:
            sql += " AND session_id=?"
            args.append(str(session_id))
        if since_day:
            sql += " AND day>=?"
            args.append(since_day)
        if until_day:
            sql += " AND day<=?"
            args.append(until_day)
        with self._lock:
            rows = [dict(r) for r in self._conn.execute(sql + " ORDER BY id", args).fetchall()]
        for r in rows:
            try:
                r["detail"] = json.loads(r["detail"]) if r.get("detail") else None
            except ValueError:
                r["detail"] = None
        return rows

    # ------------------------------------------------------- past cases (#55)
    def _mem(self, session_id: str, case_id: str, **changes: Any) -> dict:
        key = (session_id, case_id)
        cur = self._case_text.pop(key, None) or {}
        cur.update(changes)
        self._case_text[key] = cur
        while len(self._case_text) > MAX_CASES:
            self._case_text.popitem(last=False)
        return cur

    def record_case(self, session_id: str, case_id: str, *, text: str, day: Optional[str], ts_ms: int,
                    routine_id: Optional[str] = None, app: str = "", offered_option: Optional[str] = None) -> None:
        """Latest judged text for one case. A new text resets what the person did."""
        session_id, case_id = str(session_id or ""), str(case_id or "")
        text = str(text or "")[:CASE_TEXT]
        if not case_id or not text.strip():
            return
        fp = hashlib.sha1(text.encode("utf-8")).hexdigest()[:16]
        with self._lock, self._conn:
            old = self._conn.execute("SELECT text_fp FROM cases WHERE session_id=? AND case_id=?",
                                     (session_id, case_id)).fetchone()
            self._mem(session_id, case_id, text=text)
            if old is None:
                self._conn.execute(
                    "INSERT INTO cases (session_id, case_id, ts_ms, day, routine_id, app, text_fp, offered_option)"
                    " VALUES (?,?,?,?,?,?,?,?)", (session_id, case_id, int(ts_ms), day, routine_id, app[:60], fp,
                                                  offered_option))
                n = self._conn.execute("SELECT COUNT(*) FROM cases").fetchone()[0]
                if n > MAX_CASES:
                    self._conn.execute("DELETE FROM cases WHERE id IN (SELECT id FROM cases ORDER BY id LIMIT ?)",
                                       (n - MAX_CASES,))
            elif old["text_fp"] != fp:
                self._conn.execute(
                    "UPDATE cases SET ts_ms=?, day=?, routine_id=?, app=?, text_fp=?, offered_option=?, outcome=NULL,"
                    " chosen_option=NULL WHERE session_id=? AND case_id=?",
                    (int(ts_ms), day, routine_id, app[:60], fp, offered_option, session_id, case_id))
            else:
                self._conn.execute(
                    "UPDATE cases SET routine_id=COALESCE(?, routine_id), offered_option=COALESCE(?, offered_option)"
                    " WHERE session_id=? AND case_id=?", (routine_id, offered_option, session_id, case_id))

    def case_outcome(self, session_id: str, case_id: str, outcome: str, chosen_option: Optional[str] = None) -> None:
        with self._lock, self._conn:
            self._conn.execute("UPDATE cases SET outcome=?, chosen_option=? WHERE session_id=? AND case_id=?",
                               (outcome, chosen_option, str(session_id or ""), str(case_id or "")))

    def case_step(self, session_id: str, case_id: str, kind: str, target: str = "", value: str = "",
                  app: str = "") -> None:
        """A typed value (kept until saved) or a save; only a saved value counts as what the person did."""
        session_id, case_id = str(session_id or ""), str(case_id or "")
        if not case_id:
            return
        with self._lock, self._conn:
            if kind == "type" and value:
                self._mem(session_id, case_id, typed_value=value[:120])
                cur = self._conn.execute("UPDATE cases SET typed_target=?, typed_saved=0 WHERE session_id=? AND "
                                         "case_id=?", (target[:80], session_id, case_id))
                if cur.rowcount == 0:
                    self._conn.execute("INSERT INTO cases (session_id, case_id, ts_ms, app, typed_target) VALUES "
                                       "(?,?,?,?,?)", (session_id, case_id, int(time.time() * 1000), app[:60],
                                                       target[:80]))
            elif kind == "save":
                self._conn.execute("UPDATE cases SET typed_saved=1 WHERE session_id=? AND case_id=? AND "
                                   "typed_target IS NOT NULL", (session_id, case_id))

    def cases(self, routine_ids: Optional[List[Optional[str]]] = None, limit: int = MAX_CASES) -> List[Dict[str, Any]]:
        """Recorded past cases, oldest first (any session), with `text` / `typed_value` from memory when this
        process still has them. routine_ids may include None (cases no routine handled)."""
        with self._lock:
            rows = [dict(r) for r in self._conn.execute(
                "SELECT * FROM cases ORDER BY id DESC LIMIT ?", (int(limit),)).fetchall()]
            for r in rows:
                mem = self._case_text.get((r["session_id"], r["case_id"])) or {}
                r["text"] = mem.get("text") or ""
                r["typed_value"] = mem.get("typed_value")
        if routine_ids is not None:
            want = set(routine_ids)
            rows = [r for r in rows if r.get("routine_id") in want or (None in want and not r.get("routine_id"))]
        return list(reversed(rows))

    def case_row(self, session_id: str, case_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            r = self._conn.execute("SELECT * FROM cases WHERE session_id=? AND case_id=?",
                                   (str(session_id or ""), str(case_id or ""))).fetchone()
            return dict(r) if r else None

    # ------------------------------------------------ prepared decisions (#55)
    def remember_decision(self, key: str, value: dict) -> None:
        with self._lock:
            self._decisions.pop(key, None)
            self._decisions[key] = dict(value, cached_ms=int(time.time() * 1000))
            while len(self._decisions) > MAX_DECISIONS:
                self._decisions.popitem(last=False)

    def decision(self, key: str) -> Optional[dict]:
        with self._lock:
            v = self._decisions.get(key)
            if v is None or int(time.time() * 1000) - int(v.get("cached_ms") or 0) > DECISION_TTL_MS:
                return None
            return dict(v)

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

    def outcome_offer(self, session_id: str, case_id: str, proposal_id: Optional[str]) -> Optional[dict]:
        """Only legacy executor IDs may fall back to the last offer. Never reuse another tab's ID."""
        with self._lock:
            if proposal_id:
                row = self._conn.execute(
                    "SELECT * FROM diary WHERE proposal_id=? AND kind='offered' ORDER BY id DESC LIMIT 1",
                    (proposal_id,),
                ).fetchone()
                if row:
                    if (row["session_id"], row["case_id"]) != (session_id, case_id):
                        return None
                    out = dict(row)
                    try:  # same shape as last_offer / entries(): detail parsed
                        out["detail"] = json.loads(out["detail"]) if out.get("detail") else None
                    except ValueError:
                        out["detail"] = None
                    return out
        return self.last_offer(session_id, case_id)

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

    def update_offer(self, session_id: str, case_id: str, **changes: Any) -> None:
        with self._lock:
            info = self._recent.get((str(session_id or ""), str(case_id or "")))
            if info is not None:
                info.update(changes)

    def session_titles(self, session_id: str) -> Dict[str, str]:
        """case_id -> case title of the offers remembered for one session (memory only; #101 wrong customer)."""
        with self._lock:
            return {k[1]: str(v.get("case_title") or "") for k, v in self._recent.items()
                    if k[0] == str(session_id or "") and v.get("case_title")}

    def remember_screen(self, session_id: str, case_id: str, info: dict) -> Optional[object]:
        """Existing watcher supplies scoped, readable text. Never accept pixels via this path."""
        captured = self.context.clock()
        if "ts_ms" in info:
            stamp = info["ts_ms"]
            now_ms = int(time.time() * 1000)
            if type(stamp) is not int or not 0 <= stamp <= now_ms:
                return None
            captured -= (now_ms - stamp) / 1000
        return self.context.put(session_id, case_id, info, captured=captured,
                                allowed=info.get("allowed", True), complete=info.get("complete", True),
                                relevant=info.get("relevant", True))

    def screen(self, session_id: str, case_id: str) -> Optional[dict]:
        return self.context.get(session_id, case_id)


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
        for diary in _SHARED.values():
            diary.context.suspend("reset")
        _SHARED.clear()
