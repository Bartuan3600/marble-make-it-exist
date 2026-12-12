"""Opt-in Windows Watch. Importing the module never inspects the desktop.

After building the UI Automation reader, run
python -m backend.watch.windows --apps "Outlook,Chrome" --dry-run
Only the CLI can target a numeric loopback HTTP port. The packaged app
dispatches notices privately to PipApp.
"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import http.client
import json
import re
import subprocess
import sys
import time
import uuid
from ctypes import wintypes
from pathlib import Path

from backend.recall.privacy import has_secret
from backend.watch.core import (
    DEFAULT_INTERVAL_MS, AllowList, MomentDetector, WindowState, build_notice_event,
    case_id_from_text, compile_case_regex,
)

NOTICE = "/api/v1/notice"
MAX_TEXT = 4000
APP = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._ +()-]{0,63}")
SENSITIVE = re.compile(
    r"\b(?:credential|authenticat\w*|one[- ]time|verification code|recovery|"
    r"access key|private key|sign[- ]?in|log[- ]?in|passwort|kennwort|"
    r"account number|routing number|security answer|ssn|2fa|mfa)\b"
    r"|\d{6,}|(?:\d[ -]?){10,}|[\u2022\u25cf*]{3,}|[A-Za-z0-9_+/=-]{32,}", re.I,
)


SENSITIVE_APPS = frozenset(["keepass", "keepassxc", "1password", "bitwarden", "credentialuibroker", "consent", "lockapp", "logonui", "mstsc"])


def app_name(value: str) -> str:
    name = value.strip().lower().removesuffix(".exe")
    if name in SENSITIVE_APPS:
        raise ValueError("This app cannot be watched.")
    if not APP.fullmatch(name) or name.endswith((".", " ")) or ".exe" in name or " -" in name:
        raise ValueError("Expected an executable name without a path.")
    return name


def allowed_apps(csv: str) -> list[str]:
    parts = csv.split(",")
    if len(parts) > 16:
        raise ValueError("Choose at most 16 apps.")
    return sorted({app_name(part) for part in parts})


def safe_text(raw: str) -> str:
    """Drop the entire sample on a sensitive marker, including split labels."""
    if len(raw) > MAX_TEXT or "\x00" in raw:
        return ""
    text = " ".join(raw.split())
    if has_secret(text) or SENSITIVE.search(text):
        return ""
    return text


def idle_delta(now: int, last: int) -> int:
    # Both DWORD ticks wrap every ~49.7 days. A failed clock is handled separately.
    return (now - last) & 0xFFFFFFFF


class LastInput(ctypes.Structure):
    _fields_ = [("cbSize", wintypes.UINT), ("dwTime", wintypes.DWORD)]


class NativeReader:
    """Only inspect foreground identity until the allow-list and pause both match."""

    def __init__(self, helper: Path):
        if sys.platform != "win32" or not helper.is_file():
            raise RuntimeError("The Windows UI Automation helper is unavailable.")
        self.helper = helper
        user = ctypes.WinDLL("user32", use_last_error=True)
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)

        def bind(lib, name, result, *args):
            fn = getattr(lib, name)
            fn.argtypes, fn.restype = args, result
            return fn

        dword = wintypes.DWORD
        handle = wintypes.HANDLE
        ptr = ctypes.POINTER(dword)
        self.front = bind(user, "GetForegroundWindow", wintypes.HWND)
        self.owner = bind(user, "GetWindowThreadProcessId", dword, wintypes.HWND, ptr)
        self.open = bind(kernel, "OpenProcess", handle, dword, wintypes.BOOL, dword)
        self.close = bind(kernel, "CloseHandle", wintypes.BOOL, handle)
        self.image = bind(kernel, "QueryFullProcessImageNameW", wintypes.BOOL,
                          handle, dword, wintypes.LPWSTR, ptr)
        self.input = bind(user, "GetLastInputInfo", wintypes.BOOL, ctypes.POINTER(LastInput))
        self.now = bind(kernel, "GetTickCount", dword)

    def foreground(self):
        hwnd = self.front()
        pid = wintypes.DWORD()
        if not hwnd or not self.owner(hwnd, ctypes.byref(pid)):
            return None
        process = self.open(0x1000, False, pid.value)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not process:
            return None
        try:
            size = wintypes.DWORD(32768)
            buf = ctypes.create_unicode_buffer(size.value)
            if not self.image(process, 0, buf, ctypes.byref(size)) or self.front() != hwnd:
                return None
            name = Path(buf.value).name
            if not name.lower().endswith(".exe"):
                return None
            try:
                return WindowState(app_name(name), pid=pid.value, window_id=hwnd)
            except ValueError:
                return None
        finally:
            self.close(process)

    def idle(self):
        info = LastInput(ctypes.sizeof(LastInput), 0)
        if not self.input(ctypes.byref(info)):
            return None
        return idle_delta(self.now(), info.dwTime)

    def read(self, window):
        # No shell, window title, clipboard, keyboard hook or screenshot. A slow
        # accessibility provider cannot wedge the watcher indefinitely.
        result = subprocess.run(
            [str(self.helper), str(window.window_id), str(window.pid)],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW, timeout=1.5, check=True,
        )
        return result.stdout.decode("utf-8")


class WindowsWatch:
    """One synchronous sample at a time. No cached window contents or titles."""

    def __init__(self, apps, reader, post=None, clock=lambda: int(time.monotonic() * 1000)):
        self.allowed = AllowList(allowed_apps(apps))
        self.reader, self.post, self.clock = reader, post, clock
        self.detector = MomentDetector()
        self.regex = compile_case_regex(None)
        self.session = "windows-" + uuid.uuid4().hex
        self.window = None
        self.digest = None
        self.count = 0

    def tick(self):
        window = self.reader.foreground()
        now = self.clock()
        if not window or not self.allowed.allows(window.app):
            window = None
        idle = self.reader.idle() if window else None
        if idle is None:
            window = None
        if window != self.window:
            # The shared detector keys on (app, title). Never read a title just
            # to distinguish two windows of the same process.
            self.detector.update(now, None, 0, False)
            self.window, self.digest = window, None
        if not window:
            return None

        text = None

        def changed():
            nonlocal text
            if self.reader.foreground() != window:
                return False
            text = safe_text(self.reader.read(window))
            return bool(text) and hashlib.sha256(text.encode()).digest() != self.digest

        verdict = self.detector.update(now, window, idle, True, changed=changed)
        if not verdict.fire or (text is None and not changed()) or not text:
            return None
        # Suppress stale data if the user moved or focus changed during the walk.
        after = self.reader.idle()
        if after is None or after < idle or self.reader.foreground() != window:
            return None
        self.digest = hashlib.sha256(text.encode()).digest()
        self.count += 1
        if self.post is None:
            return "dry-run"
        case_id = case_id_from_text(text, self.regex) or "local-" + self.session[-12:]
        event = build_notice_event(self.session, window, idle, case_id, visible_text=text)
        result = self.post(event)
        return "suggestion" if result.get("decision") in {"offer", "ask_mid_run"} else "quiet"


def local_poster(url: str):
    """Literal IPv4 loopback only. No DNS, proxy environment or redirects."""
    match = re.fullmatch(r"http://127\.0\.0\.1:([1-9]\d{0,4})/?", url)
    if not match or int(match[1]) > 65535:
        raise ValueError("Use http://127.0.0.1:PORT.")
    port = int(match[1])

    def post(event):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
        try:
            conn.request("POST", NOTICE, json.dumps(event), {"Content-Type": "application/json"})
            response = conn.getresponse()
            if response.status != 200:
                raise RuntimeError("Local notice refused.")
            result = json.loads(response.read(65536))
            if not isinstance(result, dict):
                raise ValueError("Invalid local reply.")
            return result
        finally:
            conn.close()

    return post


def main(argv=None):
    parser = argparse.ArgumentParser(description="Windows Watch for synthetic practice only.")
    parser.add_argument("--apps", required=True, help="Comma-separated executable names")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true", help="Counts only, no API requests")
    mode.add_argument("--api", help="Explicit synthetic practice API at http://127.0.0.1:PORT")
    args = parser.parse_args(argv)
    try:
        allowed_apps(args.apps)
        post = None if args.dry_run else local_poster(args.api)
        helper = Path(__file__).resolve().parents[2] / "desktop-windows/build/recall/Pip.UIA.exe"
        watch = WindowsWatch(args.apps, NativeReader(helper), post)
        while True:
            if watch.tick():
                print("Dry-run pauses:" if args.dry_run else "Local notices:", watch.count, flush=True)
            time.sleep(DEFAULT_INTERVAL_MS / 1000)
    except KeyboardInterrupt:
        return 0
    except Exception:
        print("Watch stopped. Check Windows, UI Automation build, app list and local API.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
