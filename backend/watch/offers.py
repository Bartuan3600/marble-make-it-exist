"""What the watcher does with the brain's answer: offers (one current, some parked),
a macOS notification, and a loopback feed for the desktop pill.

Pure Python stdlib. No macOS calls except `osascript` in Notifier (injectable),
so this file is tested on Linux. The watcher forwards feedback or reserves a native
Reminder for the Mac client. It cannot save, send or undo anything.

Shape follows the Chrome receiver in desktop-shell (PR #61): the current offer is
{offer_id, revision, binding: "<session>/<case_id>", state} or null; an action names
the exact offer and revision it answers, and anything else is refused (409).
"""

from __future__ import annotations

import hashlib
import http.client
from copy import deepcopy
from pathlib import Path
import json
import re
import subprocess
import threading
import time
import urllib.error
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from collections import OrderedDict
from typing import Callable, Dict, List, NamedTuple, Optional, Tuple
from urllib.parse import parse_qs, urlsplit

from backend import loopback

OFFER_DECISIONS = ("offer", "ask_mid_run")
DEFAULT_MAX_AGE_S = 1800.0  # an offer nobody answered ends after 30 min
DEFAULT_MAX_PARKED = 5  # parked offers kept; the oldest goes first
DEFAULT_NOTIFY_GAP_S = 60.0  # the same offer is not shown twice within this time
MAX_WAIT_S = 30.0  # long-poll cap
MAX_BODY = 4096
MAX_NOTE = 280  # NoticeEvent.user_note
NOTE_TIMEOUT_S = 20.0
ACTIONS = {"accept": "accepted", "dismiss": "dismissed", "waveOff": "dismissed"}  # waveOff: Chrome receiver name
OUTCOME_KIND = {"accepted": "accepted", "dismissed": "waved_off"}  # contracts OutcomeEvent.kind
LOOPBACK_NAMES = ("127.0.0.1", "localhost", "[::1]")

# "Follow up Mon 14 Dec? ⌥↑" -> "Follow up Mon 14 Dec?" (key hints belong to the pill, not a notification)
_KEY_HINT = re.compile(r"\s*(?:[⌥⌘⇧⌃]+\s*\S{1,3}|\[[^\]\n]{1,12}\])\s*$")


def strip_key_hint(pill: str) -> str:
    return _KEY_HINT.sub("", pill or "").strip()


def short_reason(text: str, limit: int = 90) -> str:
    """First sentence of `why`, one line, at most `limit` chars."""
    line = " ".join((text or "").split())
    m = re.search(r"[.!?](?:\s|$)", line)
    if m:
        line = line[: m.start() + 1]
    return line if len(line) <= limit else line[: limit - 1].rstrip() + "…"


def content_fingerprint(text: str) -> str:
    """What an offer is bound to: the window's text only (focus moves do not end an offer)."""
    return hashlib.sha1((text or "").encode("utf-8", "replace")).hexdigest()[:16]


def window_binding(app: str, title: str, fp: str) -> str:
    """Opaque id of the window state an offer was made for (no text)."""
    return hashlib.sha1(f"{app}\n{title}\n{fp}".encode("utf-8", "replace")).hexdigest()[:12]


def is_offer(result: Dict[str, object]) -> bool:
    return result.get("decision") in OFFER_DECISIONS and bool(result.get("pill_text"))

# ---------------------------------------------------------------- offers: current + parked


def _trace_sources() -> Dict[str, List[str]]:
    """Only bundled, synthetic Marble examples cited by the same routine. No user metrics."""
    backend = Path(__file__).resolve().parents[1]
    fixtures = backend.parent / "docs" / "marble-reference" / "upstream" / "data"
    sources = {}
    for card in (backend / "recall" / "routines").glob("*.json"):
        try:
            routine = json.loads(card.read_text(encoding="utf-8"))
            if routine.get("id") != card.stem:
                continue
            referenced = routine.get("learned_from") or []
            for trace in sorted((fixtures / card.stem / "rollouts").glob("*.json")):
                if trace.stem not in referenced:
                    continue
                sample = json.loads(trace.read_text(encoding="utf-8"))
                if (sample.get("workflow_id") == card.stem and sample.get("rollout_id") == trace.stem
                        and sample.get("provenance") == "synthetic" and sample.get("events")):
                    sources.setdefault(card.stem, []).append(trace.stem)
        except (OSError, ValueError, TypeError, AttributeError):
            continue
    return sources


