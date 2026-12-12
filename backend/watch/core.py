"""Pure watcher logic: moment detection, allow-list, case ids, NoticeEvents, steps.

No system access here. Everything that touches macOS or the network is passed in
(see macos.py and Watcher's constructor), so this file runs and is tested on Linux.
"""

from __future__ import annotations

import base64
import hashlib
import json
import re
import threading
import time
import urllib.request
from collections import OrderedDict, deque
from dataclasses import dataclass, field
from datetime import date
from typing import Callable, Deque, Dict, Iterable, List, Optional, Set, Tuple
from urllib.parse import urlsplit

from backend import loopback
from backend.watch.axtext import TextBounds, TextResult, fingerprint, preview, want_screenshot
from backend.watch.offers import SourceReview, content_fingerprint, is_offer, outcome_verdict

DEFAULT_PAUSE_MS = 2000  # rollouts: people pause ~2.58 s after reading; fire a bit earlier
FLOOR_MS = 600  # below this the user is typing or moving: never fire
DEFAULT_COOLDOWN_MS = 20000  # quiet time between two notices
DEFAULT_INTERVAL_MS = 300
SWITCH_SLACK_MS = 1000  # the click that switched windows lands up to ~1 tick before we see it
DEFAULT_CASE_REGEX = r"\b([A-Z]{1,5}-\d{2,6})\b"  # INV-204, P-104
LOOPBACK_HOSTS = set(loopback.HOSTS)
MAX_SCREENSHOT_B64 = 3 * 1024 * 1024  # API refuses bodies over 4 MiB
INPUT_JITTER_MS = 250  # below the 600 ms floor, above clock noise
# A focused control of one of these roles means the person may be writing: never read ahead there.
EDITABLE_ROLES = {"AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"}
DEFAULT_MIN_TEXT_CHARS = 80  # less AX text than this -> a screenshot may help


@dataclass(frozen=True)
class WindowState:
    app: str
    title: str = ""
    pid: int = 0
    window_id: Optional[int] = None

    @property
    def key(self) -> Tuple[str, str]:
        return (self.app, self.title)


@dataclass(frozen=True)
class NoteSource:
    """Binding of a readable desktop notice. Never keep its mail body or image."""
    window: WindowState
    seq: int
    session_id: str
    idle_ms: int
    workflow_hint: str
    routine_hint: str


def reminder_date(result: dict) -> Optional[str]:
    """Accept only the existing Reminder action with one canonical date, never a draft."""
    if (not is_offer(result) or result.get("workflow_id") != "invoice-follow-up"
            or result.get("action_type") != "schedule_followup" or result.get("requires_send_confirmation")
            or result.get("kind") not in ("offer", "question")):
        return None
    fields = result.get("ghost_fields")
    if not isinstance(fields, list) or len(fields) != 1 or not isinstance(fields[0], dict):
        return None
    value = fields[0].get("value")
    if fields[0].get("field_id") != "followup-date" or not isinstance(value, str):
        return None
    try:
        return value if date.fromisoformat(value).isoformat() == value else None
    except ValueError:
        return None


@dataclass(frozen=True)
class Verdict:
    fire: bool
    reason: str


# ---------------------------------------------------------------- allow-list


def parse_apps(text: Optional[str]) -> List[str]:
    return [a.strip() for a in (text or "").split(",") if a.strip()]


class AllowList:
    """Case-insensitive exact app-name match. Empty list allows nothing."""

    def __init__(self, apps: Iterable[str]):
        self.apps = {a.strip().lower() for a in apps if a and a.strip()}

    def allows(self, app: Optional[str]) -> bool:
        return bool(app) and app.strip().lower() in self.apps

    def __bool__(self) -> bool:
        return bool(self.apps)


# ---------------------------------------------------------------- case id


def compile_case_regex(pattern: Optional[str]) -> "re.Pattern[str]":
    return re.compile(pattern or DEFAULT_CASE_REGEX)


def extract_case_id(title: str, regex: "re.Pattern[str]") -> str:
    """First match in the window title (group 1 if the regex has a group), else ''."""
    m = regex.search(title or "")
    if not m:
        return ""
    return (m.group(1) if m.groups() else m.group(0)) or ""


def case_id_from_text(text: str, regex: "re.Pattern[str]") -> str:
    """The case the window text is about: the id seen most often; a tie means we cannot tell ('')."""
    counts: Dict[str, int] = {}
    for m in regex.finditer(text or ""):
        cid = (m.group(1) if m.groups() else m.group(0)) or ""
        if cid:
            counts[cid] = counts.get(cid, 0) + 1
    if not counts:
        return ""
    ranked = sorted(counts.items(), key=lambda kv: -kv[1])
    if len(ranked) > 1 and ranked[0][1] == ranked[1][1]:
        return ""
    return ranked[0][0]


def pick_case_id(title: str, focus: Optional[Tuple[str, str]], text: str, regex: "re.Pattern[str]") -> str:
    """Window title first, then the focused control's title (the row or button just clicked), then the text."""
    return (
        extract_case_id(title, regex)
        or extract_case_id((focus or ("", ""))[1], regex)
        or case_id_from_text(text, regex)
    )


