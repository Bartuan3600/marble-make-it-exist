"""UI drivers: one small protocol, a deterministic mock, a real Windows driver and a macOS stub.

Drivers only *perform* actions. Deciding what to do (LLM) and whether it is allowed (SafetyGate) happen
in controller.py / safety.py. Element ids resolve to pixels from the latest UISnapshot (resolve_target).
"""
from __future__ import annotations

import ctypes
import sys
import time
from typing import Dict, List, Optional, Sequence, Tuple

try:  # Python 3.8+
    from typing import Protocol
except ImportError:  # pragma: no cover
    Protocol = object  # type: ignore

from .models import UIAction, UIElement, UISnapshot


class UIDriver(Protocol):
    def observe(self) -> UISnapshot: ...
    def foreground_title(self) -> str: ...
    def click(self, x: int, y: int, button: str = "left", double: bool = False) -> None: ...
    def type_text(self, text: str, clear_first: bool = False, submit: bool = False) -> None: ...
    def hotkey(self, keys: Sequence[str]) -> None: ...
    def scroll(self, direction: str, amount: int = 3) -> None: ...


def resolve_target(action: UIAction, snapshot: UISnapshot) -> Optional[Tuple[int, int]]:
    """Semantic id first (center of the element's bounds), raw x,y only as fallback."""
    if action.target_id:
        el = snapshot.element(action.target_id)
        return el.center if el else None
    if action.x is not None and action.y is not None:
        return int(action.x), int(action.y)
    return None


# ----------------------------------------------------------------------------------------------------
# Mock: an in-memory invoice window. Deterministic, used by tests and dry-run demos.
# ----------------------------------------------------------------------------------------------------
class MockUIDriver:
    """Simulated "Invoice INV-204" window with inputs and buttons.

    Clicking an input focuses it; typing writes into the focused input; Save stores the draft;
    Send/Delete/Pay record an external effect in self.outbox / self.deleted / self.payments.
    """

    def __init__(self, width: int = 1280, height: int = 800, title: str = "Invoice INV-204 - Practice Desk") -> None:
        self.width, self.height = width, height
        self.title = title
        self.app_name = "MockDesk"
        self.values: Dict[str, str] = {"e1": "INV-204", "e2": "", "e3": ""}
        self.focused: Optional[str] = None
        self.status = "Draft"
        self.saved: Dict[str, str] = {}
        self.outbox: List[str] = []
        self.deleted = False
        self.payments: List[str] = []
        self.scroll_offset = 0
        self.log: List[str] = []
        self._layout = [
            ("e1", "Edit", "Invoice number", (120, 120, 240, 28)),
            ("e2", "Edit", "Due date", (120, 170, 240, 28)),
            ("e3", "Edit", "Amount", (120, 220, 240, 28)),
            ("e4", "Button", "Save", (120, 300, 96, 32)),
            ("e5", "Button", "Send to customer", (230, 300, 150, 32)),
            ("e6", "Button", "Delete invoice", (400, 300, 130, 32)),
            ("e7", "Button", "Pay now", (550, 300, 96, 32)),
            ("e8", "Text", "Status", (120, 360, 300, 20)),
        ]

    def foreground_title(self) -> str:
        return self.title

    def observe(self) -> UISnapshot:
        els = []
        for eid, role, name, b in self._layout:
            value = self.values.get(eid) if role == "Edit" else (self.status if eid == "e8" else None)
            els.append(UIElement(eid, role, name, b, True, value, self.focused == eid))
        return UISnapshot(self.title, self.app_name, self.width, self.height, tuple(els))

    def _hit(self, x: int, y: int) -> Optional[str]:
        for eid, _role, _name, (bx, by, bw, bh) in self._layout:
            if bx <= x < bx + bw and by <= y < by + bh:
                return eid
        return None

    def click(self, x: int, y: int, button: str = "left", double: bool = False) -> None:
        self.log.append(f"click {button}{' double' if double else ''} @({x},{y})")
        eid = self._hit(x, y)
        if eid is None or button != "left":
            return
        role = next(r for i, r, _n, _b in self._layout if i == eid)
        if role == "Edit":
            self.focused = eid
        elif eid == "e4":
            self.saved = dict(self.values)
            self.status = "Saved"
        elif eid == "e5":
            self.outbox.append(self.values["e1"])
            self.status = "Sent"
        elif eid == "e6":
            self.deleted = True
            self.status = "Deleted"
        elif eid == "e7":
            self.payments.append(self.values["e1"])
            self.status = "Paid"

    def type_text(self, text: str, clear_first: bool = False, submit: bool = False) -> None:
        self.log.append(f"type {text!r}")
        if self.focused is None:
            return
        self.values[self.focused] = text if clear_first else self.values[self.focused] + text
        if submit:
            self.saved = dict(self.values)
            self.status = "Saved"

    def hotkey(self, keys: Sequence[str]) -> None:
        self.log.append("hotkey " + "+".join(keys))
        if [k.lower() for k in keys] == ["ctrl", "s"]:
            self.saved = dict(self.values)
            self.status = "Saved"

    def scroll(self, direction: str, amount: int = 3) -> None:
        self.log.append(f"scroll {direction} {amount}")
        self.scroll_offset += amount if direction == "down" else -amount