_TRACE_SOURCES = _trace_sources()


def _repeat_targets(result):
    raw = result.get("repeat_targets")
    if (result.get("action_type") != "none" or result.get("ghost_fields") or not result.get("proposal_id")
            or not result.get("case_id") or not result.get("workflow_id") or not isinstance(raw, list)):
        return []
    if not isinstance(result["case_id"], str):
        return []
    seen = {result["case_id"]}
    targets = []
    for row in raw:
        cid = row.get("case_id") if isinstance(row, dict) else None
        if not isinstance(cid, str) or not re.fullmatch(r"[\w.-]{1,100}", cid) or cid in seen:
            return []
        seen.add(cid)
        # Recall's public repeat label is the case ID. Never carry extra source text.
        targets.append({"case_id": cid, "label": cid})
    return targets


class SourceReview(NamedTuple):
    """Only the live source check can authorize. A warning can only explain refusal."""
    matches: bool
    warning: Optional[Dict[str, str]] = None


class OfferBoard:
    """Offers the brain made, each bound to its window + case + content fingerprint.

    At most one offer is `current` (its window is in front and the user is not typing
    there). Leaving the window or typing in it PARKS the offer: hidden from the
    foreground, still listed. Coming back to the same window with unchanged content
    makes it current again (no new model call; the watcher checks the fingerprint).
    An offer ends only when its window's content changed, it was accepted or
    dismissed, it is older than max_age_s, too many are parked, the watcher sent a newer
    notice (the API then holds a newer proposal for this session), or the watcher quits.

    `revision` is the board's change counter (never resets in one run; for long-poll).
    Each offer keeps the revision it was published at: an action must name
    offer_id + that revision, anything else is stale (409). Thread-safe.
    """

    def __init__(self, session: Optional[str] = None, clock_s: Callable[[], float] = time.monotonic,
                 max_age_s: float = DEFAULT_MAX_AGE_S, max_parked: int = DEFAULT_MAX_PARKED,
                 log: Callable[[str], None] = print,
                 cancel: Optional[Callable[[str], None]] = None):
        self.session = session or str(uuid.uuid4())
        self.cancel = cancel
        self.clock_s = clock_s
        self.max_age_s = max(1.0, float(max_age_s))
        self.max_parked = max(0, int(max_parked))
        self.log = log
        self.revision = 0
        self.offers: "OrderedDict[str, Dict[str, object]]" = OrderedDict()  # oldest first
        self.current_id: Optional[str] = None
        self.closed = False
        self.approve_reminder = None
        self._repeat_origin = None
        self.outcomes: List[Tuple[str, str, str]] = []  # (case_id, proposal_id, mode): ids only
        self._cond = threading.Condition()

    # -- internal (call with the lock held)
    def _bump(self) -> int:
        self.revision += 1
        self._cond.notify_all()
        return self.revision

    def _drop(self, offer_id: str, reason: str) -> Optional[Dict[str, object]]:
        off = self.offers.pop(offer_id, None)
        if off is None:
            return None
        if self.current_id == offer_id:
            self.current_id = None
        self._bump()
        self.log(f"[feed] offer {offer_id} case={off['case_id']} ended ({reason}) rev={self.revision}")
        return off

    def _trim_parked(self) -> None:
        parked = [oid for oid in self.offers if oid != self.current_id]
        for oid in parked[: max(0, len(parked) - self.max_parked)]:
            self._drop(oid, "too_many_parked")

    # -- writes
    def publish(self, result: Dict[str, object], app: str, title: str, content_fp: str, front: bool,
                verify: Optional[Callable[[dict], SourceReview]] = None, *, source=None, corrected: bool = False) -> str:
        """Store a brain offer for window (app, title) with this content. -> offer_id ('' if refused)."""
        if not is_offer(result):
            return ""
        case_id = str(result.get("case_id") or "")
        workflow = str(result.get("workflow_id") or "")
        proposal = {
            "workflow_id": workflow,
            "action_type": str(result.get("action_type") or ""),
            "learned_from": list(_TRACE_SOURCES.get(workflow, [])),
            "proposal_id": str(result.get("proposal_id") or ""),
            "case_id": case_id,
            "decision": str(result.get("decision")),
            "kind": str(result.get("kind") or ""),
            "routine_name": str(result.get("routine_name") or ""),
            "pill_text": str(result.get("pill_text") or ""),
            "what": str(result.get("what") or ""),
            "why": str(result.get("why") or ""),
            "source_summary": str(result.get("source_summary") or ""),
            "requires_send_confirmation": bool(result.get("requires_send_confirmation")),
            "ghost_fields": [
                {k: str(g.get(k) or "") for k in ("field_id", "label", "value")}
                for g in (result.get("ghost_fields") or []) if isinstance(g, dict)
            ][:4],
            # evidence_quote is left out on purpose: it quotes the window, which stays in the window.
        }
        if proposal["kind"] == "question" and result.get("model_read") is True:
            proposal["model_read"] = True  # "Maybe ...?": the one question a yes may answer
        if proposal["kind"] == "repeat_offer":
            targets = _repeat_targets(result)
            if not targets:
                return ""
            proposal.update(repeat_targets=targets, remaining_count=len(targets))
        count = result.get("verified_run_count")
        if type(count) is int and count >= 0:
            proposal["verified_run_count"] = count
        with self._cond:
            if self.closed:
                return ""
            for oid, off in list(self.offers.items()):  # one offer per window state
                if off["window_key"] == (app, title):
                    self._drop(oid, "replaced")
            offer_id = "offer-" + uuid.uuid4().hex[:12]
            rev = self._bump()
            self.offers[offer_id] = {
                "offer_id": offer_id,
                "revision": rev,
                "binding": f"{self.session}/{case_id}",
                "case_id": case_id,
                "window_key": (app, title),
                "content_fp": content_fp,
                "verify": verify,  # private window check, never included in the feed
                "window": window_binding(app, title, content_fp),
                "since_s": self.clock_s(),
                "proposal": proposal,
                "source": source,
                "verified": front,
                "corrected": corrected,
            }
            if front:
                self.current_id = offer_id
            self._trim_parked()
        state = "current" if front else "parked"
        self.log(f"[feed] offer {offer_id} case={case_id} {state} rev={rev} pill=<{len(proposal['pill_text'])} chars>")
        return offer_id

    def park_unless(self, key: Optional[Tuple[str, str]], typing: bool) -> Optional[str]:
        """Hide the current offer if its window is not in front or the user types there."""
        with self._cond:
            off = self.offers.get(self.current_id) if self.current_id else None
            if off is None:
                return None
            if off["window_key"] == key and (not typing or "pending_until" in off):
                # The key that submitted a correction must not make Stop unreachable.
                return None
            reason = "typing" if off["window_key"] == key else "left_window"
            if "pending_until" in off or (off["corrected"] and reason == "left_window"):
                self._drop(off["offer_id"], reason)
            else:
                if reason == "typing":
                    off["verified"] = False  # recheck after typing before allowing approval
                self.current_id = None
                rev = self._bump()
                self.log(f"[feed] offer {off['offer_id']} parked ({reason}) rev={rev}")
                return reason
        self._cancel_stale(off)
        return reason

    def unpark(self, offer_id: str) -> bool:
        with self._cond:
            if offer_id not in self.offers or self.current_id == offer_id or self.closed:
                return False
            self.current_id = offer_id
            self.offers[offer_id]["verified"] = True
            self.offers.move_to_end(offer_id)
            rev = self._bump()
        self.log(f"[feed] offer {offer_id} current again rev={rev}")
        return True

    def find(self, key: Optional[Tuple[str, str]]) -> Optional[Dict[str, object]]:
        """The live offer for window (app, title), current or parked."""
        with self._cond:
            for off in self.offers.values():
                if off["window_key"] == key:
                    return dict(off)
        return None

    def _cancel_stale(self, offer: Optional[Dict[str, object]]) -> None:
        # Always drop the revision first. Never block feed reads on a loopback request.
        if offer:
            self.cancel_proposal(offer["proposal"]["proposal_id"])

    def cancel_proposal(self, pid: str) -> None:
        if pid and self.cancel:
            try:
                self.cancel(pid)
            except Exception as exc:
                self.log(f"[feed] cancellation not confirmed: {type(exc).__name__}")

    def invalidate(self, offer_id: str, reason: str) -> bool:
        with self._cond:
            offer = self._drop(offer_id, reason)
        self._cancel_stale(offer)
        return offer is not None

    def retire_all(self, reason: str) -> int:
        """End every offer (current and parked). -> how many.

        The API keeps ONE live proposal per session: each new notice from this watcher replaces
        the previous one there (executor/runner.py `notice`), so feedback on an older offer would
        be refused (409). The watcher calls this just before it posts a notice, so the feed never
        lists an offer the API would call stale."""
        with self._cond:
            ids = list(self.offers)
            for oid in ids:
                self._drop(oid, reason)
        return len(ids)

    def record_outcome(self, case_id: str, proposal_id: str, mode: str) -> None:
        """An answer the API took (or could not be asked about). Ids only."""
        with self._cond:
            self.outcomes.append((case_id, proposal_id, mode))

    def expire(self) -> int:
        """Drop offers older than max_age_s. -> how many."""
        now = self.clock_s()
        with self._cond:
            old = [oid for oid, off in self.offers.items() if now - float(off["since_s"]) > self.max_age_s
                   or now >= off.get("pending_until", float("inf"))]
            expired = [self._drop(oid, "expired") for oid in old]
        for offer in expired:
            self._cancel_stale(offer)
        return len(old)

    def reserve_note(self, offer_id: str, revision: int) -> Optional[Dict[str, object]]:
        """One writer for this revision. Keep the original binding available for Stop."""
        self.expire()
        with self._cond:
            off = self.offers.get(offer_id)
            if (self.closed or not off or offer_id != self.current_id or off["revision"] != revision
                    or not off["source"] or not off["verified"] or "pending_until" in off):
                return None
            off["pending_until"] = self.clock_s() + NOTE_TIMEOUT_S
            self._bump()
            return dict(off)

    def pending(self, original: dict) -> bool:
        with self._cond:
            off = self.offers.get(original["offer_id"])
            now = self.clock_s()
            return bool(not self.closed and off and self.current_id == original["offer_id"]
                        and off["revision"] == original["revision"] and now < off.get("pending_until", 0)
                        and now - off["since_s"] <= self.max_age_s)

    def replace_pending(self, original: dict, result: dict) -> bool:
        """Compare and replace under the same lock as dismissal. No provisional parked result."""
        with self._cond:
            if not self.pending(original):
                return False
            return bool(self.publish(result, *original["window_key"], original["content_fp"], front=True,
                                     source=original["source"], verify=original["verify"], corrected=True))

    def _can_accept(self, off: dict) -> bool:
        # A regular offer can still be answered from the parked list after its first verification.
        return (off["verified"] and "pending_until" not in off
                and (off["proposal"]["kind"] != "question" or off["proposal"].get("model_read") is True)
                and (not off["corrected"] or off["offer_id"] == self.current_id))

    def act(self, action: object, offer_id: object, revision: object, verify=None) -> Tuple[int, Dict[str, object]]:
        """-> (http status, body). Only a live offer named by its exact offer_id + revision counts.

        200 here only claims the offer (it ends at once, so a second click is 409). The feed then
        asks the API (see outcome_verdict) and answers the caller with the API's verdict."""
        mode = ACTIONS.get(action) if isinstance(action, str) else None
        if mode is None or not isinstance(offer_id, str) or type(revision) is not int:
            return 400, {"error": "expected {action: accept|dismiss, offer_id: str, revision: int}"}
        self.expire()  # A click can arrive between watcher ticks.
        with self._cond:
            off = self.offers.get(offer_id)
            if (off is None or off["revision"] != revision or self.closed
                    or (mode == "accepted" and not self._can_accept(off))):
                return 409, {"error": "stale", "revision": self.revision}
            proposal = off["proposal"]
            feedback_only = proposal["action_type"] not in ("", "schedule_followup")
            native = mode == "accepted" and self.approve_reminder is not None and not feedback_only
            check = native or (mode == "accepted" and offer_id == self.current_id and off["source"] is not None)
            if native and self.current_id != offer_id:
                return 409, {"error": "stale", "revision": self.revision}

        # Never wait for the Mac reader with the board locked. A tick, a dismissal
        # or a second click can retire this offer while the read is in progress.
        if check:
            if native and off["verify"]:
                review = off["verify"](off)
            else:
                review = SourceReview(bool(not native and verify and verify(off)))
            self.expire()
            if not review.matches or review.warning:
                retired = self.invalidate(offer_id, "source_changed")
                response = {"error": "stale", "revision": self.revision}
                if retired and review.warning:
                    response["warning"] = review.warning
                return 409, response
        with self._cond:
            if (self.offers.get(offer_id) is not off or (check and self.current_id != offer_id)
                    or (mode == "accepted" and not self._can_accept(off))):
                return 409, {"error": "stale", "revision": self.revision}
            self._drop(offer_id, mode)
            live = self.revision
            self._repeat_origin = None
            if mode == "accepted":
                self._repeat_origin = live, offer_id, off["window_key"], off["content_fp"], proposal["workflow_id"]
        claim = {"ok": True, "revision": live, "mode": mode, "offer_id": offer_id,
                 "case_id": proposal["case_id"], "proposal_id": proposal["proposal_id"]}
        if "pending_until" in off:
            claim["stopped"] = True
        if off["corrected"]:
            claim["corrected"] = True
        if feedback_only:
            claim["feedback_only"] = True
        if proposal["kind"] == "repeat_offer":
            claim["advisory"] = True
        return 200, claim

    def follow_up(self, claim, result) -> bool:
        """An outcome may return one new offer. Recheck its window before it becomes visible."""
        with self._cond:
            origin = self._repeat_origin
            if (not origin or origin[:2] != (self.revision, claim.get("offer_id"))
                    or claim.get("revision") != self.revision or claim.get("advisory")
                    or result.get("kind") != "repeat_offer" or result.get("case_id") != claim.get("case_id")
                    or result.get("workflow_id") != origin[4] or result.get("proposal_id") == claim.get("proposal_id")):
                return False
            self._repeat_origin = None
            return bool(self.publish(result, *origin[2], origin[3], front=False))

    def close(self, reason: str = "quit") -> None:
        with self._cond:
            pending = [self._drop(oid, reason) for oid in list(self.offers)]
            self.closed = True
            self._cond.notify_all()
        for offer in pending:
            self._cancel_stale(offer)

    # -- reads
    def snapshot(self) -> Dict[str, object]:
        with self._cond:
            return self._snapshot()

    def _snapshot(self) -> Dict[str, object]:
        now = self.clock_s()
        current = None
        parked = []
        for oid, off in self.offers.items():
            age = round(now - float(off["since_s"]), 1)
            if oid == self.current_id:
                pending = "pending_until" in off
                remaining = self.max_age_s - age
                if pending:
                    remaining = min(remaining, off["pending_until"] - now)
                current = {
                    "offer_id": oid,
                    "revision": off["revision"],
                    "binding": off["binding"],
                    "window": off["window"],
                    "age_s": age,
                    "expires_in_s": round(max(0.0, remaining), 1),
                    "state": {"mode": "pending" if pending else "offer", "watching": True, "executes": False,
                              "proposal": None if pending else deepcopy(off["proposal"])},
                }
            else:
                p = off["proposal"]
                parked.append({"offer_id": oid, "revision": off["revision"], "case_id": off["case_id"],
                               "routine_name": p["routine_name"], "pill_text": p["pill_text"], "age_s": age})
        parked.reverse()  # newest first
        return {"session": self.session, "revision": self.revision, "closed": self.closed,
                "current": current, "parked": parked}

    def wait(self, after: int, timeout_s: float) -> Dict[str, object]:
        """Return as soon as revision > after (or closed), else after timeout_s."""
        deadline = time.monotonic() + max(0.0, min(MAX_WAIT_S, timeout_s))
        with self._cond:
            while self.revision <= after and not self.closed:
                left = deadline - time.monotonic()
                if left <= 0:
                    break
                self._cond.wait(left)
            return self._snapshot()

