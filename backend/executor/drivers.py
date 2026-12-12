"""UI drivers: one small protocol, a deterministic mock, a real Windows driver and a macOS stub.

Drivers only *perform* actions. Deciding what to do (LLM) and whether it is allowed (SafetyGate) happen
in controller.py / safety.py. Element ids resolve to pixels from the latest UISnapshot (resolve_target).
"""
from __future__ import annotations

import ctypes
import json
import math
import os
import shutil
import subprocess
import sys
import time
from typing import Any, Dict, List, Optional, Sequence, Tuple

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
                         "TabItem", "Hyperlink", "TreeItem", "DataItem", "HeaderItem", "SplitButton",
                         "Document", "Text", "Slider", "Spinner"}
UIA_VALUE_ROLES = {"Edit", "ComboBox", "Document", "DataItem", "Text"}
WINDOWS_DOC_APPS = {
    "excel.exe": "Excel",
    "winword.exe": "Word",
    "acrobat.exe": "PDF",
    "acrord32.exe": "PDF",
    "sumatrapdf.exe": "PDF",
    "foxitpdfreader.exe": "PDF",
    "foxitreader.exe": "PDF",
    "pdfxcview.exe": "PDF",
    "soffice.bin": "LibreOffice",
}

_NATIVE_UIA_PS = r"""
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$hwnd = [IntPtr]::new([Int64]$args[0])
$maxDepth = [int]$args[1]
$maxNodes = [int]$args[2]
$root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
if ($null -eq $root) {
  @{ class_name = 'unknown'; nodes = @() } | ConvertTo-Json -Depth 4 -Compress
  exit 0
}
$walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
$valuePat = [System.Windows.Automation.ValuePattern]::Pattern
$queue = [System.Collections.Generic.Queue[object]]::new()
$first = $walker.GetFirstChild($root)
while ($null -ne $first) {
  $queue.Enqueue(@($first, 1))
  $first = $walker.GetNextSibling($first)
}
$nodes = [System.Collections.Generic.List[object]]::new()
$seen = 0
while ($queue.Count -gt 0 -and $nodes.Count -lt $maxNodes -and $seen -lt ($maxNodes * 8)) {
  $item = $queue.Dequeue()
  $el = $item[0]
  $depth = [int]$item[1]
  $seen++
  try {
    $cur = $el.Current
    $role = [string]$cur.ControlType.ProgrammaticName
    $rect = $cur.BoundingRectangle
    $off = [bool]$cur.IsOffscreen
    if (-not $off -and -not $rect.IsEmpty -and
        -not [double]::IsNaN($rect.Left) -and -not [double]::IsInfinity($rect.Left) -and
        -not [double]::IsNaN($rect.Top) -and -not [double]::IsInfinity($rect.Top) -and
        -not [double]::IsNaN($rect.Width) -and -not [double]::IsInfinity($rect.Width) -and
        -not [double]::IsNaN($rect.Height) -and -not [double]::IsInfinity($rect.Height) -and
        $rect.Width -gt 0 -and $rect.Height -gt 0) {
      $val = $null
      try {
        $pat = $null
        if ($el.TryGetCurrentPattern($valuePat, [ref]$pat) -and $null -ne $pat) {
          $val = [string]$pat.Current.Value
        }
      } catch {}
      $nodes.Add([ordered]@{
        role = $role
        name = [string]$cur.Name
        automation_id = [string]$cur.AutomationId
        bounds = @([int][Math]::Round($rect.Left), [int][Math]::Round($rect.Top),
                   [int][Math]::Round($rect.Width), [int][Math]::Round($rect.Height))
        enabled = [bool]$cur.IsEnabled
        value = $val
        focused = [bool]$cur.HasKeyboardFocus
        is_offscreen = $off
      })
    }
    if ($depth -lt $maxDepth) {
      $child = $walker.GetFirstChild($el)
      while ($null -ne $child) {
        $queue.Enqueue(@($child, $depth + 1))
        $child = $walker.GetNextSibling($child)
      }
    }
  } catch {}
}
$out = [ordered]@{ class_name = [string]$root.Current.ClassName; nodes = @($nodes.ToArray()) }
$out | ConvertTo-Json -Depth 5 -Compress
""".strip()


def normalize_uia_role(raw_role: str) -> str:
    """Normalize UIA role strings across uiautomation, pywinauto and .NET UIAutomationClient."""
    role = (raw_role or "").strip()
    if "." in role:
        role = role.rsplit(".", 1)[-1]
    if role.endswith("Control") and len(role) > len("Control"):
        role = role[: -len("Control")]
    return role