# ----------------------------------------------------------------------------------------------------
# Windows: stdlib ctypes for focus/metrics/SendInput, optional UIA element tree.
# ----------------------------------------------------------------------------------------------------
_INPUT_MOUSE, _INPUT_KEYBOARD = 0, 1
_MOUSEEVENTF_MOVE, _MOUSEEVENTF_ABSOLUTE = 0x0001, 0x8000
_MOUSE_FLAGS = {"left": (0x0002, 0x0004), "right": (0x0008, 0x0010), "middle": (0x0020, 0x0040)}
_MOUSEEVENTF_WHEEL, _MOUSEEVENTF_HWHEEL = 0x0800, 0x1000
_KEYEVENTF_KEYUP, _KEYEVENTF_UNICODE = 0x0002, 0x0004
_WHEEL_DELTA = 120
VK = {"ctrl": 0x11, "control": 0x11, "shift": 0x10, "alt": 0x12, "win": 0x5B, "enter": 0x0D, "return": 0x0D,
      "tab": 0x09, "esc": 0x1B, "escape": 0x1B, "backspace": 0x08, "delete": 0x2E, "del": 0x2E, "space": 0x20,
      "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22, "left": 0x25, "up": 0x26, "right": 0x27,
      "down": 0x28}
VK.update({f"f{i}": 0x6F + i for i in range(1, 13)})
UIA_INTERACTIVE_ROLES = {"Button", "Edit", "CheckBox", "RadioButton", "ComboBox", "ListItem", "MenuItem",
                         "TabItem", "Hyperlink", "TreeItem", "DataItem", "SplitButton", "Document", "Text"}


def vk_for(key: str) -> int:
    k = key.lower()
    if k in VK:
        return VK[k]
    if len(k) == 1 and k.isalnum():
        return ord(k.upper())
    raise ValueError(f"unsupported key {key!r}")


def utf16_units(ch: str) -> List[int]:
    b = ch.encode("utf-16-le")
    return [int.from_bytes(b[i:i + 2], "little") for i in range(0, len(b), 2)]