# ---------------------------------------------------------------- macOS notification

_OSA = ["-e", "on run argv",
        "-e", "display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv)",
        "-e", "end run"]


def notification_text(result: Dict[str, object]) -> Tuple[str, str, str]:
    """(title, subtitle, body) for an offer: Pip / routine name / pill without key hint + reason."""
    pill = strip_key_hint(str(result.get("pill_text") or ""))
    reason = short_reason(str(result.get("why") or ""))
    body = pill + ("\n" + reason if reason and reason != pill else "")
    return "Pip", str(result.get("routine_name") or ""), body


class Notifier:
    """`display notification` via osascript. Text goes in as argv, never into the script."""

    def __init__(self, run=subprocess.run, clock_s: Callable[[], float] = time.monotonic,
                 gap_s: float = DEFAULT_NOTIFY_GAP_S, log: Callable[[str], None] = print):
        self.run = run
        self.clock_s = clock_s
        self.gap_s = max(0.0, float(gap_s))
        self.log = log
        self._last: Dict[str, float] = {}
        self.shown = 0

    def __call__(self, result: Dict[str, object]) -> Optional[int]:
        """Show one offer. -> osascript exit code, or None if nothing was shown."""
        if not is_offer(result):
            return None
        title, subtitle, body = notification_text(result)
        key = hashlib.sha1(f"{result.get('case_id')}\n{body}".encode("utf-8", "replace")).hexdigest()
        now = self.clock_s()
        if now - self._last.get(key, -1e18) < self.gap_s:
            self.log(f"[notify] duplicate for {result.get('case_id')} skipped")
            return None
        self._last = {k: t for k, t in self._last.items() if now - t < self.gap_s}  # stay bounded
        self._last[key] = now
        try:
            done = self.run(["osascript", *_OSA, "--", body, title, subtitle],
                            capture_output=True, timeout=5, check=False)
            code = int(getattr(done, "returncode", 1))
        except (OSError, subprocess.SubprocessError) as exc:
            self.log(f"[notify] osascript failed: {type(exc).__name__}")
            return None
        self.shown += code == 0
        self.log(f"[notify] {result.get('case_id')} body=<{len(body)} chars> osascript exit={code}")
        return code


