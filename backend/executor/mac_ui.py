"""macOS alternative for the UI executor (#164): real driver + on-device vision grounding, no model download.

- `MacUIDriver`: the `UIDriver` protocol on a Mac. observe() reads the frontmost window through Accessibility
  (AX roles mapped to the UIA names the model already knows: Button, Edit, Text...); click/type/hotkey/scroll
  post CGEvents. Coordinates are global display points; the main display is the gated screen.
- `AppleVisionDetector` + `mac_window_capture`: the Set-of-Mark fallback without OmniParser. Apple's Vision
  framework OCRs the window region inside the helper process; only boxes and text come back, never pixels.
- `mac_vision_driver()`: both, wrapped in `VisionFallbackDriver` (still opt-in: `ETC_VISION_GROUNDING=1`).

The Swift side is `mac_ui_helper.swift`, compiled once with `xcrun swiftc` into ~/Library/Caches (keyed by the
source hash). Permissions are the host app's (Terminal, the Etc. app...): Accessibility for AX + input, Screen
Recording for OCR of the screen. Missing ones raise `MacHelperError` with a code; the vision driver then degrades.

Try it:  python3 -m backend.executor.mac_ui observe [--vision]   |   python3 -m backend.executor.mac_ui ocr FILE
"""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

from .models import RiskLevel, UIAction, UIElement, UISnapshot
from .safety import GateDecision, SafetyGate
from .vision_grounding import Detection, Screenshot, VisionFallbackDriver, omniparser_items_to_detections

HELPER_SOURCE = Path(__file__).with_name("mac_ui_helper.swift")
RunFn = Callable[[Sequence[str]], Dict[str, Any]]

# Mac shortcuts that close, quit, delete or send without a visible target (SafetyGate knows the Windows ones).
MAC_REVIEW_HOTKEYS = ({"cmd", "w"}, {"cmd", "q"}, {"cmd", "backspace"}, {"cmd", "delete"},
                      {"cmd", "shift", "backspace"}, {"cmd", "enter"}, {"cmd", "alt", "esc"},
                      {"cmd", "shift", "q"}, {"cmd", "d"})
_KEY_ALIASES = {"command": "cmd", "meta": "cmd", "option": "alt", "control": "ctrl", "return": "enter",
                "escape": "esc", "del": "delete"}


class MacHelperError(RuntimeError):
    def __init__(self, message: str, code: str = "error") -> None:
        super().__init__(message)
        self.code = code


def _cache_dir() -> Path:
    base = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / "Library" / "Caches")
    return base / "etc-executor"


def build_helper(source: Path = HELPER_SOURCE, cache: Optional[Path] = None) -> Path:
    """Compile the Swift helper once per source version; returns the binary path."""
    if sys.platform != "darwin":
        raise MacHelperError("the Mac helper only runs on macOS", "platform")
    digest = hashlib.sha256(source.read_bytes()).hexdigest()[:12]
    out_dir = cache or _cache_dir()
    binary = out_dir / f"mac_ui_helper-{digest}"
    if binary.exists():
        return binary
    out_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = binary.with_suffix(".tmp")
    try:
        proc = subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "5", "-o", str(tmp), str(source)],
                              capture_output=True, text=True, timeout=300)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise MacHelperError(f"cannot compile the Mac helper (Xcode command line tools?): {exc}", "build") from exc
    if proc.returncode != 0:
        raise MacHelperError("Mac helper failed to compile:\n" + proc.stderr[-2000:], "build")
    os.replace(tmp, binary)  # atomic: a parallel caller never runs a half-written binary
    return binary


