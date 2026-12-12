"""Use the shared Accessibility watcher with a private, read-only Recall instance."""
import ctypes
import os
from pathlib import Path
import plistlib
import re
import time
import uuid

from backend.recall.privacy import has_secret
from backend.watch.axtext import TextResult
from backend.watch.core import WatchConfig, Watcher
from backend.watch.macos import MacSystem, app_bundle_from_path
from backend.watch.offers import OfferBoard

APPS = {"Mail": "com.apple.mail", "Numbers": "com.apple.iWork.Numbers",
        "Safari": "com.apple.Safari", "TextEdit": "com.apple.TextEdit"}
PRIVATE = re.compile(r"\b(private|incognito|privat|privates|inkognito)\b", re.I)


def bundle_id(pid):
    # Reject an app that merely has the same display name.
    libc = ctypes.CDLL(None)
    buf = ctypes.create_string_buffer(4096)
    if libc.proc_pidpath(pid, buf, len(buf)) <= 0:
        return None
    bundle = app_bundle_from_path(os.fsdecode(buf.value))
    if not bundle:
        return None
    try:
        with (Path(bundle) / "Contents/Info.plist").open("rb") as stream:
            return plistlib.load(stream).get("CFBundleIdentifier")
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None


class MacReader(MacSystem):
    def front_app(self):
        item = super().front_app()
        if item and item[0] in self.selected and item[1] > 0 and bundle_id(item[1]) == APPS[item[0]]:
            return item
        return None

    def _cg_window(self, pid):
        return "", None  # AX only, never inspect the global CoreGraphics window list.

    def focused(self, pid):
        return None  # Do not query focused control titles or descriptions separately.

    def window_text(self, pid, bounds):
        result = super().window_text(pid, bounds)
        if result.skipped_secure or result.stopped in ("error", "no_access") or has_secret(result.text):
            return TextResult(skipped_secure=result.skipped_secure, stopped="filtered")
        return result


def make_watcher(apps, reader, api):
    if not apps or not set(apps) <= APPS.keys() or not reader.accessibility_ok():
        raise PermissionError("Watch unavailable")
    reader.selected = frozenset(apps)

    def evaluate(event):
        title = event["window_title"]
        if (event["app"] not in reader.selected or not event.get("visible_text")
                or "screenshot_b64" in event or PRIVATE.search(title)
                or has_secret(title) or has_secret(event["visible_text"])):
            return {}
        status, result = api.handle("POST", "/api/v1/notice", event)
        return result if status == 200 else {}

    def discard(_):
        pass

    return Watcher(WatchConfig(apps=apps, no_screenshots=True, session_id=uuid.uuid4().hex),
                   reader=reader, idle_ms=reader.idle_ms,
                   clock_ms=lambda: int(time.monotonic() * 1000), wall_ms=lambda: int(time.time() * 1000),
                   poster=evaluate, async_post=False, board=OfferBoard(log=discard, max_parked=1),
                   log=discard)


def current_signal(watcher):
    # Only a closed set of routine identifiers can reach Electron. No window text,
    # customer, title, payload, evidence or proposed field value crosses stdio.
    current = watcher.board.snapshot()["current"]
    if current:
        name = current["state"]["proposal"]["routine_name"]
        return {"Invoice follow-up": "invoice", "Log new orders": "order",
                "Route a purchase request": "purchase"}.get(name)
    return None