# ---------------------------------------------------------------- outcome forwarding


def outcome_verdict(api_status: Optional[int], body: Dict[str, object],
                    revision: int) -> Tuple[int, Dict[str, object]]:
    """What the feed caller hears after the API was asked about an answer.

    2xx -> 200 forwarded. No API configured, unreachable (None) or an API without the route (404)
    -> 200 with forwarded: false (recorded locally only). 409 -> 409 stale: the API no longer
    takes feedback for that proposal. Anything else -> 502. The feed never says 200 for an answer
    the API refused."""
    if api_status is not None and 200 <= api_status < 300:
        return 200, dict(body, forwarded=True, api_status=api_status)
    if api_status is None or api_status == 404:
        return 200, dict(body, forwarded=False, api_status=api_status)
    if api_status == 409:
        return 409, {"error": "stale", "revision": revision, "api_status": 409}
    return 502, {"error": "api_rejected", "revision": revision, "api_status": api_status}


class OutcomePoster:
    """POST /api/v1/outcome. Return the status, optionally paired with a repeat, or None if unreachable.

    The API answers 200 when it recorded the feedback and 409 when the proposal is no longer the
    session's live one (stale approval). A 404 (older API without the route) is tolerated."""

    def __init__(self, base_url: str, timeout_s: float = 5.0, log: Callable[[str], None] = print, token: str = ""):
        self.headers = loopback.headers(base_url, token)
        self.url = base_url.rstrip("/") + "/api/v1/outcome"
        self.timeout_s = timeout_s
        self.log = log

    def __call__(self, session_id: str, case_id: str, proposal_id: str, mode: str):
        body = {"session_id": session_id, "case_id": case_id, "kind": OUTCOME_KIND.get(mode, mode)}
        if proposal_id:
            body["proposal_id"] = proposal_id
        req = urllib.request.Request(self.url, data=json.dumps(body).encode("utf-8"), method="POST", headers=self.headers)
        try:
            with loopback.open_url(req, self.timeout_s) as resp:
                status = resp.status
                if status == 200 and mode == "accepted":
                    try:
                        response = json.loads(resp.read(65536))
                        follow = response.get("next_proposal") if isinstance(response, dict) else None
                        if isinstance(follow, dict) and follow.get("kind") == "repeat_offer":
                            return status, follow
                    except (ValueError, OSError, http.client.HTTPException):
                        pass  # The outcome succeeded. An unreadable follow-up grants nothing.
        except urllib.error.HTTPError as exc:
            status = exc.code
        except (OSError, ValueError) as exc:
            self.log(f"[feed] outcome {case_id} not forwarded: {type(exc).__name__}")
            return None
        note = {404: " (route missing; recorded locally only)", 409: " (refused: stale proposal)"}.get(status, "")
        self.log(f"[feed] outcome {case_id} {body['kind']} -> HTTP {status}{note}")
        return status