def helper_runner(timeout: float = 60.0) -> RunFn:
    """First run of a fresh binary can take ~10 s (macOS first-launch checks, Vision model load)."""
    binary: List[Path] = []

    def run(args: Sequence[str]) -> Dict[str, Any]:
        if not binary:
            binary.append(build_helper())
        try:
            proc = subprocess.run([str(binary[0]), *args], capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            raise MacHelperError(f"Mac helper timed out on {args[0]}", "timeout") from exc
        return parse_helper_output(proc.stdout, proc.returncode)

    return run


def parse_helper_output(stdout: str, returncode: int = 0) -> Dict[str, Any]:
    try:
        data = json.loads((stdout or "").strip().splitlines()[-1])
    except (ValueError, IndexError) as exc:
        raise MacHelperError(f"Mac helper gave no JSON (exit {returncode})", "protocol") from exc
    if not isinstance(data, dict):
        raise MacHelperError("Mac helper JSON is not an object", "protocol")
    if "error" in data or returncode != 0:
        raise MacHelperError(str(data.get("error") or f"exit {returncode}"), str(data.get("code") or "error"))
    return data


def _rect(value: Any) -> Tuple[int, int, int, int]:
    if isinstance(value, (list, tuple)) and len(value) == 4 and all(isinstance(v, (int, float)) for v in value):
        return tuple(int(v) for v in value)  # type: ignore[return-value]
    return (0, 0, 0, 0)


def snapshot_from_observe(data: Dict[str, Any]) -> Tuple[UISnapshot, Tuple[int, int, int, int]]:
    """Helper `observe` JSON -> (UISnapshot with e1..eN, window rect). Elements off the main screen are dropped
    so every id the model sees passes the SafetyGate bounds check."""
    screen = data.get("screen") if isinstance(data.get("screen"), list) else [0, 0]
    width, height = int(screen[0]), int(screen[1])
    out: List[UIElement] = []
    for item in data.get("elements") or []:
        if not isinstance(item, dict):
            continue
        x, y, w, h = _rect(item.get("bounds"))
        cx, cy = x + w // 2, y + h // 2
        if w <= 0 or h <= 0 or not (0 <= cx < width and 0 <= cy < height):
            continue
        value = item.get("value")
        out.append(UIElement(f"e{len(out) + 1}", str(item.get("role") or "Unknown"), str(item.get("name") or ""),
                             (x, y, w, h), bool(item.get("enabled", True)),
                             str(value) if value not in (None, "") else None, bool(item.get("focused", False))))
    snap = UISnapshot(str(data.get("title") or ""), str(data.get("app") or "unknown"), width, height, tuple(out))
    return snap, _rect(data.get("window"))


class MacUIDriver:
    """UIDriver for macOS through the Swift helper (Accessibility tree + CGEvent input)."""

    def __init__(self, run: Optional[RunFn] = None, max_elements: int = 120) -> None:
        self.run = run or helper_runner()
        self.max_elements = max_elements
        self.window: Tuple[int, int, int, int] = (0, 0, 0, 0)
        self.ax_trusted = False

    def observe(self) -> UISnapshot:
        data = self.run(["observe", str(self.max_elements)])
        snap, self.window = snapshot_from_observe(data)
        self.ax_trusted = bool(data.get("ax_trusted"))
        return snap

    def foreground_title(self) -> str:
        return str(self.run(["front"]).get("title") or "")

    def click(self, x: int, y: int, button: str = "left", double: bool = False) -> None:
        self.run(["click", str(int(x)), str(int(y)), "right" if button == "right" else "left", "2" if double else "1"])

    def type_text(self, text: str, clear_first: bool = False, submit: bool = False) -> None:
        self.run(["type", text] + (["clear"] if clear_first else []) + (["submit"] if submit else []))

    def hotkey(self, keys: Sequence[str]) -> None:
        self.run(["hotkey", "+".join(_norm_key(k) for k in keys)])

    def scroll(self, direction: str, amount: int = 3) -> None:
        self.run(["scroll", direction, str(int(amount))])


def mac_window_capture(driver: MacUIDriver) -> Callable[[], Optional[Screenshot]]:
    """Capture fn for VisionFallbackDriver: the last observed window, clipped to the main screen. The pixels are
    taken and read inside the helper (AppleVisionDetector), so this Screenshot carries only the region."""

    def capture() -> Optional[Screenshot]:
        x, y, w, h = driver.window
        if w <= 0 or h <= 0:
            return None
        return Screenshot(w, h, (x, y, w, h))

    return capture


class AppleVisionDetector:
    """On-device OCR (Apple Vision) of a screen region -> text Detections in normalized xyxy (OmniParser format).
    Text only: icons without a label are not found; that is the trade for needing no model download."""

    def __init__(self, run: Optional[RunFn] = None) -> None:
        self.run = run or helper_runner()

    def __call__(self, shot: Screenshot) -> Sequence[Detection]:
        x, y, w, h = shot.region
        data = self.run(["ocr-screen", str(x), str(y), str(w), str(h)])
        return omniparser_items_to_detections(data.get("items"))


def ocr_file(path: str, run: Optional[RunFn] = None) -> List[Detection]:
    """OCR an image or PDF (first page) on disk, e.g. a scanned invoice. Boxes are normalized to the page."""
    data = (run or helper_runner())(["ocr-file", str(path)])
    return omniparser_items_to_detections(data.get("items"))


def mac_vision_driver(enabled: Optional[bool] = None, run: Optional[RunFn] = None, **options: Any
                      ) -> VisionFallbackDriver:
    run = run or helper_runner()
    base = MacUIDriver(run)
    return VisionFallbackDriver(base, mac_window_capture(base), AppleVisionDetector(run), enabled=enabled, **options)


class MacSafetyGate(SafetyGate):
    """SafetyGate plus the Mac shortcuts (Cmd+W/Q/Delete/Enter...) that the Windows-oriented list misses."""

    def check(self, action: UIAction, snapshot: UISnapshot, step_index: int,
              current_title: Optional[str] = None) -> GateDecision:
        decision = super().check(action, snapshot, step_index, current_title)
        if decision.risk is RiskLevel.SAFE and action.kind == "hotkey":
            keys = {_norm_key(k) for k in action.keys}
            if any(keys == combo for combo in MAC_REVIEW_HOTKEYS):
                return GateDecision(RiskLevel.REVIEW, f"hotkey {'+'.join(action.keys)} may close/quit/delete/send")
        return decision


def _norm_key(key: str) -> str:
    k = str(key).strip().lower()
    return _KEY_ALIASES.get(k, k)


def _main(argv: Sequence[str]) -> int:
    if len(argv) >= 2 and argv[0] == "ocr":
        for d in ocr_file(argv[1]):
            print(f"{d.confidence:.2f} {tuple(round(v, 3) for v in d.box)} {d.label}")
        return 0
    if argv and argv[0] == "observe":
        drv = mac_vision_driver(enabled=True) if "--vision" in argv else MacUIDriver()
        print(drv.observe().to_prompt_text())
        src = getattr(drv, "last_source", "accessibility")
        trusted = getattr(getattr(drv, "base", drv), "ax_trusted", None)
        print(f"\n(source={src}, accessibility_trusted={trusted})", file=sys.stderr)
        return 0
    print(__doc__.strip().splitlines()[-1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(_main(sys.argv[1:]))
    except MacHelperError as exc:
        print(f"error ({exc.code}): {exc}", file=sys.stderr)
        sys.exit(1)