# ---------------------------------------------------------------- routine hints

def parse_hints(text: Optional[str]) -> Dict[str, str]:
    """--hint "invoice-follow-up" (all apps) or "TextEdit=invoice-follow-up,Numbers=log-new-orders"."""
    hints: Dict[str, str] = {}
    for part in (text or "").split(","):
        part = part.strip()
        if not part:
            continue
        app, sep, hint = part.rpartition("=")
        hint = hint.strip()
        if hint:
            hints[app.strip().lower() if sep else ""] = hint
    return hints


def hint_for(hints: Dict[str, str], app: str) -> str:
    return hints.get((app or "").strip().lower(), hints.get("", ""))


def fallback_case_id(window: WindowState) -> str:
    """The API rejects an empty case_id, so name the window state without leaking its text."""
    digest = hashlib.sha1(f"{window.app}\n{window.title}".encode("utf-8")).hexdigest()[:8]
    return f"desktop-{digest}"


# ---------------------------------------------------------------- moment detection


class MomentDetector:
    """Decides when the user has paused in one window after doing something there.

    Fires once per window state (app + title) when all hold:
      app allowed · user did something in this window · idle >= pause ·
      window stable >= pause · case not waved off · global cooldown passed.
    Never fires while idle < floor (typing / moving the mouse).

    Re-fire: after a notice, if the user does something in the same window and pauses
    again, `changed()` is asked once for that pause (the caller compares a fingerprint
    of the window's text + focused control). Changed -> a fresh moment; else already_fired.
    """

    def __init__(
        self,
        pause_ms: int = DEFAULT_PAUSE_MS,
        floor_ms: int = FLOOR_MS,
        cooldown_ms: int = DEFAULT_COOLDOWN_MS,
        switch_slack_ms: int = SWITCH_SLACK_MS,
    ):
        self.floor_ms = max(FLOOR_MS, int(floor_ms))
        self.pause_ms = max(self.floor_ms, int(pause_ms))
        self.cooldown_ms = max(0, int(cooldown_ms))
        self.switch_slack_ms = max(0, int(switch_slack_ms))
        self.key: Optional[Tuple[str, str]] = None
        self.key_since_ms = 0
        self.active_seen = False
        self.fired = False
        self.seen_input_ms = 0  # last input already accounted for (at the notice or the last check)
        self.last_fire_ms: Optional[int] = None

    def update(
        self,
        now_ms: int,
        window: Optional[WindowState],
        idle_ms: int,
        allowed: bool,
        case_id: str = "",
        waved_off: Iterable[str] = (),
        changed: Optional[Callable[[], bool]] = None,
    ) -> Verdict:
        if window is None:
            self.key = None
            return Verdict(False, "no_window")
        if window.key != self.key:
            self.key = window.key
            self.key_since_ms = now_ms
            self.active_seen = False
            self.fired = False
        last_input_ms = now_ms - max(0, idle_ms)
        if last_input_ms >= self.key_since_ms - self.switch_slack_ms:
            self.active_seen = True
        if idle_ms < self.floor_ms:
            return Verdict(False, "user_active")
        if not allowed:
            return Verdict(False, "app_not_allowed")
        if self.fired:
            # now - idle jitters by a few ms between ticks; real new input moves it by far more
            acted = last_input_ms > self.seen_input_ms + INPUT_JITTER_MS
            if not (acted and changed is not None and idle_ms >= self.pause_ms):
                return Verdict(False, "already_fired")
            self.seen_input_ms = last_input_ms  # ask once per pause
            if not changed():
                return Verdict(False, "already_fired")
            self.fired = False  # the window shows something new: a fresh moment
        if not self.active_seen:
            return Verdict(False, "no_activity_in_window")
        if idle_ms < self.pause_ms:
            return Verdict(False, "waiting_for_pause")
        if now_ms - self.key_since_ms < self.pause_ms:
            return Verdict(False, "window_not_stable")
        if case_id and case_id in set(waved_off):
            self.fired, self.seen_input_ms = True, last_input_ms
            return Verdict(False, "case_waved_off")
        if self.last_fire_ms is not None and now_ms - self.last_fire_ms < self.cooldown_ms:
            return Verdict(False, "cooldown")
        self.fired, self.seen_input_ms = True, last_input_ms
        self.last_fire_ms = now_ms
        return Verdict(True, "pause")


# ---------------------------------------------------------------- NoticeEvent


def build_notice_event(
    session_id: str,
    window: WindowState,
    idle_ms: int,
    case_id: str,
    waved_off: Iterable[str] = (),
    screenshot: Optional[bytes] = None,
    visible_text: str = "",
    routine_hint: str = "",
) -> Dict[str, object]:
    """contracts/schemas.json#/$defs/NoticeEvent with surface 'desktop'.

    app + window_title + visible_text are what the brain scores a card's `where` block
    against (case_id_pattern and signals). workflow_hint stays 'unknown' (a desktop
    window does not name its desk); an explicit hint goes in routine_hint, which the
    brain matches against any card id.
    """
    event: Dict[str, object] = {
        "session_id": session_id,
        "surface": "desktop",
        "workflow_hint": "unknown",
        "case_id": case_id or fallback_case_id(window),
        "case_title": window.title or window.app,
        "app": window.app,
        "window_title": window.title,
        "idle_ms": max(0, int(idle_ms)),
        "user_typing": False,
        "waved_off_cases": sorted(set(waved_off)),
    }
    if routine_hint:
        event["routine_hint"] = routine_hint
    if visible_text:
        event["visible_text"] = visible_text
    if screenshot:
        encoded = base64.b64encode(screenshot).decode("ascii")
        if len(encoded) <= MAX_SCREENSHOT_B64:
            event["screenshot_b64"] = encoded
    return event