# ---------------------------------------------------------------- loopback feed


def reminder_approval(base_url: str, token: str, session_id: str):
    """Reserve a native save. Never send the per-launch token through a proxy or redirect."""
    url = urlsplit(base_url)
    if (url.scheme != "http" or url.hostname not in ("127.0.0.1", "localhost") or url.username is not None
            or url.path or url.query or url.fragment or not re.fullmatch(r"[a-fA-F0-9]{64}", token)):
        raise ValueError("Native Reminders require a loopback API and a 32-byte hex launch token")
    port = 80 if url.port is None else url.port
    if not port:
        raise ValueError("Native Reminders require a listening API port")

    def approve(claim, revision):
        event = {k: claim[k] for k in ("case_id", "proposal_id", "offer_id")}
        event.update(kind="approved", session_id=session_id, revision=revision)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            conn.request("POST", "/_native/reminder", json.dumps(event),
                         {"Content-Type": "application/json", "Authorization": "Bearer " + token})
            reply = conn.getresponse()
            if reply.status == 200 and json.loads(reply.read(4096)).get("ok") is True:
                return 200, dict(claim, forwarded=True, api_status=200)
            return (409 if reply.status == 409 else 502), {"error": "unconfirmed", "api_status": reply.status}
        finally:
            conn.close()
    return approve


