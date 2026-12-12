"""Small, in-process cache for an already scoped task. Never initiates capture.

The producer must classify scope and sensitivity before handing over content.
The text check is defense in depth and cannot inspect pixels. Only a trusted
producer may pass an already filtered crop. The diary never supplies one.
"""
from __future__ import annotations

from collections import OrderedDict
from dataclasses import dataclass, field
import math
import threading
import time
from typing import Callable, Optional
import weakref

from .privacy import has_secret

ORDINARY = 30
SELECTED = 15 * 60
MAX_MARKS = 256
_LIMITS = {"text": 2000, "window": 256, "app": 128, "digest": 64}


@dataclass(repr=False)
class _Entry:
    info: dict
    fragment: bytes
    captured: float
    expires: float
    ticket: object = field(default_factory=object)


class RecentContext:
    """One current observation per session and case. Times use the host monotonic clock."""

    def __init__(self, *, capacity: int = 64, clock: Callable[[], float] = time.monotonic):
        if not 1 <= capacity <= 64:
            raise ValueError("capacity must be 1..64")
        self.clock = clock
        self._capacity = capacity
        self._items: OrderedDict[tuple[str, str], _Entry] = OrderedDict()
        # A screen can be gone while an older copy is still in flight. Track
        # order for one ordinary lifetime without keeping case/window strings.
        self._seen: dict[int, tuple[float, Optional[int]]] = {}
        self._lock = threading.RLock()
        self._timer: Optional[threading.Timer] = None
        self._wake = math.inf
        self._after = -math.inf

    def expire(self) -> None:
        """Check on every access too, even if the operating system delayed a timer."""
        with self._lock:
            now = self.clock()
            for key, entry in list(self._items.items()):
                if entry.expires <= now:
                    del self._items[key]
            for identity, (captured, _) in list(self._seen.items()):
                if captured + ORDINARY <= now:
                    del self._seen[identity]
            self._schedule()

    def _schedule(self) -> None:
        if self.clock is not time.monotonic:  # Tests advance the injected clock explicitly.
            return
        deadline = min((entry.expires for entry in self._items.values()), default=math.inf)
        deadline = min(deadline, min((t + ORDINARY for t, _ in self._seen.values()), default=math.inf))
        if self._timer and self._wake <= deadline and deadline < math.inf:
            return
        if self._timer:
            self._timer.cancel()
            self._timer = None
        if deadline == math.inf:
            return
        owner = weakref.ref(self)

        def wake():
            cache = owner()
            if cache is not None:
                with cache._lock:
                    if cache._timer is threading.current_thread():
                        cache._timer = None
                        cache.expire()

        self._wake = deadline
        self._timer = threading.Timer(max(0.0, deadline - self.clock()), wake)
        self._timer.daemon = True
        self._timer.start()

    def suspend(self, reason: str) -> None:
        """Host calls on pause, lock or revocation before stopping its producers."""
        with self._lock:
            self._after = math.inf
            self._items.clear()
            self._seen.clear()
            self._schedule()

    def resume(self) -> None:
        """Only after the host has verified access again. Reject old in-flight captures."""
        with self._lock:
            if self._after == math.inf:
                self._after = self.clock()

    def put(self, session: str, case: str, info: dict, *, allowed: bool, complete: bool,
            relevant: bool, captured: float, fragment: bytes = b"") -> Optional[object]:
        """Return a content-free ticket. Replays never move the original deadline."""
        with self._lock:
            self.expire()
            key = (session, case)
            if not all(isinstance(s, str) and s.strip() and len(s) <= 512 for s in key):
                return None
            now = self.clock()
            if not math.isfinite(captured) or not 0 <= now - captured < ORDINARY:
                return None
            identity = hash(key)
            stamp = info.get("ts_ms") if type(info.get("ts_ms")) is int else None
            prior = self._seen.get(identity)
            if prior is None and captured <= self._after:
                return None
            # Compare original milliseconds when available. Translating wall time
            # to the monotonic clock again on delivery can introduce small jitter.
            previous, original = prior or (-math.inf, None)
            incoming, latest = (stamp, original) if stamp is not None and original is not None else (captured, previous)
            if incoming < latest:
                return None
            if incoming > latest:
                if prior is None and len(self._seen) >= MAX_MARKS:
                    oldest = min(self._seen, key=lambda k: self._seen[k][0])
                    # Fail closed for out-of-order unknown keys after eviction.
                    self._after = max(self._after, self._seen.pop(oldest)[0])
                self._seen[identity] = (captured, stamp)
                self._schedule()
            values = {k: info[k] for k in _LIMITS if k in info}
            if (allowed is not True or complete is not True or relevant is not True
                    or not isinstance(fragment, bytes) or len(fragment) > 32768
                    or any(has_secret(s) for s in key)
                    or any(not isinstance(v, str) or has_secret(v) for v in values.values())
                    or not (values.get("text", "").strip() or fragment)):
                self._items.pop(key, None)
                return None
            if incoming == latest:
                return None
            current = self._items.get(key)
            values = {k: v[:_LIMITS[k]] for k, v in values.items()}
            if current and current.fragment == fragment and all(
                    values.get(k) == current.info.get(k) for k in _LIMITS):
                return None
            if stamp is not None:
                values["ts_ms"] = stamp
            entry = _Entry(values, fragment, captured, captured + ORDINARY)
            self._items[key] = entry
            self._items.move_to_end(key)
            if len(self._items) > self._capacity:
                self._items.popitem(last=False)
            self._schedule()
            return entry.ticket

    def retain(self, session: str, case: str, ticket: object, reason: str) -> bool:
        with self._lock:
            self.expire()
            entry = self._items.get((session, case))
            if (not entry or ticket is not entry.ticket
                    or reason not in ("selection", "verified_change")):
                return False
            entry.expires = entry.captured + SELECTED
            return True

    def get(self, session: str, case: str) -> Optional[dict]:
        with self._lock:
            self.expire()
            entry = self._items.get((session, case))
            return dict(entry.info) if entry else None

    def fragment(self, session: str, case: str, ticket: object) -> Optional[bytes]:
        with self._lock:
            self.expire()
            entry = self._items.get((session, case))
            return entry.fragment if entry and ticket is entry.ticket else None
