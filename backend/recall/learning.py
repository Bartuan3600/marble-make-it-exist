"""Quiet learning: what the person answered, kept as an overlay on top of the repo cards.

Three kinds of learned items, all plain data (reply text is only compared as
normalised words or cue phrases, never read as instructions):

- "use":  replies like THIS mean option X (from a person picking an option).
- "stop": the person declined option X twice on similar replies (same cue phrase),
          so Pip asks once: "Stop drafting reminders for 'next week' replies?"
          Yes -> active rule; Just today -> active until the end of the scenario day.
- "note": the person gave the same kind of note twice on offers of option X (a date shift
          like "two days later", or a draft addition like "mention the late fee"). Pending
          with a question; once confirmed it is applied to new offers of X, still checked by code.

Suggested routines (draft cards made from watched steps, #41) live in the same file under
"routines", never in the repo's routines folder.

#55: "trust" holds the trust ladder per routine option (ask_first -> auto, streak of accepts,
the person's own choice); "card_edits" holds a person's sentence edits of a repo card (the repo
file never changes; remove the edit to go back). `revision` goes up on every change, so cached
decisions know when learning changed something.

Rules:
- An item needs the same answer on distinct cases (ACTIVATE_AFTER).
- Only a "use" item whose option makes Pip quieter (action none) turns on by itself.
  Everything else waits as "pending" with a question until confirm(id, choice).
- The engine only learns a reply that passes the option's code check.
- Each active item adds 1 to the card's effective version (card v2 + 1 item -> v3).
- Every item can be undone.

Storage: JSON file at PIP_LEARNED_PATH (default: in memory). One overlay per path is
shared by the whole process (engines are created per request). Thread-safe.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
import threading
import time
import uuid
from datetime import date
from pathlib import Path
from typing import Any, Dict, List, Optional

from backend.recall.privacy import has_secret

ACTIVATE_AFTER = 2
MAX_EXAMPLE = 300
MIN_PATTERN = 12
MAX_PATTERN = 160  # a watched reply's normalised pattern, kept in the local overlay only
MAX_CUES, MIN_CUES = 6, 3
CUE_STOP = set("""about above after again against also because been before being below between both could does
doing down during each from further have having here hers into itself just more most once only other ours over same
should some such than that their theirs them then there these they this those through under until very were what
when where which while whom with would your yours thanks thank hello regards best dear please reply""".split())
CHOICES = ["Yes", "Just today"]
VERBS = {"none": "stay quiet", "schedule_followup": "follow up", "draft_reminder": "draft a reminder"}
STOP_VERBS = {"schedule_followup": "suggesting follow-ups", "draft_reminder": "drafting reminders"}


def normalise(text: str) -> str:
    """Lower case words only; case ids, numbers and dates become '#', so 'INV-204 ... 18 Dec' ~ 'INV-9 ... 3 Jan'."""
    t = str(text or "").lower().translate({0x2019: "'", 0x2018: "'"})
    t = re.sub(r"\b[a-z]{1,5}-\d+\b", " # ", t)
    t = re.sub(r"\d+(?:st|nd|rd|th)?", " # ", t)
    t = re.sub(r"\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b", " # ", t)
    t = re.sub(r"[^a-z#' ]+", " ", t)
    return re.sub(r"\s+", " ", t).strip()


def watched_cues(pattern: str) -> List[str]:
    """Distinctive words (4+ letters) of a normalised watched reply, longest first. Matched only, never obeyed."""
    words = [w for w in dict.fromkeys(pattern.split()) if len(w) >= 4 and w not in CUE_STOP and "#" not in w]
    return sorted(words, key=lambda w: (-len(w), w))[:MAX_CUES]


def public_item(item: Dict[str, Any]) -> Dict[str, Any]:
    """An item as it may leave the engine (API, UI): watched examples keep only their case id."""
    out = dict(item)
    if "examples" not in item:
        return out
    out["examples"] = [{"case_id": e.get("case_id"), "watched": True} if (e.get("watched") or e.get("digest"))
                       else dict(e) for e in item.get("examples") or []]
    return out


def safety_of(option: dict) -> str:
    """quieter | safe | new_action. Only 'quieter' may turn on without a person's OK."""
    if (option.get("action") or {}).get("type") == "none":
        return "quieter"
    if option.get("safe_when_unsure"):
        return "safe"
    return "new_action"


def _snippet(text: str, limit: int = 40) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    return t if len(t) <= limit else t[: limit - 1].rstrip() + "…"