def _loopback_host(value: str, port: int) -> bool:
    return value in {f"{name}:{port}" for name in LOOPBACK_NAMES}


def _loopback_origin(origin: str) -> bool:
    parts = urlsplit(origin)
    return parts.scheme in ("http", "https") and parts.hostname in ("127.0.0.1", "localhost", "::1")


Verdict = Optional[Tuple[int, Dict[str, object]]]


def make_handler(board: OfferBoard, on_act: Callable[[int, Dict[str, object]], Verdict],
                 log: Callable[[str], None] = print, *, on_note=None, verify=None, token: str = ""):
    """With a launch token every read and answer must carry it. on_act(200, claim) runs after the board accepted an answer (the offer has ended). It returns
    the final (status, body) for the caller (the API's verdict), or None to keep the board's 200."""
    class FeedHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "pip-watch-feed"
        sys_version = ""

        def _guard(self) -> bool:
            port = self.server.server_address[1]
            if not _loopback_host(self.headers.get("Host", ""), port):
                self._send(403, {"error": "host not allowed"})  # DNS rebinding
                return False
            origin = self.headers.get("Origin")
            if origin is not None and not _loopback_origin(origin):
                self._send(403, {"error": "origin not allowed"})  # web pages, file:// and "null"
                return False
            if token and not loopback.authorized(self.headers.get("Authorization"), token):
                self._send(403, {"error": "launch token required"})  # another program on this Mac
                return False
            return True

        def _send(self, status: int, body: Dict[str, object]) -> None:
            data = json.dumps(body, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            if status >= 400:  # an unread body must not be parsed as the next request
                self.send_header("Connection", "close")
                self.close_connection = True
            self.end_headers()  # no Access-Control-Allow-Origin: browsers cannot read this cross-origin
            self.wfile.write(data)

        def do_GET(self):  # noqa: N802
            if not self._guard():
                return
            url = urlsplit(self.path)
            if url.path != "/v1/offer":
                self._send(404, {"error": "unknown route"})
                return
            q = parse_qs(url.query)
            try:
                after = int(q.get("after", ["-1"])[0])
                wait = float(q.get("wait", ["0"])[0])
            except ValueError:
                self._send(400, {"error": "after and wait must be numbers"})
                return
            same_run = q.get("session", [board.session])[0] == board.session  # a restarted watcher answers at once
            snap = board.wait(after, wait) if wait > 0 and after >= 0 and same_run else board.snapshot()
            self._send(200, snap)

        def do_POST(self):  # noqa: N802
            if not self._guard():
                return
            if urlsplit(self.path).path != "/v1/act":
                self._send(404, {"error": "unknown route"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                length = -1
            if length < 0 or length > MAX_BODY:
                self._send(413, {"error": "body too large"})
                return
            raw = self.rfile.read(length)
            if self.headers.get("Content-Type", "").split(";")[0].strip() != "application/json":
                self._send(415, {"error": "send application/json"})  # forces a CORS preflight in browsers
                return
            try:
                body = json.loads(raw.decode("utf-8") or "{}")
            except (UnicodeDecodeError, ValueError):
                body = None
            if not isinstance(body, dict):
                self._send(400, {"error": "expected a JSON object"})
                return
            action, oid, rev = body.get("action"), body.get("offer_id"), body.get("revision")
            if action == "note":
                note = body.get("user_note")
                if (not on_note or set(body) != {"action", "offer_id", "revision", "user_note"}
                        or not isinstance(oid, str) or type(rev) is not int
                        or not isinstance(note, str) or not note.strip() or len(note) > MAX_NOTE
                        or re.search(r"[\x00-\x1f\x7f\ud800-\udfff]", note)):
                    self._send(400, {"error": "invalid_note"})
                elif "?" in note or re.match(r"(?i)^why\b", note.strip()):
                    self._send(400, {"error": "read_proposal_why"})
                else:
                    self._send(*on_note(oid, rev, note.strip()))
                return
            if "user_note" in body:
                self._send(400, {"error": "unexpected_note"})
                return
            status, out = board.act(action, oid, rev, verify)
            if status == 200:
                claim = out
                try:
                    if board.approve_reminder and claim["mode"] == "accepted" and not claim.get("feedback_only"):
                        verdict = board.approve_reminder(claim, body["revision"])
                    else:
                        verdict = on_act(status, claim)
                except Exception as exc:  # the answer was taken; never leave the caller hanging
                    log(f"[feed] answer for {claim['offer_id']} failed: {type(exc).__name__}")
                    verdict = (500, {"error": "internal", "revision": board.revision})
                if verdict is not None:
                    status, out = verdict
                if status == 200 and not claim.get("stopped"):
                    board.record_outcome(str(claim["case_id"]), str(claim["proposal_id"]), str(claim["mode"]))
                elif status != 200:
                    log(f"[feed] {claim['mode']} {claim['offer_id']} refused by the API: HTTP {out.get('api_status', status)}")
            self._send(status, out)

        def do_OPTIONS(self):  # noqa: N802  (no CORS preflight is ever granted)
            self._send(405, {"error": "no cross-origin access"})

        def log_message(self, *args):  # paths and clients stay out of the log
            pass

    return FeedHandler


class FeedServer:
    """Loopback-only HTTP feed. Port 0 picks a free port (see .port)."""

    def __init__(self, board: OfferBoard, port: int, on_act: Callable[[int, Dict[str, object]], Verdict] = lambda s, b: None,
                 log: Callable[[str], None] = print, *, on_note=None, verify=None, token: str = ""):
        self.board = board
        handler = make_handler(board, on_act, log, on_note=on_note, verify=verify, token=token)
        self.httpd = ThreadingHTTPServer(("127.0.0.1", int(port)), handler)
        self.httpd.daemon_threads = True
        self.port = self.httpd.server_address[1]
        self._thread = threading.Thread(target=self.httpd.serve_forever, kwargs={"poll_interval": 0.2}, daemon=True)

    def start(self) -> "FeedServer":
        self._thread.start()
        return self

    def stop(self) -> None:
        self.board.close("quit")
        self.httpd.shutdown()
        self.httpd.server_close()