def describe_event(event: Dict[str, object]) -> str:
    """One-line JSON without the screenshot body, window text or title (for dry-run and logs)."""
    shown = {k: v for k, v in event.items() if k not in ("screenshot_b64", "window_title", "user_note")}
    for key in ("visible_text", "case_title"):  # window text and titles can be private: lengths only
        if key in event:
            shown[key] = preview(str(event[key]))
    if "screenshot_b64" in event:
        shown["screenshot_b64"] = f"<{len(str(event['screenshot_b64']))} chars>"
    return json.dumps(shown, ensure_ascii=False)


def describe_decision(case_id: str, result: Dict[str, object]) -> str:
    """Ids and lengths only: the pill can quote what the window shows."""
    decision = result.get("decision", "?")
    if result.get("reason_silent"):
        detail = str(result["reason_silent"])
    elif result.get("pill_text"):
        detail = f"pill <{len(str(result['pill_text']))} chars>"
    else:
        detail = ""
    routine = result.get("workflow_id")
    tail = f" routine={routine}" if routine and routine != "unknown" else ""
    return f"notice {case_id} -> {decision}" + (f" ({detail})" if detail else "") + tail


# ---------------------------------------------------------------- API target


def default_base_url(env: Dict[str, str]) -> str:
    port = int(env.get("API_PORT", "8000")) + int(env.get("PORT_OFFSET", "0"))
    return f"http://127.0.0.1:{port}"


def check_base_url(url: str, allow_remote: bool = False) -> str:
    """Return the cleaned URL or raise ValueError. Only loopback unless allow_remote."""
    parts = urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.hostname:
        raise ValueError(f"not an http(s) URL: {url!r}")
    if parts.hostname not in LOOPBACK_HOSTS and not allow_remote:
        raise ValueError(
            f"refusing to send screenshots to non-local host {parts.hostname!r} "
            "(use --allow-remote if you really mean it)"
        )
    return url.rstrip("/")


class HttpPoster:
    """POST /api/v1/notice. Stdlib only. `token`: the Mac app's launch token, sent to this machine only."""

    def __init__(self, base_url: str, timeout_s: float = 20.0, token: str = ""):
        self.headers = loopback.headers(base_url, token)
        self.url = base_url.rstrip("/") + "/api/v1/notice"
        self.cancel_url = base_url.rstrip("/") + "/api/v1/cancel"
        self.prepare_url = base_url.rstrip("/") + "/api/v1/prepare"
        self.timeout_s = timeout_s

    def cancel(self, proposal_id: str) -> None:
        """Retire only this proposal. A later notice can already be live in the same session."""
        req = urllib.request.Request(self.cancel_url, data=json.dumps({"proposal_id": proposal_id}).encode(),
                                     headers=self.headers)
        with loopback.open_url(req, min(2.0, self.timeout_s)):
            pass

    def prepare(self, event: Dict[str, object]) -> None:
        """Let the brain read ahead. The answer stays there; the notice after the pause collects it."""
        req = urllib.request.Request(self.prepare_url, data=json.dumps(event).encode(), headers=self.headers)
        with loopback.open_url(req, self.timeout_s):
            pass

    def __call__(self, event: Dict[str, object]) -> Dict[str, object]:
        data = json.dumps(event).encode("utf-8")
        req = urllib.request.Request(self.url, data=data, method="POST", headers=self.headers)
        with loopback.open_url(req, self.timeout_s) as resp:
            return json.loads(resp.read().decode("utf-8"))


# ---------------------------------------------------------------- steps


class StepSink:
    """Where step events go. A future sink will POST them to /api/v1/observe."""

    def emit(self, step: Dict[str, object]) -> None:
        raise NotImplementedError

    def close(self) -> None:
        pass


class CountingStepSink(StepSink):
    """Default sink: keeps only counts per kind and logs them on close."""

    def __init__(self, log: Callable[[str], None] = print):
        self.counts: Dict[str, int] = {}
        self.log = log

    def emit(self, step: Dict[str, object]) -> None:
        kind = str(step.get("kind"))
        self.counts[kind] = self.counts.get(kind, 0) + 1

    def summary(self) -> str:
        parts = " ".join(f"{k}={v}" for k, v in sorted(self.counts.items()))
        return "steps: " + (parts or "none")

    def close(self) -> None:
        self.log(self.summary())


OTHER_APP = "(other app)"