def classify_windows_app(process_name: str = "", window_title: str = "", class_name: str = "") -> str:
    """Map Windows process/title/class to a concise app name (Excel, Word, PDF, ...)."""
    proc = os.path.basename(process_name or "").strip().lower()
    title_low = (window_title or "").lower()
    if proc in WINDOWS_DOC_APPS:
        return WINDOWS_DOC_APPS[proc]
    if ".pdf" in title_low or "pdf viewer" in title_low or "adobe acrobat" in title_low:
        return "PDF"
    if ".xlsx" in title_low or ".xls" in title_low or " - excel" in title_low or class_name == "XLMAIN":
        return "Excel"
    if ".docx" in title_low or ".doc" in title_low or " - word" in title_low or class_name == "OpusApp":
        return "Word"
    if proc:
        return os.path.splitext(proc)[0]
    return class_name or "unknown"


def _clamp_bounds(raw_bounds: Any, screen_width: int, screen_height: int) -> Optional[Tuple[int, int, int, int]]:
    if isinstance(raw_bounds, dict):
        if "left" in raw_bounds and "right" in raw_bounds:
            x1, y1 = raw_bounds.get("left"), raw_bounds.get("top")
            x2, y2 = raw_bounds.get("right"), raw_bounds.get("bottom")
            if None in (x1, y1, x2, y2):
                return None
            vals = (float(x1), float(y1), float(x2) - float(x1), float(y2) - float(y1))
        else:
            vals = (float(raw_bounds.get("x", 0)), float(raw_bounds.get("y", 0)),
                    float(raw_bounds.get("w", 0)), float(raw_bounds.get("h", 0)))
    elif isinstance(raw_bounds, (list, tuple)) and len(raw_bounds) == 4:
        vals = tuple(float(v) for v in raw_bounds)  # type: ignore[assignment]
    else:
        return None
    if any(not math.isfinite(v) for v in vals):
        return None
    x, y, w, h = vals
    if w <= 0 or h <= 0 or screen_width <= 0 or screen_height <= 0:
        return None
    x1 = max(0, min(screen_width, int(round(x))))
    y1 = max(0, min(screen_height, int(round(y))))
    x2 = max(0, min(screen_width, int(round(x + w))))
    y2 = max(0, min(screen_height, int(round(y + h))))
    cw, ch = x2 - x1, y2 - y1
    if cw <= 0 or ch <= 0:
        return None
    return x1, y1, cw, ch