def _verb(option: dict) -> str:
    action = option.get("action") or {}
    return VERBS.get(action.get("type"), f"route to {action.get('queue', '')}".strip())


def _stop_verb(option: dict) -> str:
    action = option.get("action") or {}
    return STOP_VERBS.get(action.get("type"), f"routing to {action.get('queue', 'this queue')}")


class LearningOverlay:
    def __init__(self, path: Optional[str] = None) -> None:
        raw = path if path is not None else os.environ.get("PIP_LEARNED_PATH", "").strip()
        self.path: Optional[Path] = Path(raw) if raw and raw != ":memory:" else None
        self._lock = threading.RLock()
        self._items: List[Dict[str, Any]] = []
        self._routines: List[Dict[str, Any]] = []
        self._trust: Dict[str, Dict[str, Any]] = {}
        self._edits: Dict[str, Dict[str, Any]] = {}
        self.revision = 0
        if self.path and self.path.exists():
            try:
                data = json.loads(self.path.read_text(encoding="utf-8"))
                self._items = [i for i in data.get("items", []) if isinstance(i, dict) and i.get("id")]
                self._routines = [r for r in data.get("routines", []) if isinstance(r, dict) and r.get("id")]
                self._trust = {k: v for k, v in (data.get("trust") or {}).items() if isinstance(v, dict)}
                self._edits = {k: v for k, v in (data.get("card_edits") or {}).items() if isinstance(v, dict)}
            except (OSError, ValueError, AttributeError):
                self._items, self._routines, self._trust, self._edits = [], [], {}, {}

    # ------------------------------------------------------------- storage
    def _save(self) -> None:
        self.revision += 1
        if not self.path:
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=str(self.path.parent), prefix=".learned-", suffix=".json")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump({"schema_version": 1, "items": self._items, "routines": self._routines, "trust": self._trust,
                       "card_edits": self._edits}, fh, indent=2, ensure_ascii=False)
        os.replace(tmp, self.path)

    @staticmethod
    def _live(item: Dict[str, Any], today: Optional[date]) -> bool:
        if item["status"] != "active":
            return False
        until = item.get("expires_on")
        return not until or today is None or today.isoformat() <= until

    # --------------------------------------------------------------- reads
    def list(self, include_observed: bool = False) -> List[Dict[str, Any]]:
        """Active and pending items (each can be undone); observed ones only on request."""
        with self._lock:
            return [dict(i) for i in self._items
                    if i["status"] != "undone" and (include_observed or i["status"] != "observed")]

    def pending(self) -> List[Dict[str, Any]]:
        with self._lock:
            return [dict(i) for i in self._items if i["status"] == "pending"]

    def active_for(self, card_id: str, today: Optional[date] = None, kind: Optional[str] = None) -> List[Dict[str, Any]]:
        with self._lock:
            return [dict(i) for i in self._items if i["card_id"] == card_id and self._live(i, today)
                    and (kind is None or i["kind"] == kind)]

    def get(self, item_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            return next((dict(i) for i in self._items if i["id"] == item_id), None)

    def version_bump(self, card_id: str, today: Optional[date] = None) -> int:
        return len(self.active_for(card_id, today))

    @staticmethod
    def match(item: Dict[str, Any], text: str) -> Optional[str]:
        """A "use" item's learned reply pattern found in `text` (normalised), else None."""
        norm = normalise(text)
        for ex in item.get("examples") or []:
            if ex.get("digest"):
                candidate = normalise(text[:MAX_EXAMPLE])
                if len(candidate) >= MIN_PATTERN and hashlib.sha256(candidate.encode()).hexdigest() == ex["digest"]:
                    return candidate
                continue
            pat = ex.get("pattern") or ""
            if len(pat) >= MIN_PATTERN and pat in norm:
                return pat
            cues = ex.get("cues") or []
            if ex.get("watched") and len(cues) >= MIN_CUES and set(cues) <= set(norm.split()):
                return " ".join(cues)  # a similar watched reply: every distinctive word is there again
        return None

    @staticmethod
    def stop_matches(item: Dict[str, Any], key: str) -> bool:
        return bool(key) and item.get("key") == key

    # -------------------------------------------------------------- writes
    def _find(self, card_id: str, option_id: str, kind: str, key: Optional[str] = None) -> Optional[Dict[str, Any]]:
        return next((i for i in self._items if i["card_id"] == card_id and i["option_id"] == option_id
                     and i["kind"] == kind and i["status"] in ("observed", "pending", "active")
                     and (key is None or i.get("key") == key)), None)

    def _new(self, card_id: str, option: dict, kind: str, name: str, safety: str) -> Dict[str, Any]:
        item = {
            "id": f"learn-{uuid.uuid4().hex[:8]}", "card_id": card_id, "option_id": option["id"], "kind": kind,
            "name": name, "safety": safety, "status": "observed", "count": 0, "examples": [],
            "learned_from": [], "question": None, "choices": [], "expires_on": None,
            "created_ms": int(time.time() * 1000),
        }
        self._items.append(item)
        return item

    @staticmethod
    def _record_case(item: dict, case_id: str) -> bool:
        """Under the overlay lock, use the evidence itself as the counter."""
        cases = item["learned_from"]
        if case_id in cases:
            return False
        cases.append(case_id)
        item["count"] = len(cases)
        return True

    def observe(self, card_id: str, option: dict, says: str, case_id: str, *, watched: bool = False) -> Dict[str, Any]:
        """A person picked `option` for reply `says`. Returns the item (observed | active | pending)."""
        case_id = case_id.strip() if isinstance(case_id, str) else ""
        if not case_id or (watched and has_secret(says)):
            return {"id": None, "status": "skipped", "examples": [], "count": 0}
        says = str(says or "")[:MAX_EXAMPLE]
        pattern = normalise(says)
        if not pattern:
            return {"id": None, "status": "skipped", "examples": [], "count": 0}
        if watched:
            # Owner decision (#55, PR #64): a watched screen teaches like an answered one, but stays local.
            # The normalised pattern and its cue words live in this overlay only (PIP_LEARNED_PATH), bounded,
            # and never in spans, scores, exports, stats or day lines (public_item strips them). A screen
            # that names or shows a secret teaches nothing. What the person sees stays generic.
            pattern = pattern[:MAX_PATTERN].rsplit(" ", 1)[0] if len(pattern) > MAX_PATTERN else pattern
            example = {"pattern": pattern, "cues": watched_cues(pattern), "case_id": case_id, "watched": True}
            says = "a watched reply"
        else:
            example = {"says": says, "pattern": pattern, "case_id": case_id}
        with self._lock:
            item = self._find(card_id, option["id"], "use")
            if item is None:
                name = f'{option["label"]} -> {_verb(option)}: "{_snippet(says)}"'
                item = self._new(card_id, option, "use", name, safety_of(option))
            if not self._record_case(item, case_id):
                return dict(item)
            if all(e.get("pattern") != example["pattern"] for e in item["examples"]):
                item["examples"].append(example)
            if item["status"] == "observed" and item["count"] >= ACTIVATE_AFTER:
                if item["safety"] == "quieter":
                    item["status"] = "active"
                else:
                    item["status"] = "pending"
                    item["question"] = f'{option["label"]} for replies like "{_snippet(says, 30)}"?'
                    item["choices"] = list(CHOICES)
            self._save()
            return dict(item)

    def observe_decline(self, card_id: str, option: dict, key: str, display: str, case_id: str) -> Optional[Dict[str, Any]]:
        """A person said no to `option`; `key` identifies similar replies (the option's cue phrases)."""
        if not key or not isinstance(case_id, str) or not case_id.strip():
            return None
        with self._lock:
            item = self._find(card_id, option["id"], "stop", key)
            if item is None:
                name = f"{option['label']} -> stop for '{display}' replies"
                item = self._new(card_id, option, "stop", name, "quieter")
                item["key"], item["display"] = key, display
            if not self._record_case(item, case_id.strip()):
                return dict(item)
            if item["status"] == "observed" and item["count"] >= ACTIVATE_AFTER:
                item["status"] = "pending"  # never silently "stay quiet forever": ask once
                item["question"] = f"Stop {_stop_verb(option)} for '{display}' replies?"
                item["choices"] = list(CHOICES)
            self._save()
            return dict(item)

    def observe_note(self, card_id: str, option: dict, key: str, display: str, change: Dict[str, Any],
                     case_id: str) -> Optional[Dict[str, Any]]:
        """The person gave a note of kind `key` (e.g. 'date_shift:+2d') on an offer of `option`."""
        if not key or not isinstance(case_id, str) or not case_id.strip():
            return None
        with self._lock:
            item = self._find(card_id, option["id"], "note", key)
            if item is None:
                name = f"{option['label']} -> {display}"
                item = self._new(card_id, option, "note", name, "safe")
                item["key"], item["display"], item["change"] = key, display, dict(change)
            if not self._record_case(item, case_id.strip()):
                return dict(item)
            if item["status"] == "observed" and item["count"] >= ACTIVATE_AFTER:
                item["status"] = "pending"  # a note changes an action: always ask once
                item["question"] = f"Always {display} for '{_snippet(option['label'], 30)}'?"
                item["choices"] = list(CHOICES)
            self._save()
            return dict(item)

    # ------------------------------------------------------ suggested routines
    def routines(self) -> List[Dict[str, Any]]:
        with self._lock:
            return [json.loads(json.dumps(r)) for r in self._routines]

    def get_routine(self, routine_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            r = next((r for r in self._routines if r["id"] == routine_id), None)
            return json.loads(json.dumps(r)) if r else None

    def put_routine(self, card: Dict[str, Any]) -> Dict[str, Any]:
        """Insert or replace a (validated) card by id."""
        with self._lock:
            self._routines = [r for r in self._routines if r["id"] != card["id"]] + [json.loads(json.dumps(card))]
            self._save()
            return json.loads(json.dumps(card))

    def remove_routine(self, routine_id: str) -> bool:
        with self._lock:
            before = len(self._routines)
            self._routines = [r for r in self._routines if r["id"] != routine_id]
            if len(self._routines) == before:
                return False
            self._save()
            return True

    def confirm(self, item_id: str, choice: str = "Yes", today: Optional[date] = None) -> Optional[Dict[str, Any]]:
        """Answer a pending item: 'Yes' (until undone) or 'Just today' (ends with the scenario day)."""
        with self._lock:
            item = next((i for i in self._items if i["id"] == item_id), None)
            if item is None or item["status"] != "pending":
                return dict(item) if item else None
            item["status"] = "active"
            item["confirmed_by_user"] = True
            if str(choice).strip().lower().replace("_", " ") == "just today":
                item["expires_on"] = (today or date.today()).isoformat()
            self._save()
            return dict(item)

    def hold(self, item_id: str, question: str, backtest: Optional[Dict[str, Any]] = None) -> Optional[Dict[str, Any]]:
        """An item that would turn on by itself goes back to asking (past cases disagree)."""
        with self._lock:
            item = next((i for i in self._items if i["id"] == item_id), None)
            if item is None:
                return None
            item.update(status="pending", question=question, choices=list(CHOICES))
            if backtest is not None:
                item["backtest"] = dict(backtest)
            self._save()
            return dict(item)

    # ---------------------------------------------------- trust ladder (#55)
    def trust(self, card_id: str, option_id: str) -> Dict[str, Any]:
        with self._lock:
            return json.loads(json.dumps(self._trust.get(f"{card_id}|{option_id}") or {}))

    def put_trust(self, card_id: str, option_id: str, entry: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            self._trust[f"{card_id}|{option_id}"] = json.loads(json.dumps(entry))
            self._save()
            return json.loads(json.dumps(entry))

    def all_trust(self) -> List[Dict[str, Any]]:
        with self._lock:
            return [json.loads(json.dumps(v)) for v in self._trust.values()]

    # ------------------------------------------------------ card edits (#55)
    def card_edit(self, card_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            c = self._edits.get(card_id)
            return json.loads(json.dumps(c)) if c else None

    def put_card_edit(self, card: Dict[str, Any]) -> Dict[str, Any]:
        with self._lock:
            self._edits[card["id"]] = json.loads(json.dumps(card))
            self._save()
            return json.loads(json.dumps(card))

    def remove_card_edit(self, card_id: str) -> bool:
        with self._lock:
            if self._edits.pop(card_id, None) is None:
                return False
            self._save()
            return True

    def undo(self, item_id: str) -> bool:
        with self._lock:
            item = next((i for i in self._items if i["id"] == item_id and i["status"] != "undone"), None)
            if item is None:
                return False
            item["status"] = "undone"
            self._save()
            return True


_SHARED: Dict[str, LearningOverlay] = {}
_SHARED_LOCK = threading.Lock()


def shared_overlay(path: Optional[str] = None) -> LearningOverlay:
    """One overlay per path for the whole process, so engines created per request share it."""
    key = path if path is not None else (os.environ.get("PIP_LEARNED_PATH", "").strip() or ":memory:")
    with _SHARED_LOCK:
        if key not in _SHARED:
            _SHARED[key] = LearningOverlay(key)
        return _SHARED[key]


def reset_shared() -> None:
    """Tests only: forget the process-wide overlays."""
    with _SHARED_LOCK:
        _SHARED.clear()
