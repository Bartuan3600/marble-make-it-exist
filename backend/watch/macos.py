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
from typing import List, Optional, Sequence, Tuple

from backend.watch.app_scope import public_process, secure_role
from backend.watch.axtext import TEXT_ROLES, AxNode, TextAccessor, TextBounds, TextResult, collect_text, is_secure

_LSAPP_NAME = re.compile(r'^"(?P<name>[^"]*)"', re.M)
_LSAPP_PID = re.compile(r"\bpid\s*=\s*(?P<pid>\d+)")
_IOREG_IDLE = re.compile(r'"HIDIdleTime"\s*=\s*(?P<ns>\d+)')

PERMISSIONS_HELP = """\
Pip watch uses two macOS permissions of the app that launched this command
(run --check to see which app that is; helpers count, not the outer app):
  Accessibility     -> window text, window titles, the focused control
     System Settings > Privacy & Security > Accessibility
  Screen Recording  -> a screenshot, only when the window has too little text
     System Settings > Privacy & Security > Screen & System Audio Recording
Without Accessibility: no text, app name only. Without Screen Recording: no screenshot.
Restart that app after granting. Nothing here changes settings for you."""

LIST_ROLES = frozenset({"AXList", "AXTable", "AXOutline", "AXBrowser"})  # read only visible rows


def app_bundle_from_path(path: str) -> str:
    """Innermost .app bundle in an executable path ('' if none).

    '/Applications/Claude.app/Contents/Helpers/claude.app/Contents/MacOS/claude'
    -> '/Applications/Claude.app/Contents/Helpers/claude.app'
    """
    parts = (path or "").split("/")
    for i in range(len(parts) - 1, -1, -1):
        if parts[i].endswith(".app"):
            return "/".join(parts[: i + 1])
    return ""


def responsible_process(pid: Optional[int] = None) -> Tuple[int, str]:
    """(pid, executable path) of the process macOS charges permissions to."""
    pid = os.getpid() if pid is None else pid
    try:
        libc = ctypes.CDLL(None)
        fn = libc.responsibility_get_pid_responsible_for_pid  # private but stable since 10.14
        fn.restype, fn.argtypes = ctypes.c_int, [ctypes.c_int]
        rpid = fn(pid)
        libc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32]
        buf = ctypes.create_string_buffer(4096)
        if rpid > 0 and libc.proc_pidpath(rpid, buf, len(buf)) > 0:
            return rpid, buf.value.decode("utf-8", "replace")
    except (AttributeError, OSError):
        pass
    return 0, ""


def check_report(system, rpid: int, rpath: str) -> List[str]:
    """Lines for --check. `system` needs accessibility_ok() and screen_recording_ok()."""
    bundle = app_bundle_from_path(rpath)
    target = bundle or rpath or "the app that runs this terminal"
    ax, sr = system.accessibility_ok(), system.screen_recording_ok()
    lines = [
        f"Responsible app (pid {rpid or '?'}): {target}",
        f"Accessibility:    {'usable' if ax else 'NOT usable'}",
        f"Screen Recording: {'usable' if sr else 'NOT usable'}",
    ]
    if not ax:
        lines.append(f"-> Enable {target} in System Settings > Privacy & Security > Accessibility")
    if not sr:
        lines.append(
            f"-> Optional, for screenshots: enable {target} in System Settings > Privacy & Security"
            " > Screen & System Audio Recording"
        )
    lines.append(
        "Note: macOS checks the app above, which may be a helper (e.g. an inner lowercase claude.app),"
        " not the outer app you clicked. Enable exactly this one."
    )
    lines.append("Restart that app after changing a permission.")
    return lines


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
    _KEY_DOWN = 10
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
        cf.CFArrayGetTypeID.restype = ctypes.c_ulong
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
        self._array_type = cf.CFArrayGetTypeID()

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

    def key_idle_ms(self) -> int:
        """ms since the last key press (kCGEventKeyDown). Which key is never read."""
        secs = self.cg.CGEventSourceSecondsSinceLastEventType(self._HID_STATE, self._KEY_DOWN)
        return max(0, int(secs * 1000))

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

    def public_context(self, pid, *, all_apps=False):
        """Check the host and secure focus before collecting even a window title."""
        try:
            from AppKit import NSRunningApplication
        except ImportError:
            if all_apps:
                return False  # broad capture requires the bundled process identity bridge
        else:
            process = NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)
            if not process or not public_process(pid, process.bundleIdentifier()):
                return False
        app = self._ax_app(pid)
        if not app:
            return not all_apps
        try:
            focus = self._ax_attr(app, "AXFocusedUIElement")
            if not focus:
                return True
            try:
                return not secure_role(self._ax_string(focus, "AXRole"), self._ax_string(focus, "AXSubrole"))
            finally:
                self.cf.CFRelease(focus)
        finally:
            self.cf.CFRelease(app)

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

    def window_text(self, pid: int, bounds: TextBounds = TextBounds()) -> TextResult:
        """Visible text of the focused window via AX, within bounds. Skips secure fields."""
        app = self._ax_app(pid)
        if not app:
            return TextResult(stopped="no_access")
        win = self._ax_attr(app, "AXFocusedWindow")
        accessor = _AxTextAccessor(self)
        try:
            return collect_text(win, accessor, bounds)
        finally:
            accessor.release()
            if win:
                self.cf.CFRelease(win)
            self.cf.CFRelease(app)


class _AxTextAccessor(TextAccessor):
    """Real AX tree for collect_text. Child arrays stay alive until release()."""

    def __init__(self, mac: MacSystem):
        self.mac = mac
        self.owned: List[int] = []
        self.roles = {}

    def describe(self, node) -> AxNode:
        m = self.mac
        role = m._ax_string(node, "AXRole")
        subrole = m._ax_string(node, "AXSubrole")
        self.roles[node] = role
        info = AxNode(role=role, subrole=subrole)
        if is_secure(info) or role not in TEXT_ROLES:
            return info  # never read the value of a password field
        strings = tuple(m._ax_string(node, a) for a in ("AXValue", "AXTitle", "AXDescription"))
        return AxNode(role=role, subrole=subrole, strings=strings)

    def children(self, node) -> Sequence:
        m = self.mac
        arr = None
        if self.roles.get(node) in LIST_ROLES:
            arr = m._ax_attr(node, "AXVisibleChildren")
        if not arr:
            arr = m._ax_attr(node, "AXChildren")
        if not arr:
            return []
        self.owned.append(arr)
        if m.cf.CFGetTypeID(arr) != m._array_type:
            return []
        kids = [m.cf.CFArrayGetValueAtIndex(arr, i) for i in range(m.cf.CFArrayGetCount(arr))]
        for kid in kids:
            m.ax.AXUIElementSetMessagingTimeout(kid, 0.1)  # one slow element must not eat the budget
        return [k for k in kids if k]

    def release(self) -> None:
        for ref in self.owned:
            self.mac.cf.CFRelease(ref)
        self.owned.clear()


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