def normalize_uia_nodes(
    raw_nodes: Sequence[Dict[str, Any]],
    screen_width: int,
    screen_height: int,
    max_elements: int = 120,
) -> List[UIElement]:
    """Filter, clamp, deduplicate, and deterministically order raw Windows UIA nodes into [e1..eN]."""
    candidates: List[Tuple[Tuple[int, int, int, int, str, str, str], Dict[str, Any]]] = []
    seen = set()
    for node in raw_nodes:
        if node.get("is_offscreen"):
            continue
        role = normalize_uia_role(str(node.get("role") or node.get("control_type") or ""))
        if role not in UIA_INTERACTIVE_ROLES:
            continue
        bounds = _clamp_bounds(node.get("bounds"), screen_width, screen_height)
        if bounds is None:
            continue
        name = " ".join(str(node.get("name") or "").split())
        auto_id = " ".join(str(node.get("automation_id") or "").split())
        label = name or auto_id
        raw_val = node.get("value")
        value = None if raw_val in (None, "") else str(raw_val)
        if role == "Text" and not label and value is None:
            continue
        dedup_key = (role, label, bounds)
        if dedup_key in seen:
            continue
        seen.add(dedup_key)
        x, y, _w, _h = bounds
        sort_key = (y // 8, x // 8, y, x, role, label.lower(), auto_id.lower())
        candidates.append((sort_key, {
            "role": role,
            "name": label,
            "bounds": bounds,
            "enabled": bool(node.get("enabled", True)),
            "value": value,
            "focused": bool(node.get("focused", False)),
        }))
    candidates.sort(key=lambda item: item[0])
    out: List[UIElement] = []
    for idx, (_key, item) in enumerate(candidates[:max_elements], start=1):
        out.append(UIElement(
            id=f"e{idx}",
            role=item["role"],
            name=item["name"],
            bounds=item["bounds"],
            enabled=item["enabled"],
            value=item["value"],
            focused=item["focused"],
        ))
    return out


def parse_native_uia_payload(
    raw_json: str,
    screen_width: int,
    screen_height: int,
    max_elements: int = 120,
) -> Tuple[str, List[UIElement]]:
    """Parse JSON emitted by the built-in Windows UIAutomationClient bridge into UIElements."""
    payload = json.loads((raw_json or "").strip() or "{}")
    if not isinstance(payload, dict):
        return "unknown", []
    class_name = str(payload.get("class_name") or "unknown")
    nodes = payload.get("nodes") or []
    if isinstance(nodes, dict):
        nodes = [nodes]
    if not isinstance(nodes, list):
        nodes = []
    return class_name, normalize_uia_nodes(nodes, screen_width, screen_height, max_elements=max_elements)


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
    """Real Windows driver: live UIA tree + ctypes SendInput for Excel, Word, PDF and general windows.

    Backend priority:
      1. `uiautomation` (if installed)
      2. `pywinauto` (if installed)
      3. `native-uia` (built-in Windows .NET UIAutomationClient bridge, zero pip dependencies)
      4. `window-only` (graceful fallback to coordinate clicks if UIA is unavailable or fails)

    observe(): foreground window title + detected app + screen size + deterministically numbered UIA
    elements [e1..eN]. Coordinates always stay in physical screen pixels aligned with SendInput.
    """

    def __init__(
        self,
        max_elements: int = 120,
        max_depth: int = 12,
        settle_s: float = 0.25,
        backend: Optional[str] = None,
        uia_timeout_s: float = 4.0,
    ) -> None:
        if not sys.platform.startswith("win"):
            raise RuntimeError("WindowsUIDriver only runs on Windows; use MockUIDriver elsewhere")
        self.user32 = ctypes.windll.user32  # type: ignore[attr-defined]
        self.kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
        self._enable_dpi_awareness()
        self.max_elements, self.max_depth, self.settle_s = max_elements, max_depth, settle_s
        self.uia_timeout_s = uia_timeout_s
        self.backend = backend or self._detect_backend()
        self.last_uia_error: Optional[str] = None
        self._setup_sendinput()

    def _enable_dpi_awareness(self) -> None:
        try:
            # DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 (-4): physical pixels match UIA rects
            self.user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
            return
        except Exception:  # pragma: no cover
            pass
        try:
            self.user32.SetProcessDPIAware()
        except Exception:  # pragma: no cover
            pass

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
            pass
        if shutil.which("powershell") or shutil.which("pwsh"):
            return "native-uia"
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

    def foreground_hwnd(self) -> int:
        return int(self.user32.GetForegroundWindow())

    def window_title(self, hwnd: int) -> str:
        if not hwnd:
            return ""
        n = self.user32.GetWindowTextLengthW(hwnd)
        buf = ctypes.create_unicode_buffer(n + 1)
        self.user32.GetWindowTextW(hwnd, buf, n + 1)
        return buf.value

    def foreground_title(self) -> str:
        return self.window_title(self.foreground_hwnd())

    def foreground_process_name(self, hwnd: Optional[int] = None) -> str:
        from ctypes import wintypes
        target = self.foreground_hwnd() if hwnd is None else hwnd
        if not target:
            return ""
        pid = wintypes.DWORD(0)
        self.user32.GetWindowThreadProcessId(target, ctypes.byref(pid))
        if not pid.value:
            return ""
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        handle = self.kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
        if not handle:
            return ""
        try:
            size = wintypes.DWORD(1024)
            buf = ctypes.create_unicode_buffer(size.value)
            ok = self.kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size))
            return os.path.basename(buf.value) if ok else ""
        finally:
            self.kernel32.CloseHandle(handle)

    def focus_window(self, hwnd: int) -> bool:
        """Bring a known window handle to the foreground (used by live smoke checks)."""
        if not hwnd:
            return False
        SW_RESTORE = 9
        if self.user32.IsIconic(hwnd):
            self.user32.ShowWindow(hwnd, SW_RESTORE)
        ok = bool(self.user32.SetForegroundWindow(hwnd))
        time.sleep(min(self.settle_s, 0.2))
        return ok or self.foreground_hwnd() == hwnd

    def observe(self) -> UISnapshot:
        width, height = self.screen_size()
        hwnd = self.foreground_hwnd()
        title = self.window_title(hwnd)
        proc = self.foreground_process_name(hwnd)
        elements: List[UIElement] = []
        class_name = ""
        self.last_uia_error = None
        try:
            if self.backend == "uiautomation":
                class_name, elements = self._uia_elements_uiautomation(width, height)
            elif self.backend == "pywinauto":
                class_name, elements = self._uia_elements_pywinauto(hwnd, width, height)
            elif self.backend == "native-uia":
                class_name, elements = self._uia_elements_native(hwnd, width, height)
        except Exception as exc:  # UIA can throw on exotic windows: degrade to window-only + coordinates
            self.last_uia_error = str(exc)
            elements = []
        app = classify_windows_app(proc, title, class_name)
        return UISnapshot(title, app, width, height, tuple(elements))

    def _uia_elements_uiautomation(self, width: int, height: int) -> Tuple[str, List[UIElement]]:
        import uiautomation as auto  # type: ignore
        root = auto.GetForegroundControl()
        raw_nodes: List[Dict[str, Any]] = []
        limit = self.max_elements * 4
        for ctrl, _depth in auto.WalkControl(root, includeTop=False, maxDepth=self.max_depth):
            if len(raw_nodes) >= limit:
                break
            role = normalize_uia_role(getattr(ctrl, "ControlTypeName", ""))
            if role not in UIA_INTERACTIVE_ROLES:
                continue
            r = ctrl.BoundingRectangle
            value = None
            if role in UIA_VALUE_ROLES:
                try:
                    value = ctrl.GetValuePattern().Value
                except Exception:
                    pass
            raw_nodes.append({
                "role": role,
                "name": getattr(ctrl, "Name", "") or "",
                "automation_id": getattr(ctrl, "AutomationId", "") or "",
                "bounds": (r.left, r.top, r.width(), r.height()),
                "enabled": bool(getattr(ctrl, "IsEnabled", True)),
                "value": value,
                "focused": bool(getattr(ctrl, "HasKeyboardFocus", False)),
                "is_offscreen": bool(getattr(ctrl, "IsOffscreen", False)),
            })
        return str(getattr(root, "ClassName", "") or ""), normalize_uia_nodes(raw_nodes, width, height, self.max_elements)

    def _uia_elements_pywinauto(self, hwnd: int, width: int, height: int) -> Tuple[str, List[UIElement]]:
        from pywinauto import Desktop  # type: ignore
        win = Desktop(backend="uia").window(handle=hwnd)
        raw_nodes: List[Dict[str, Any]] = []
        limit = self.max_elements * 4
        for w in win.descendants():
            if len(raw_nodes) >= limit:
                break
            info = w.element_info
            role = normalize_uia_role(getattr(info, "control_type", "") or "")
            if role not in UIA_INTERACTIVE_ROLES:
                continue
            r = info.rectangle
            value = None
            if role in UIA_VALUE_ROLES:
                try:
                    value = w.iface_value.CurrentValue
                except Exception:
                    pass
            focused = False
            try:
                focused = bool(w.has_keyboard_focus())
            except Exception:
                pass
            raw_nodes.append({
                "role": role,
                "name": getattr(info, "name", "") or "",
                "automation_id": getattr(info, "automation_id", "") or "",
                "bounds": (r.left, r.top, r.width(), r.height()),
                "enabled": bool(getattr(info, "enabled", True)),
                "value": value,
                "focused": focused,
                "is_offscreen": bool(getattr(info, "is_offscreen", False)),
            })
        return str(getattr(win.element_info, "class_name", "") or ""), normalize_uia_nodes(
            raw_nodes, width, height, self.max_elements)

    def _uia_elements_native(self, hwnd: int, width: int, height: int) -> Tuple[str, List[UIElement]]:
        if not hwnd:
            return "", []
        shell = shutil.which("powershell") or shutil.which("pwsh")
        if not shell:
            return "", []
        cmd = f"& {{ {_NATIVE_UIA_PS} }} {int(hwnd)} {int(self.max_depth)} {int(self.max_elements * 4)}"
        proc = subprocess.run(
            [shell, "-NoProfile", "-NonInteractive", "-MTA", "-Command", cmd],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=self.uia_timeout_s,
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError((proc.stderr or proc.stdout or f"exit {proc.returncode}").strip())
        return parse_native_uia_payload(proc.stdout, width, height, max_elements=self.max_elements)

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