class StepRecorder:
    """In-memory list of app/window switches and focus changes (bounded).

    Apps outside the allow-list are recorded only as '(other app)', with no title.
    Focus = the focused control's role and title, never its value or typed text.
    """

    def __init__(self, sink: StepSink, wall_ms: Callable[[], int], maxlen: int = 500):
        self.sink = sink
        self.wall_ms = wall_ms
        self.steps: Deque[Dict[str, object]] = deque(maxlen=maxlen)
        self._app: Optional[str] = None
        self._title: Optional[str] = None
        self._focus: Optional[Tuple[str, str]] = None

    def _emit(self, step: Dict[str, object]) -> None:
        step = {"ts_ms": self.wall_ms(), **step}
        self.steps.append(step)
        self.sink.emit(step)

    def observe(
        self,
        window: Optional[WindowState],
        allowed: bool,
        focus: Optional[Tuple[str, str]] = None,
    ) -> None:
        if window is None:
            return
        app = window.app if allowed else OTHER_APP
        title = window.title if allowed else ""
        if app != self._app:
            self._app, self._title, self._focus = app, title, None
            self._emit({"kind": "app_switch", "app": app, "window_title": title})
        elif title != self._title:
            self._title, self._focus = title, None
            self._emit({"kind": "window_switch", "app": app, "window_title": title})
        if allowed and focus and focus != self._focus:
            self._focus = focus
            role, control = focus
            self._emit(
                {"kind": "focus", "app": app, "window_title": title, "role": role, "control_title": control}
            )


# ---------------------------------------------------------------- the loop


@dataclass
class WatchConfig:
    apps: List[str]
    pause_ms: int = DEFAULT_PAUSE_MS
    floor_ms: int = FLOOR_MS
    cooldown_ms: int = DEFAULT_COOLDOWN_MS
    interval_ms: int = DEFAULT_INTERVAL_MS
    case_regex: str = DEFAULT_CASE_REGEX
    dry_run: bool = False
    session_id: str = "pip-watch"
    waved_off: Set[str] = field(default_factory=set)
    verbose: bool = False
    min_text_chars: int = DEFAULT_MIN_TEXT_CHARS
    no_screenshots: bool = False
    text_bounds: TextBounds = field(default_factory=TextBounds)
    hints: Dict[str, str] = field(default_factory=dict)  # app (lowercase, "" = any) -> routine id