class WindowsUIDriver:
    """Real Windows driver. Needs Windows; uses only ctypes unless the optional packages
    uiautomation or pywinauto are installed (then the live UIA element tree is read).

    observe(): foreground window title + screen size + UIA elements of that window, numbered e1..eN.
    Without a UIA package the snapshot has no elements and the LLM may use x,y inside the screen.
    """

    def __init__(self, max_elements: int = 120, max_depth: int = 12, settle_s: float = 0.25) -> None:
        if not sys.platform.startswith("win"):
            raise RuntimeError("WindowsUIDriver only runs on Windows; use MockUIDriver elsewhere")
        self.user32 = ctypes.windll.user32  # type: ignore[attr-defined]
        try:
            self.user32.SetProcessDPIAware()  # physical pixels so UIA bounds == SendInput coordinates
        except Exception:  # pragma: no cover
            pass
        self.max_elements, self.max_depth, self.settle_s = max_elements, max_depth, settle_s
        self.backend = self._detect_backend()
        self._setup_sendinput()

    @staticmethod
    def _detect_backend() -> str:
        try:
            import uiautomation  # noqa: F401
            return "uiautomation"
        except Exception:
            pass
        try:
            import pywinauto  # noqa: F401
            return "pywinauto"
        except Exception:
            return "window-only"

    def _setup_sendinput(self) -> None:
        from ctypes import wintypes
        ULONG_PTR = ctypes.c_size_t

        class MOUSEINPUT(ctypes.Structure):
            _fields_ = [("dx", wintypes.LONG), ("dy", wintypes.LONG), ("mouseData", wintypes.DWORD),
                        ("dwFlags", wintypes.DWORD), ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR)]

        class KEYBDINPUT(ctypes.Structure):
            _fields_ = [("wVk", wintypes.WORD), ("wScan", wintypes.WORD), ("dwFlags", wintypes.DWORD),
                        ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR)]

        class HARDWAREINPUT(ctypes.Structure):
            _fields_ = [("uMsg", wintypes.DWORD), ("wParamL", wintypes.WORD), ("wParamH", wintypes.WORD)]

        class _U(ctypes.Union):
            _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]

        class INPUT(ctypes.Structure):
            _anonymous_ = ("u",)
            _fields_ = [("type", wintypes.DWORD), ("u", _U)]

        self._MOUSEINPUT, self._KEYBDINPUT, self._INPUT = MOUSEINPUT, KEYBDINPUT, INPUT
        self.user32.SendInput.argtypes = (wintypes.UINT, ctypes.POINTER(INPUT), ctypes.c_int)
        self.user32.SendInput.restype = wintypes.UINT

    def _send(self, *inputs) -> None:
        arr = (self._INPUT * len(inputs))(*inputs)
        sent = self.user32.SendInput(len(inputs), arr, ctypes.sizeof(self._INPUT))
        if sent != len(inputs):
            raise OSError(f"SendInput sent {sent}/{len(inputs)} events (blocked by UIPI / secure desktop?)")

    def _mouse(self, flags: int, dx: int = 0, dy: int = 0, data: int = 0):
        return self._INPUT(type=_INPUT_MOUSE, mi=self._MOUSEINPUT(dx, dy, data & 0xFFFFFFFF, flags, 0, 0))

    def _key(self, vk: int = 0, scan: int = 0, flags: int = 0):
        return self._INPUT(type=_INPUT_KEYBOARD, ki=self._KEYBDINPUT(vk, scan, flags, 0, 0))

    def screen_size(self) -> Tuple[int, int]:
        return int(self.user32.GetSystemMetrics(0)), int(self.user32.GetSystemMetrics(1))

    def foreground_title(self) -> str:
        hwnd = self.user32.GetForegroundWindow()
        n = self.user32.GetWindowTextLengthW(hwnd)
        buf = ctypes.create_unicode_buffer(n + 1)
        self.user32.GetWindowTextW(hwnd, buf, n + 1)
        return buf.value

    def observe(self) -> UISnapshot:
        width, height = self.screen_size()
        title = self.foreground_title()
        elements: List[UIElement] = []
        app = "unknown"
        try:
            if self.backend == "uiautomation":
                app, elements = self._uia_elements_uiautomation()
            elif self.backend == "pywinauto":
                app, elements = self._uia_elements_pywinauto()
        except Exception:  # UIA can throw on exotic windows: degrade to window-only + coordinates
            elements = []
        return UISnapshot(title, app, width, height, tuple(elements))

    def _uia_elements_uiautomation(self) -> Tuple[str, List[UIElement]]:
        import uiautomation as auto  # type: ignore
        root = auto.GetForegroundControl()
        out: List[UIElement] = []
        for ctrl, _depth in auto.WalkControl(root, includeTop=False, maxDepth=self.max_depth):
            if len(out) >= self.max_elements:
                break
            role = ctrl.ControlTypeName.replace("Control", "")
            r = ctrl.BoundingRectangle
            if role not in UIA_INTERACTIVE_ROLES or r.width() <= 0 or r.height() <= 0 or ctrl.IsOffscreen:
                continue
            value = None
            try:
                value = ctrl.GetValuePattern().Value if role in ("Edit", "ComboBox", "Document") else None
            except Exception:
                pass
            out.append(UIElement(f"e{len(out) + 1}", role, ctrl.Name or ctrl.AutomationId or "",
                                 (r.left, r.top, r.width(), r.height()), bool(ctrl.IsEnabled), value,
                                 bool(ctrl.HasKeyboardFocus)))
        return str(root.ClassName or "unknown"), out

    def _uia_elements_pywinauto(self) -> Tuple[str, List[UIElement]]:
        from pywinauto import Desktop  # type: ignore
        hwnd = self.user32.GetForegroundWindow()
        win = Desktop(backend="uia").window(handle=hwnd)
        out: List[UIElement] = []
        for w in win.descendants():
            if len(out) >= self.max_elements:
                break
            info = w.element_info
            role = info.control_type or ""
            r = info.rectangle
            if role not in UIA_INTERACTIVE_ROLES or r.width() <= 0 or r.height() <= 0:
                continue
            out.append(UIElement(f"e{len(out) + 1}", role, info.name or info.automation_id or "",
                                 (r.left, r.top, r.width(), r.height()), bool(info.enabled), None, False))
        return str(getattr(win.element_info, "class_name", "unknown")), out

    def _absolute(self, x: int, y: int) -> Tuple[int, int]:
        w, h = self.screen_size()
        return int(x * 65535 / max(w - 1, 1)), int(y * 65535 / max(h - 1, 1))

    def click(self, x: int, y: int, button: str = "left", double: bool = False) -> None:
        down, up = _MOUSE_FLAGS[button]
        ax, ay = self._absolute(x, y)
        self._send(self._mouse(_MOUSEEVENTF_MOVE | _MOUSEEVENTF_ABSOLUTE, ax, ay))
        for _ in range(2 if double else 1):
            self._send(self._mouse(down), self._mouse(up))
        time.sleep(self.settle_s)

    def type_text(self, text: str, clear_first: bool = False, submit: bool = False) -> None:
        if clear_first:
            self.hotkey(["ctrl", "a"])
            self._send(self._key(VK["backspace"]), self._key(VK["backspace"], flags=_KEYEVENTF_KEYUP))
        events = []
        for ch in text:  # KEYEVENTF_UNICODE: keyboard-layout independent (äöüß, €)
            for unit in utf16_units(ch):
                events += [self._key(0, unit, _KEYEVENTF_UNICODE),
                           self._key(0, unit, _KEYEVENTF_UNICODE | _KEYEVENTF_KEYUP)]
        if events:
            self._send(*events)
        if submit:
            self._send(self._key(VK["enter"]), self._key(VK["enter"], flags=_KEYEVENTF_KEYUP))
        time.sleep(self.settle_s)

    def hotkey(self, keys: Sequence[str]) -> None:
        vks = [vk_for(k) for k in keys]
        self._send(*([self._key(v) for v in vks] + [self._key(v, flags=_KEYEVENTF_KEYUP) for v in reversed(vks)]))
        time.sleep(self.settle_s)

    def scroll(self, direction: str, amount: int = 3) -> None:
        flag = _MOUSEEVENTF_HWHEEL if direction in ("left", "right") else _MOUSEEVENTF_WHEEL
        sign = 1 if direction in ("up", "right") else -1
        self._send(self._mouse(flag, data=sign * _WHEEL_DELTA * max(1, amount)))
        time.sleep(self.settle_s)


# ----------------------------------------------------------------------------------------------------
# macOS: interface only (the Etc. app already writes via Apple Events / EventKit).
# ----------------------------------------------------------------------------------------------------
class MacOSUIDriver:
    GUIDANCE = ("MacOSUIDriver is a stub. Implement observe() with the Accessibility API "
                "(AXUIElementCreateApplication + kAXChildrenAttribute, role/title/position/size) and act with "
                "AXUIElementPerformAction(kAXPressAction) on the resolved element; prefer Apple Events / app "
                "scripting (Numbers, Reminders) over synthetic CGEvent clicks. Requires the Accessibility "
                "permission for the host app.")

    def _nope(self, *_a, **_k):
        raise NotImplementedError(self.GUIDANCE)

    observe = foreground_title = click = type_text = hotkey = scroll = _nope
