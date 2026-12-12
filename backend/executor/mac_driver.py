"""Opt-in Mac AX/Quartz driver. Only load native frameworks during a live session."""
from __future__ import annotations

import ctypes
import os
import sys
import time
from collections import deque

from backend.watch.app_scope import secure_role, selected
from backend.watch.macos import MacSystem, ScreencaptureShot
from .models import UIElement, UISnapshot

_KEYS = dict(zip("asdfhgzxcv", range(10)))
_KEYS.update(dict(zip("bqweryt", range(11, 18))))
_KEYS.update({"return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "esc": 53,
              "escape": 53, "delete": 117, "left": 123, "right": 124, "down": 125, "up": 126,
              "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46})


class MacOSUIDriver:
    requires_approval = True

    def __init__(self, *, app_name="", settle_s=0.2):
        self.app_name = app_name
        self.settle_s = settle_s
        self.identity = None
        self.allow_visual = False
        self.mac = None
        self.targets = {}
        self.before = self.after = None

    def _connect(self):
        if (sys.platform != "darwin" or not self.app_name
                or os.getenv("MOCK_MODE", "true").lower() not in ("false", "0", "no")):
            raise NotImplementedError("Explicit Mac app and live mode required")
        if self.mac is None:
            try:
                import ApplicationServices as ax
                import Quartz as q
                import objc
                from AppKit import NSWorkspace
            except ImportError as exc:
                raise NotImplementedError("Install PyObjC Cocoa, ApplicationServices and Quartz") from exc
            self.ax, self.q, self.objc = ax, q, objc
            self.workspace = NSWorkspace.sharedWorkspace()
            self.mac = MacSystem()
            # AXValueGetValue needs a typed output buffer, unavailable through PyObjC.
            self.unpack = self.mac.ax.AXValueGetValue
            self.unpack.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
            self.unpack.restype = ctypes.c_bool
        if not self.mac.accessibility_ok() or not self.mac.screen_recording_ok():
            raise PermissionError("Accessibility and Screen Recording are required")

    def _attr(self, node, key, default=None):
        error, value = self.ax.AXUIElementCopyAttributeValue(node, key, None)
        return default if error else value

    def _pair(self, node, key, kind):
        value = self._attr(node, key)
        pair = (ctypes.c_double * 2)()
        if value is None or not self.unpack(self.objc.pyobjc_id(value), kind, ctypes.byref(pair)):
            return None
        return tuple(round(x) for x in pair)

    def _secure(self, node):
        return secure_role(self._attr(node, "AXRole"), self._attr(node, "AXSubrole"))

    def _front(self):
        self._connect()
        front = self.workspace.frontmostApplication()
        if not selected(front, [self.app_name]):
            raise PermissionError("Unexpected foreground app")
        pid = front.processIdentifier()
        title, wid = self.mac.window(pid)
        app = self.ax.AXUIElementCreateApplication(pid)
        self.ax.AXUIElementSetMessagingTimeout(app, 0.15)
        focus = self._attr(app, "AXFocusedUIElement")
        window = self._attr(app, "AXFocusedWindow")
        if not wid or (window is None and not self.allow_visual) or (focus is not None and self._secure(focus)):
            raise PermissionError("No accessible non-secure foreground window")
        return (pid, wid, title), window, focus

    def _guard(self):
        identity, window, focus = self._front()
        if self.identity != identity:
            raise PermissionError("Foreground window changed")
        return focus

    def verify_focus(self, action):
        if action.kind != "type":
            return
        focus = self._guard()
        if action.target_id and self.targets.get(action.target_id) != focus:
            raise PermissionError("The requested field did not receive focus")

    def foreground_title(self):
        return self._front()[0][2]

    def screenshot(self):
        self._guard()
        data = ScreencaptureShot(max_px=720)(self.identity[1])
        if not data:
            raise PermissionError("Could not capture selected window")
        return data

    def observe(self):
        self.identity, root, focus = self._front()
        self.targets = {}
        elements = []
        todo = deque([root] if root is not None else [])
        deadline = time.monotonic() + 1.5
        for _ in range(400):
            if not todo or len(elements) >= 120 or time.monotonic() >= deadline:
                break
            node = todo.popleft()
            if self._secure(node):
                continue
            children = self._attr(node, "AXVisibleChildren") or self._attr(node, "AXChildren") or ()
            todo.extend(children[:400 - len(todo)])
            role = str(self._attr(node, "AXRole", ""))
            if role in {"AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup"}:
                continue
            pos, size = self._pair(node, "AXPosition", 1), self._pair(node, "AXSize", 2)
            if not pos or not size or min(size) <= 0:
                continue
            name = self._attr(node, "AXTitle") or self._attr(node, "AXDescription") or ""
            value = self._attr(node, "AXValue")
            element = UIElement(f"e{len(elements)+1}", role, str(name)[:160], pos + size,
                                bool(self._attr(node, "AXEnabled", True)),
                                str(value)[:2000] if isinstance(value, (str, int, float)) else None,
                                node == focus)
            elements.append(element)
            self.targets[element.id] = node
        size = self.q.CGDisplayBounds(self.q.CGMainDisplayID()).size
        self.snapshot = UISnapshot(self.identity[2], self.app_name, int(size.width), int(size.height), tuple(elements))
        self._guard()
        return self.snapshot

    def _post(self, event):
        if event is None:
            raise RuntimeError("Quartz could not create event")
        self.q.CGEventPost(self.q.kCGHIDEventTap, event)

    def visual_frame(self):
        from backend.watch.visual_click import decode, window_bounds
        if not self.allow_visual:
            raise PermissionError("Visual clicks are off")
        self.identity, _, _ = self._front()
        wid = self.identity[1]
        bounds = window_bounds(self.q, wid)
        data = self.screenshot()
        self._guard()
        if not bounds or bounds != window_bounds(self.q, wid):
            raise PermissionError("Window moved during capture")
        return decode(data, bounds), data

    def visual_press(self, identity, bounds, point):
        from backend.watch.visual_click import uncovered, window_bounds
        self._guard()
        q = self.q
        if (not self.allow_visual or self.identity != identity or window_bounds(q, identity[1]) != bounds
                or not uncovered(q, identity, point)):
            raise PermissionError("Target window moved or covered")
        error, hit = self.ax.AXUIElementCopyElementAtPosition(
            self.ax.AXUIElementCreateSystemWide(), *point, None)
        if not error and hit is not None:
            err, pid = self.ax.AXUIElementGetPid(hit, None)
            if (err or pid != identity[0] or self._secure(hit) or not self._attr(hit, "AXEnabled", True)):
                raise PermissionError("Unsafe visual target")
        self._guard()
        if not uncovered(q, identity, point):
            raise PermissionError("Target covered")
        self._mouse(*point, "left", False)

    def click(self, x, y, button="left", double=False):
        self._guard()
        hits = [e for e in self.snapshot.elements if e.center == (x, y)]
        if len(hits) > 1 or (hits and not hits[0].enabled):
            raise PermissionError("Ambiguous or disabled control")
        q = self.q
        err, live = self.ax.AXUIElementCopyElementAtPosition(
            self.ax.AXUIElementCreateSystemWide(), x, y, None)
        if err or live is None or self._secure(live):
            raise PermissionError("Cannot verify click target")
        err, pid = self.ax.AXUIElementGetPid(live, None)
        if err or pid != self.identity[0]:
            raise PermissionError("Click would leave the approved app")
        if hits:
            target = self.targets[hits[0].id]
            if target != live:
                raise PermissionError("Target moved since observation")
            if button == "left" and not double:
                err = self.ax.AXUIElementPerformAction(target, "AXPress")
                if not err:
                    time.sleep(self.settle_s)
                    return
                if err != self.ax.kAXErrorActionUnsupported:
                    raise RuntimeError("AXPress failed, refusing a possible duplicate click")
        self._mouse(x, y, button, double)

    def _mouse(self, x, y, button, double):
        q = self.q
        right = button == "right"
        pair = ((q.kCGEventRightMouseDown, q.kCGEventRightMouseUp) if right
                else (q.kCGEventLeftMouseDown, q.kCGEventLeftMouseUp))
        for count in range(1, 3 if double else 2):
            self._guard()
            for kind in pair:
                event = q.CGEventCreateMouseEvent(None, kind, (x, y), int(right))
                q.CGEventSetIntegerValueField(event, q.kCGMouseEventClickState, count)
                self._post(event)
        time.sleep(self.settle_s)

    def hotkey(self, keys):
        self._guard()
        q = self.q
        mods = {"cmd": q.kCGEventFlagMaskCommand, "command": q.kCGEventFlagMaskCommand,
                "ctrl": q.kCGEventFlagMaskControl, "shift": q.kCGEventFlagMaskShift,
                "alt": q.kCGEventFlagMaskAlternate, "option": q.kCGEventFlagMaskAlternate}
        flags = 0
        for key in keys[:-1]:
            flags |= mods[key.lower()]
        for down in (True, False):
            event = q.CGEventCreateKeyboardEvent(None, _KEYS[keys[-1].lower()], down)
            q.CGEventSetFlags(event, flags)
            self._post(event)
        time.sleep(self.settle_s)

    def type_text(self, text, clear_first=False, submit=False):
        focus = self._guard()
        if focus is None or self._attr(focus, "AXRole") not in {"AXTextField", "AXTextArea", "AXComboBox", "AXCell"}:
            raise PermissionError("No editable control focused")
        if clear_first:
            self.hotkey(["cmd", "a"])
            if not text:
                self.hotkey(["backspace"])
        for offset in range(0, len(text), 10):
            if self._guard() != focus:
                raise PermissionError("Editing focus changed")
            chunk = text[offset:offset+10]
            for down in (True, False):
                event = self.q.CGEventCreateKeyboardEvent(None, 0, down)
                self.q.CGEventKeyboardSetUnicodeString(event, len(chunk.encode("utf-16-le")) // 2, chunk)
                self._post(event)
        if submit:
            self.hotkey(["return"])
        time.sleep(self.settle_s)

    def scroll(self, direction, amount=3):
        self._guard()
        delta = min(20, max(1, amount)) * (1 if direction in ("up", "left") else -1)
        vertical = direction in ("up", "down")
        self._post(self.q.CGEventCreateScrollWheelEvent2(None, self.q.kCGScrollEventUnitLine, 2,
                                                        delta if vertical else 0, 0 if vertical else delta, 0))
        time.sleep(self.settle_s)
