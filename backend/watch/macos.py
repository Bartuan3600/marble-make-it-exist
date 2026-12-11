"""macOS readers for the watcher. Imports on any OS; frameworks load only in MacSystem().

Costs measured on the dev Mac (Darwin 27): lsappinfo ~5 ms per call, CoreGraphics
idle/window list < 1 ms, AX title/focus 1-20 ms (first call to an app is slowest).
osascript/System Events costs ~160 ms per call and needs the same Accessibility
permission for window titles, so it is not used.
"""

from __future__ import annotations

import ctypes
import os
import re
import shutil
import subprocess
import tempfile
from typing import Optional, Tuple

_LSAPP_NAME = re.compile(r'^"(?P<name>[^"]*)"', re.M)
_LSAPP_PID = re.compile(r"\bpid\s*=\s*(?P<pid>\d+)")
_IOREG_IDLE = re.compile(r'"HIDIdleTime"\s*=\s*(?P<ns>\d+)')

PERMISSIONS_HELP = """\
Pip watch needs two macOS permissions for the app that runs this command
(Terminal, iTerm, VS Code or Claude):
  Screen Recording  -> screenshot of the front window, and window titles
     System Settings > Privacy & Security > Screen & System Audio Recording
  Accessibility     -> window titles and the focused control (role + title)
     System Settings > Privacy & Security > Accessibility
Without Screen Recording: no screenshot is sent. Without both: app name only.
Restart the terminal app after granting. Nothing here changes settings for you."""


def parse_lsappinfo(text: str) -> Optional[Tuple[str, int]]:
    """'"Safari" ASN:... pid = 123 ...' -> ('Safari', 123)."""
    name = _LSAPP_NAME.search(text or "")
    pid = _LSAPP_PID.search(text or "")
    if not name or not name.group("name"):
        return None
    return name.group("name"), int(pid.group("pid")) if pid else 0


def parse_ioreg_idle_ms(text: str) -> Optional[int]:
    m = _IOREG_IDLE.search(text or "")
    return int(m.group("ns")) // 1_000_000 if m else None


def _run(args, timeout=2.0) -> str:
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout, check=False).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def ioreg_idle_ms() -> int:
    ms = parse_ioreg_idle_ms(_run(["ioreg", "-c", "IOHIDSystem", "-d", "4", "-r", "-k", "HIDIdleTime"]))
    return 0 if ms is None else ms  # unknown idle = treat as active (never fire)


