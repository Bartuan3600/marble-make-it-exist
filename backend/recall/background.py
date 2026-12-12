"""One local owner for bounded read-only experiments, separate from the live path.

Use stable evidence IDs and canonical outcome codes (for dates, ISO strings).
Analyzers are trusted local functions. This is not a sandbox. They get just
an opaque ID and a cancellation check. No tools, approvals or execution API.
"""
from __future__ import annotations

from concurrent.futures import Future, ThreadPoolExecutor
import math
import threading
import time
from typing import Callable, Optional

Analyzer = Callable[[int, Callable[[], bool]], Optional[str]]


class Background:
    """One instance per session. A new task or revision invalidates every old handle."""

    def __init__(self, *, workers: int = 1, capacity: int = 8,
                 clock: Callable[[], float] = time.monotonic):
        if workers not in (1, 2) or not 1 <= capacity <= 32:
            raise ValueError("use 1 or 2 workers and 1..32 pending jobs")
        self._pool = ThreadPoolExecutor(max_workers=workers, thread_name_prefix="study")
        self._lock = threading.RLock()
        self._clock = clock
        self._capacity = capacity
        self._revision = -1
        self._expires = 0.0
        self._active: Optional[object] = None
        self._stop = threading.Event()
        self._jobs: dict[Future, tuple[object, int]] = {}
        self._seen: set[tuple[int, str]] = set()
        self._choices: dict[int, set[str]] = {}
        self._duplicates = self._dropped = 0
        self._closed = False

    def begin(self, task: str, revision: int, *, allowed: bool, expires: float) -> Optional[object]:
        """Pass the context's original monotonic deadline. Never refresh a revision."""
        with self._lock:
            if self._closed or revision <= self._revision:
                return None
            self.cancel()
            self._revision = revision
            if (not task.strip() or allowed is not True or not math.isfinite(expires)
                    or expires <= self._clock()):
                return None
            self._expires = expires
            self._stop = threading.Event()
            self._active = object()
            return self._active

    def cancel(self) -> None:
        """Invalidate immediately. Even a worker ignoring cancellation cannot publish."""
        with self._lock:
            self._stop.set()
            self._active = None
            self._choices.clear()
            self._seen.clear()
            # Keep outstanding slots occupied until the executor actually frees them.

    def _collect(self) -> None:
        """Only this owner combines finished proposals. Never wait for a future."""
        if self._active and self._clock() >= self._expires:
            self.cancel()
        for job, (token, evidence) in list(self._jobs.items()):
            if not job.done():
                continue
            del self._jobs[job]
            if token is not self._active or job.cancelled() or job.exception() is not None:
                self._dropped += 1
                continue
            outcome = job.result()
            if isinstance(outcome, str) and 0 < len(outcome) <= 64 and outcome.strip() == outcome:
                self._choices.setdefault(evidence, set()).add(outcome)
            else:
                self._dropped += 1

    def submit(self, task: object, evidence: int, method: str, analyze: Analyzer) -> bool:
        with self._lock:
            self._collect()
            token = self._active
            if (not token or task is not token or type(evidence) is not int or evidence < 0
                    or not isinstance(method, str) or not 0 < len(method) <= 64):
                self._dropped += 1
                return False
            key = (evidence, method)
            if key in self._seen:
                self._duplicates += 1
                return False
            if len(self._jobs) >= self._capacity or len(self._seen) >= 256:
                self._dropped += 1
                return False
            stop, clock, deadline = self._stop, self._clock, self._expires

            def cancelled():
                return stop.is_set() or clock() >= deadline

            def run():
                return None if cancelled() else analyze(evidence, cancelled)

            self._seen.add(key)
            self._jobs[self._pool.submit(run)] = (token, evidence)
            return True

    def results(self, task: object) -> dict[int, tuple[str, ...]]:
        """One entry per case. Multiple alternatives mean unresolved, regardless of votes."""
        with self._lock:
            self._collect()
            if task is None or task is not self._active:
                return {}
            pending = {key for token, key in self._jobs.values() if token is task}
            return {key: tuple(sorted(options)) for key, options in self._choices.items()
                    if key not in pending}

    def stats(self) -> dict[str, int]:
        with self._lock:
            self._collect()
            return dict(pending=len(self._jobs), dropped=self._dropped, duplicates=self._duplicates)

    def close(self) -> None:
        """Shutdown only. A running analyzer must return before shutdown completes."""
        with self._lock:
            self._closed = True
            self.cancel()
        self._pool.shutdown(wait=True, cancel_futures=True)
        with self._lock:
            self._collect()