class Watcher:
    """One tick = read front app (+ title/focus if allowed) and idle, then maybe notice.

    System access is injected:
      clock_ms()            monotonic ms
      wall_ms()             epoch ms (for step timestamps)
      reader.front_app()    -> (app, pid) or None
      reader.window(pid)    -> (title, window_id)
      reader.focused(pid)   -> (role, title) or None
      reader.window_text(pid, bounds) -> TextResult   (optional; AX text of the window)
      idle_ms()             -> int ms since last keyboard/mouse input
      screenshot(window_id) -> bytes or None
      poster(event)         -> decision dict
      reader.key_idle_ms()  -> ms since the last key press (optional; typing parks an offer)
      board                 -> offers.OfferBoard: current + parked offers for the feed (optional)
      notifier(result)      -> shows an offer on screen (optional)
      outcome(session, case, proposal, mode) -> HTTP status of the forwarded accept/dismiss, None if unreachable (optional)
    """

    def __init__(
        self,
        config: WatchConfig,
        reader,
        idle_ms: Callable[[], int],
        clock_ms: Callable[[], int],
        wall_ms: Callable[[], int],
        screenshot: Optional[Callable[[Optional[int]], Optional[bytes]]] = None,
        poster: Optional[Callable[[Dict[str, object]], Dict[str, object]]] = None,
        sink: Optional[StepSink] = None,
        log: Callable[[str], None] = print,
        async_post: bool = True,
        board=None,
        notifier: Optional[Callable[[Dict[str, object]], object]] = None,
        outcome: Optional[Callable[[str, str, str, str], object]] = None,
        prepare: Optional[Callable[[Dict[str, object]], object]] = None,
    ):
        self.prepare = None if config.dry_run else prepare
        self._ahead_at: Optional[Tuple[Tuple[str, str], int]] = None  # window and input already read ahead
        self._ahead_text: Optional[Tuple[Tuple[str, str], str]] = None
        self._ahead_busy = threading.Lock()
        self.config = config
        self.reader = reader
        self.idle_ms = idle_ms
        self.clock_ms = clock_ms
        self.allow = AllowList(config.apps)
        self.regex = compile_case_regex(config.case_regex)
        self.detector = MomentDetector(config.pause_ms, config.floor_ms, config.cooldown_ms)
        self.screenshot = None if (config.dry_run or config.no_screenshots) else screenshot
        self.read_text = getattr(reader, "window_text", None)
        self.poster = None if config.dry_run else poster
        self.sink = sink or CountingStepSink(log)
        self.steps = StepRecorder(self.sink, wall_ms)
        self.log = log
        self.async_post = async_post
        self.waved_off: Set[str] = set(config.waved_off)
        # Keep counters and bounded timing samples only. A single notice may
        # contain both window text and a multi-megabyte image.
        self.notice_count = 0
        self.tick_count = 0
        self.tick_costs_ms: Deque[float] = deque(maxlen=2000)
        self.shot_costs: Deque[Tuple[float, int]] = deque(maxlen=500)
        self.text_costs: Deque[Tuple[float, int]] = deque(maxlen=500)
        self._fp_at_notice: Optional[str] = None
        self._content: Optional[TextResult] = None  # read during this tick, reused by _notice
        self._posting = threading.Lock()
        self._reader_lock = threading.RLock()  # ticks and feed approvals share the Mac reader
        self._last_reason: Optional[str] = None
        self._warned_no_shot = False
        self.board = board
        self.notifier = notifier
        self.outcome = outcome
        self.read_keys = getattr(reader, "key_idle_ms", None)
        self._seq = 0
        self._latest: "OrderedDict[Tuple[str, str], int]" = OrderedDict()  # window -> newest notice seq
        self._checked: Optional[Tuple[str, str]] = None  # window whose parked offer was re-checked
        self._offer_input_ms: Optional[int] = None  # last input already compared against the current offer

    def wave_off(self, case_id: str) -> None:
        if case_id:
            self.waved_off = self.waved_off | {case_id}  # copy: the feed thread may call this

    def read_window(self) -> Tuple[Optional[WindowState], bool]:
        front = self.reader.front_app()
        if not front:
            return None, False
        app, pid = front
        if not self.allow.allows(app):
            return WindowState(app=app, pid=pid), False  # never read titles of other apps
        title, window_id = self.reader.window(pid)
        return WindowState(app=app, title=title or "", pid=pid, window_id=window_id), True

    def tick(self) -> Optional[Dict[str, object]]:
        start = time.perf_counter()
        with self._reader_lock:
            try:
                return self._tick()
            finally:
                self._content = None
                self.tick_count += 1
                self.tick_costs_ms.append((time.perf_counter() - start) * 1000)

    def _read_content(self, window: WindowState) -> TextResult:
        if self._content is None:
            if self.read_text is None:
                self._content = TextResult(stopped="no_reader")
            else:
                t0 = time.perf_counter()
                try:
                    self._content = self.read_text(window.pid, self.config.text_bounds)
                except Exception:  # AX can fail in odd apps; text is optional
                    self._content = TextResult(stopped="error")
                self.text_costs.append(((time.perf_counter() - t0) * 1000, len(self._content.text)))
        return self._content

    def _tick(self) -> Optional[Dict[str, object]]:
        self._content = None
        window, allowed = self.read_window()
        idle = int(self.idle_ms())
        focus = self.reader.focused(window.pid) if (window and allowed) else None
        self.steps.observe(window, allowed, focus)
        now = self.clock_ms()
        self._guard_offer(window if allowed else None, now - max(0, idle), idle, focus)
        case_id = ""
        if window and allowed:
            case_id = extract_case_id(window.title, self.regex) or fallback_case_id(window)

        def changed() -> bool:
            # Mail can finish loading after the first settled-input check. Retire the
            # previous offer even when the cooldown suppresses the next notice.
            return fingerprint(self._check_current(window).text, focus) != self._fp_at_notice

        verdict = self.detector.update(
            now, window, idle, allowed, case_id, self.waved_off, changed if window else None
        )
        if self.config.verbose and verdict.reason != self._last_reason:
            self.log(f"[watch] {verdict.reason} app={window.app if window else '-'} idle={idle}ms")
        self._last_reason = verdict.reason
        if not verdict.fire or window is None:
            if verdict.reason == "waiting_for_pause" and self.prepare is not None and not self._writing(now, focus):
                self._read_ahead(window, idle, now - max(0, idle), case_id, focus)
            return None
        return self._notice(window, idle, case_id, focus)

    def _writing(self, now: int, focus: Optional[Tuple[str, str]]) -> bool:
        """The person may be drafting: the cursor is in a text control, or a key was pressed since this window
        came to the front (Mail's message body is a web area, so its role alone does not say "editable")."""
        if focus and focus[0] in EDITABLE_ROLES:
            return True
        if self.read_keys is None:
            return False
        try:
            return int(self.read_keys()) < now - self.detector.key_since_ms
        except Exception:
            return False

    def _read_ahead(self, window: WindowState, idle: int, last_input_ms: int, case_id: str,
                    focus: Optional[Tuple[str, str]]) -> None:
        """The hands just came to rest and the person is still reading: ask the brain now, so its answer is
        there when the pause ends. Once per rest and once per text. It can never show anything by itself."""
        at = self._ahead_at
        if at and at[0] == window.key and last_input_ms <= at[1] + INPUT_JITTER_MS:
            return
        self._ahead_at = (window.key, last_input_ms)
        content = self._read_content(window)
        text = (window.key, content_fingerprint(content.text))
        if content.stopped or not content.text.strip() or text == self._ahead_text:
            return
        case_id = pick_case_id(window.title, focus, content.text, self.regex) or case_id
        if case_id in self.waved_off or not self._ahead_busy.acquire(blocking=False):
            return
        self._ahead_text = text
        event = build_notice_event(self.config.session_id, window, idle, case_id, self.waved_off, None, content.text,
                                   hint_for(self.config.hints, window.app))

        def send() -> None:
            try:
                self.prepare(event)
            except Exception as exc:  # the notice simply asks again
                self.log(f"[watch] read-ahead failed: {type(exc).__name__}")
            finally:
                self._ahead_busy.release()

        if self.async_post:
            threading.Thread(target=send, daemon=True).start()
        else:
            send()

    # ------------------------------------------------------------ offers
    def _check_current(self, window: WindowState) -> TextResult:
        content = self._read_content(window)
        if self.board is not None:
            off = self.board.find(window.key)
            if (off and off["offer_id"] == self.board.current_id
                    and content_fingerprint(content.text) != off["content_fp"]):
                self.board.invalidate(off["offer_id"], "content_changed")
        return content

    def _typing(self, key: Optional[Tuple[str, str]]) -> bool:
        """A key press in the last FLOOR_MS (which key is never read). Needs reader.key_idle_ms."""
        if key is None or self.read_keys is None:
            return False
        try:
            return int(self.read_keys()) < self.detector.floor_ms
        except Exception:
            return False

    def _guard_offer(self, window: Optional[WindowState], last_input_ms: int, idle: int,
                     focus: Optional[Tuple[str, str]]) -> None:
        """Every tick. Park the current offer when its window is left or typed in; when the user is
        back in a window with a parked offer (and not typing), check the content once: unchanged ->
        current again (no new model call); changed -> the offer ends.

        Check once when input settles. The detector also checks the offer when it reads
        again at the pause threshold, even if a new notice is still on cooldown."""
        key = window.key if window is not None else None
        typing = self._typing(key)
        if self.board is None:
            return
        self.board.expire()
        self.board.park_unless(key, typing)
        if typing or key != self._checked:
            self._checked = None
        if window is None:
            return
        current = self.board.current_id
        off = self.board.find(key)
        if off and "pending_until" in off:
            # Even a transient switch during inference retires this generation.
            if not self._matches_source(off, window, self._read_content(window), focus):
                self.board.invalidate(off["offer_id"], "content_changed")
            return
        if typing:
            return
        if current is not None:  # park_unless kept it: its window is in front
            seen = self._offer_input_ms
            if idle < self.detector.floor_ms or (seen is not None and last_input_ms <= seen + INPUT_JITTER_MS):
                return
            self._offer_input_ms = last_input_ms
            if off and off["offer_id"] == current and not self._matches_source(
                    off, window, self._read_content(window), focus):
                self.board.invalidate(current, "content_changed")
            return
        if self._checked == key or off is None:
            return
        self._checked = key
        self._offer_input_ms = last_input_ms
        if self._matches_source(off, window, self._read_content(window), focus):
            self.board.unpark(str(off["offer_id"]))
        else:
            self.board.invalidate(str(off["offer_id"]), "content_changed")

    def _on_result(self, event: Dict[str, object], result: Dict[str, object], seq: int, content_fp: str,
                   source: Optional[NoteSource] = None) -> None:
        if result.get("decision") not in ("offer", "ask_mid_run") or not result.get("pill_text"):
            return  # held back / silent: nothing on screen
        key = (str(event.get("app") or ""), str(event.get("window_title") or ""))
        if self._latest.get(key) != seq or self._seq != seq or result.get("case_id") != event["case_id"]:
            self.log(f"[watch] answer for {event['case_id']} dropped: stale notice or different case")
            return
        if self.board is not None:
            # Published parked: the next tick re-reads the window once and shows the offer only if
            # its window is in front with the same content as at the notice.
            if result.get("action_type") != "schedule_followup":
                source = None
            elif not source or not reminder_date(result) or not result.get("proposal_id"):
                self.board.cancel_proposal(result.get("proposal_id"))
                return
            if not self.board.publish(result, key[0], key[1], content_fp, front=False,
                                      source=source, verify=self.review_reminder if source else None):
                return
            self._checked = None
        if self.notifier is not None:  # once per offer; un-parking never notifies again
            try:
                self.notifier(result)
            except Exception as exc:  # a notification must never stop the loop
                self.log(f"[notify] failed: {type(exc).__name__}")

    def _matches_source(self, off: dict, window: WindowState, content: TextResult,
                        focus: Optional[Tuple[str, str]]) -> bool:
        if content_fingerprint(content.text) != off["content_fp"]:
            return False
        source = off["source"]
        if not source:
            return True  # other offers retain the original text-only binding
        case = pick_case_id(window.title, focus, content.text, self.regex) or fallback_case_id(window)
        return (source.seq == self._seq and source.session_id == self.config.session_id
                and window == source.window and not content.stopped and bool(content.text.strip())
                and case == off["case_id"] and case not in self.waved_off)

    def verify_source(self, off: dict) -> bool:
        """A correction needs an unchanged source, even if the old date needs fixing."""
        return self._inspect_source(off, approving=False).matches

    def review_reminder(self, off: dict) -> SourceReview:
        return self._inspect_source(off, approving=True)

    def _inspect_source(self, off: dict, *, approving: bool) -> SourceReview:
        """Use one live read for identity and meaning. Never retain the new text."""
        with self._reader_lock:
            try:
                source = off["source"]
                window, allowed = self.read_window()
                if (not allowed or window != source.window or source.seq != self._seq
                        or source.session_id != self.config.session_id or off["case_id"] in self.waved_off):
                    return SourceReview(False)
                content = self.read_text(window.pid, self.config.text_bounds)
                if content.stopped or not content.text.strip() or content.skipped_secure:
                    return SourceReview(False)
                focus = self.reader.focused(window.pid)
                matches = self._matches_source(off, window, content, focus)
                warning = None
                if approving:
                    from backend.recall.checks import reminder_conflict
                    from backend.recall.engine import default_today

                    due = reminder_date(off["proposal"])
                    if not due:
                        return SourceReview(False)
                    warning = reminder_conflict(off["case_id"], content.text, due, default_today(), changed=not matches,
                                                model_read=off["proposal"].get("model_read") is True)
                if self.read_window() != (window, True):
                    return SourceReview(False)
                return SourceReview(matches and not warning, warning)
            except Exception:
                return SourceReview(False)

    def on_feed_note(self, oid: str, revision: int, note: str) -> Tuple[int, dict]:
        off = self.board.reserve_note(oid, revision)
        if not off:
            return 409, {"error": "stale", "revision": self.board.revision}
        if not self.verify_source(off) or not self.board.pending(off):
            self.board.invalidate(oid, "source_changed")
            return 409, {"error": "stale", "revision": self.board.revision}
        try:
            threading.Thread(target=self._post_note, args=(off, note), daemon=True).start()
        except RuntimeError:
            self.board.invalidate(oid, "worker_unavailable")
            return 503, {"error": "unavailable", "revision": self.board.revision}
        return 202, {"mode": "pending", "offer_id": oid, "revision": revision}

    def _post_note(self, off: dict, note: str) -> None:
        source = off["source"]
        original = off["proposal"]["proposal_id"]
        event = dict(session_id=source.session_id, surface="desktop", app=source.window.app,
                     workflow_hint=source.workflow_hint, case_id=off["case_id"], idle_ms=source.idle_ms,
                     user_typing=False, user_note=note, in_reply_to=original)
        if source.routine_hint:
            event["routine_hint"] = source.routine_hint
        pid = None
        published = False
        try:
            if not self.board.pending(off):
                return
            result = self.poster(event)
            pid = result.get("proposal_id")
            if (not isinstance(pid, str) or not pid.strip() or pid == original or result.get("case_id") != off["case_id"]
                    or not self.board.pending(off)):
                return
            day = reminder_date(result)
            if not day:
                return
            # Recall quotes the note in why. For a question it also copies the old pill and date.
            if result["kind"] == "question":
                question = "Which day should I use for the follow-up?"
                result = dict(result, why=question, pill_text=question, what="", ghost_fields=[])
            else:
                result = dict(result, why=f"You changed the follow-up date to {day}.")
            with self._reader_lock:
                if self.verify_source(off):
                    published = self.board.replace_pending(off, result)
        except Exception as exc:
            self.log(f"[watch] correction failed: {type(exc).__name__}")
        finally:
            if not published:
                self.board.invalidate(off["offer_id"], "correction_ended")
                if isinstance(pid, str) and pid and pid != original:
                    self.board.cancel_proposal(pid)

    def on_feed_action(self, status: int, body: Dict[str, object]) -> Tuple[int, Dict[str, object]]:
        """Called by the feed (its own thread) after the board took a valid accept/dismiss.
        Forwards it to the API and returns the API's verdict for the feed caller (outcome_verdict).
        Records only; never executes. A refused answer changes nothing here."""
        case_id, mode = str(body.get("case_id") or ""), str(body.get("mode") or "")
        if body.get("stopped"):
            # The runner can already have replaced this id with an in-flight marker.
            # Stop is local and immediate. The worker retires any later returned id.
            self.wave_off(case_id)
            threading.Thread(target=self.board.cancel_proposal, args=(body["proposal_id"],), daemon=True).start()
            return 200, dict(body, forwarded=False, api_status=None)
        api_status: Optional[int] = None
        if self.outcome is not None:
            try:
                got = self.outcome(self.config.session_id, case_id, str(body.get("proposal_id") or ""), mode)
                if isinstance(got, tuple) and len(got) == 2:
                    got, follow = got
                    if (got == 200 and self.board is not None and isinstance(follow, dict)
                            and self.board.follow_up(body, follow)):
                        self._checked = None
                api_status = got if type(got) is int else None
            except Exception as exc:
                self.log(f"[feed] outcome not forwarded: {type(exc).__name__}")
        revision = self.board.revision if self.board is not None else 0
        verdict = outcome_verdict(api_status, body, revision)
        if mode == "accepted" and body.get("corrected") and not verdict[1].get("forwarded") and verdict[0] == 200:
            return 502, {"error": "unconfirmed", "revision": revision}
        if verdict[0] == 200 and mode == "dismissed":
            self.wave_off(case_id)  # same as a wave-off on the web desk: Pip leaves this case alone
        return verdict

    def _notice(
        self, window: WindowState, idle: int, case_id: str, focus: Optional[Tuple[str, str]] = None
    ) -> Optional[Dict[str, object]]:
        content = self._read_content(window)
        text = content.text
        self._fp_at_notice = fingerprint(text, focus)
        better = pick_case_id(window.title, focus, text, self.regex)
        if better:
            case_id = better
            if case_id in self.waved_off:
                if self.config.verbose:
                    self.log(f"[watch] case_waved_off {case_id}")
                return None
        content_fp = content_fingerprint(text)
        if self.board is not None:
            off = self.board.find(window.key)
            if off is not None and self._matches_source(off, window, content, focus):
                self.board.unpark(str(off["offer_id"]))  # same window, same content: no new model call
                self._checked = window.key
                if self.config.verbose:
                    self.log(f"[watch] offer for {off['case_id']} still valid; no new notice")
                return None
            if off is not None:
                self.board.invalidate(str(off["offer_id"]), "content_changed")
        self._seq += 1
        seq = self._seq
        self._latest[window.key] = seq
        self._latest.move_to_end(window.key)
        while len(self._latest) > 64:
            self._latest.popitem(last=False)
        shot = None
        # A screenshot would include the secure controls the tree walk skipped.
        if not content.skipped_secure and want_screenshot(
            text, self.config.min_text_chars, self.screenshot is not None,
            self.config.no_screenshots, self.config.dry_run,
        ):
            t0 = time.perf_counter()
            shot = self.screenshot(window.window_id)
            if shot:
                self.shot_costs.append(((time.perf_counter() - t0) * 1000, len(shot)))
            elif not self._warned_no_shot:
                self._warned_no_shot = True
                self.log("[watch] no screenshot (Screen Recording not granted or capture failed); sending without one")
        if self.config.verbose:
            self.log(
                f"[watch] ax text {preview(text)} nodes={content.nodes} {content.elapsed_ms:.0f} ms"
                f" stop={content.stopped or 'complete'}; screenshot={'yes' if shot else 'no'}"
            )
        event = build_notice_event(
            self.config.session_id, window, idle, case_id, self.waved_off, shot, text,
            hint_for(self.config.hints, window.app),
        )
        self.notice_count += 1
        if self.poster is None:
            self.log("[dry-run] " + describe_event(event))
            return event
        source = None
        if text.strip() and not content.stopped:
            source = NoteSource(window, seq, event["session_id"], event["idle_ms"],
                                event["workflow_hint"], event.get("routine_hint", ""))
        args = (event, seq, content_fp, source)
        if self.async_post:
            if not self._posting.acquire(blocking=False):
                self.log("[watch] previous notice still in flight; skipped")
                return event
            self._retire_offers()
            threading.Thread(target=self._post, args=(*args, True), daemon=True).start()
        else:
            self._retire_offers()
            self._post(*args, False)
        return event

    def _retire_offers(self) -> None:
        """Just before a notice goes out. The API keeps one live proposal per session and replaces
        it on every notice (even a silent answer), so feedback on any offer shown so far would be
        refused there (409). End them now: the feed answers 409 stale instead of a false 200."""
        if self.board is not None and self.board.retire_all("superseded") and self.config.verbose:
            self.log("[watch] earlier offers ended: a newer notice replaces them at the API")

    def _post(self, event: Dict[str, object], seq: int, content_fp: str,
              source: Optional[NoteSource], release: bool) -> None:
        try:
            try:
                result = self.poster(event)
            except Exception as exc:  # network, HTTP 4xx/5xx, bad JSON: never kill the loop
                self.log(f"notice {event['case_id']} -> post failed: {type(exc).__name__}")
                return
            self.log(describe_decision(str(event["case_id"]), result))
            if isinstance(result, dict):
                self._on_result(event, result, seq, content_fp, source)
        finally:
            if release:
                self._posting.release()

    def run(self, duration_s: Optional[float] = None, sleep: Callable[[float], None] = time.sleep) -> None:
        end = None if duration_s is None else time.monotonic() + duration_s
        interval = max(50, self.config.interval_ms) / 1000.0
        try:
            while end is None or time.monotonic() < end:
                self.tick()
                sleep(interval)
        except KeyboardInterrupt:
            pass
        finally:
            if self.board is not None:
                self.board.close("quit")  # a stopped watcher leaves no offer behind
            self.log(self.stats())
            self.sink.close()

    def stats(self) -> str:
        costs = sorted(self.tick_costs_ms)
        if not costs:
            return "ticks: 0"
        avg = sum(costs) / len(costs)
        p95 = costs[min(len(costs) - 1, int(len(costs) * 0.95))]
        line = f"ticks: {self.tick_count} avg {avg:.1f} ms, p95 {p95:.1f} ms, max {costs[-1]:.1f} ms; notices: {self.notice_count}"
        if self.shot_costs:
            ms = sum(c for c, _ in self.shot_costs) / len(self.shot_costs)
            size = sum(b for _, b in self.shot_costs) // len(self.shot_costs)
            line += f"; screenshot avg {ms:.0f} ms, {size} bytes"
        if self.text_costs:
            ms = sum(c for c, _ in self.text_costs) / len(self.text_costs)
            chars = sum(n for _, n in self.text_costs) // len(self.text_costs)
            line += f"; ax text samples {len(self.text_costs)} avg {ms:.0f} ms, {chars} chars"
        return line