class MacSystem:
    """Front app (lsappinfo), idle (CoreGraphics, ioreg fallback), titles/focus (AX, CG)."""

    _UTF8 = 0x08000100
    _ANY_INPUT = 0xFFFFFFFF
    _HID_STATE = 1
    _ONSCREEN = 1 | 16  # OnScreenOnly | ExcludeDesktopElements

    def __init__(self):
        vp = ctypes.c_void_p
        fw = "/System/Library/Frameworks/{0}.framework/{0}"
        self.cf = cf = ctypes.cdll.LoadLibrary(fw.format("CoreFoundation"))
        self.cg = cg = ctypes.cdll.LoadLibrary(fw.format("CoreGraphics"))
        self.ax = ax = ctypes.cdll.LoadLibrary(fw.format("ApplicationServices"))
        cf.CFStringCreateWithCString.restype = vp
        cf.CFStringCreateWithCString.argtypes = [vp, ctypes.c_char_p, ctypes.c_uint32]
        cf.CFStringGetCString.restype = ctypes.c_bool
        cf.CFStringGetCString.argtypes = [vp, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
        cf.CFGetTypeID.restype = ctypes.c_ulong
        cf.CFGetTypeID.argtypes = [vp]
        cf.CFStringGetTypeID.restype = ctypes.c_ulong
        cf.CFArrayGetCount.restype = ctypes.c_long
        cf.CFArrayGetCount.argtypes = [vp]
        cf.CFArrayGetValueAtIndex.restype = vp
        cf.CFArrayGetValueAtIndex.argtypes = [vp, ctypes.c_long]
        cf.CFDictionaryGetValue.restype = vp
        cf.CFDictionaryGetValue.argtypes = [vp, vp]
        cf.CFNumberGetValue.restype = ctypes.c_bool
        cf.CFNumberGetValue.argtypes = [vp, ctypes.c_int, vp]
        cf.CFRelease.argtypes = [vp]
        cg.CGWindowListCopyWindowInfo.restype = vp
        cg.CGWindowListCopyWindowInfo.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
        cg.CGEventSourceSecondsSinceLastEventType.restype = ctypes.c_double
        cg.CGEventSourceSecondsSinceLastEventType.argtypes = [ctypes.c_int32, ctypes.c_uint32]
        ax.AXIsProcessTrusted.restype = ctypes.c_bool
        ax.AXUIElementCreateApplication.restype = vp
        ax.AXUIElementCreateApplication.argtypes = [ctypes.c_int32]
        ax.AXUIElementCopyAttributeValue.restype = ctypes.c_int32
        ax.AXUIElementCopyAttributeValue.argtypes = [vp, vp, ctypes.POINTER(vp)]
        ax.AXUIElementSetMessagingTimeout.argtypes = [vp, ctypes.c_float]
        self._keys = {}
        self._str_type = cf.CFStringGetTypeID()

    # -- CoreFoundation helpers
    def _key(self, name: str):
        if name not in self._keys:
            self._keys[name] = self.cf.CFStringCreateWithCString(None, name.encode(), self._UTF8)
        return self._keys[name]

    def _str(self, ref) -> str:
        if not ref or self.cf.CFGetTypeID(ref) != self._str_type:
            return ""
        buf = ctypes.create_string_buffer(4096)
        ok = self.cf.CFStringGetCString(ref, buf, len(buf), self._UTF8)
        return buf.value.decode("utf-8", "replace") if ok else ""

    def _int(self, ref) -> Optional[int]:
        if not ref:
            return None
        out = ctypes.c_int64()
        return out.value if self.cf.CFNumberGetValue(ref, 4, ctypes.byref(out)) else None

    # -- permissions
    def screen_recording_ok(self) -> bool:
        fn = getattr(self.cg, "CGPreflightScreenCaptureAccess", None)
        if fn is None:
            return False
        fn.restype = ctypes.c_bool
        return bool(fn())  # preflight only: never shows a prompt

    def accessibility_ok(self) -> bool:
        return bool(self.ax.AXIsProcessTrusted())  # no prompt

    # -- readers
    def front_app(self) -> Optional[Tuple[str, int]]:
        asn = _run(["lsappinfo", "front"]).strip()
        if not asn:
            return None
        return parse_lsappinfo(_run(["lsappinfo", "info", "-only", "name", "-only", "pid", asn]))

    def idle_ms(self) -> int:
        try:
            secs = self.cg.CGEventSourceSecondsSinceLastEventType(self._HID_STATE, self._ANY_INPUT)
            return max(0, int(secs * 1000))
        except Exception:
            return ioreg_idle_ms()

    def _cg_window(self, pid: int) -> Tuple[str, Optional[int]]:
        """Frontmost normal window of pid: (title, window id). Title needs Screen Recording."""
        arr = self.cg.CGWindowListCopyWindowInfo(self._ONSCREEN, 0)
        if not arr:
            return "", None
        try:
            for i in range(self.cf.CFArrayGetCount(arr)):
                d = self.cf.CFArrayGetValueAtIndex(arr, i)
                get = lambda k: self.cf.CFDictionaryGetValue(d, self._key(k))  # noqa: E731
                if self._int(get("kCGWindowOwnerPID")) != pid or self._int(get("kCGWindowLayer")) != 0:
                    continue
                return self._str(get("kCGWindowName")), self._int(get("kCGWindowNumber"))
        finally:
            self.cf.CFRelease(arr)
        return "", None

    def _ax_attr(self, element, name: str):
        out = ctypes.c_void_p()
        err = self.ax.AXUIElementCopyAttributeValue(element, self._key(name), ctypes.byref(out))
        return out.value if err == 0 else None

    def _ax_app(self, pid: int):
        if not pid or not self.accessibility_ok():
            return None
        app = self.ax.AXUIElementCreateApplication(pid)
        if app:
            self.ax.AXUIElementSetMessagingTimeout(app, 0.2)  # a hung app must not stall the loop
        return app

    def _ax_string(self, element, name: str) -> str:
        ref = self._ax_attr(element, name)
        try:
            return self._str(ref)
        finally:
            if ref:
                self.cf.CFRelease(ref)

    def window(self, pid: int) -> Tuple[str, Optional[int]]:
        cg_title, window_id = self._cg_window(pid)
        title = ""
        app = self._ax_app(pid)
        if app:
            try:
                win = self._ax_attr(app, "AXFocusedWindow")
                if win:
                    title = self._ax_string(win, "AXTitle")
                    self.cf.CFRelease(win)
            finally:
                self.cf.CFRelease(app)
        return title or cg_title, window_id

    def focused(self, pid: int) -> Optional[Tuple[str, str]]:
        """Role and title of the focused control. Never its value (typed text)."""
        app = self._ax_app(pid)
        if not app:
            return None
        try:
            el = self._ax_attr(app, "AXFocusedUIElement")
            if not el:
                return None
            try:
                role = self._ax_string(el, "AXRole")
                title = self._ax_string(el, "AXTitle") or self._ax_string(el, "AXDescription")
            finally:
                self.cf.CFRelease(el)
            return (role, title[:120]) if role else None
        finally:
            self.cf.CFRelease(app)


class ScreencaptureShot:
    """One JPEG of one window via screencapture + sips. The temp file is deleted at once."""

    def __init__(self, max_px: int = 1024, quality: int = 60, run=subprocess.run):
        self.max_px = max_px
        self.quality = quality
        self.run = run

    def __call__(self, window_id: Optional[int]) -> Optional[bytes]:
        if not window_id:
            return None  # never fall back to a full-screen capture
        tmpdir = tempfile.mkdtemp(prefix="pip-watch-")  # 0700, only this user
        path = os.path.join(tmpdir, "w.jpg")
        try:
            opts = dict(capture_output=True, timeout=5, check=False)
            self.run(["screencapture", "-x", "-o", "-l", str(int(window_id)), "-t", "jpg", path], **opts)
            if not os.path.exists(path) or os.path.getsize(path) == 0:
                return None
            self.run(
                ["sips", "-Z", str(self.max_px), "-s", "format", "jpeg",
                 "-s", "formatOptions", str(self.quality), path, "--out", path],
                **opts,
            )
            with open(path, "rb") as fh:
                return fh.read()
        except (OSError, subprocess.SubprocessError):
            return None
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)
