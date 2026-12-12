"""Set-of-Mark visual grounding: an opt-in fallback when the OS accessibility tree cannot read a window.

Some windows give UIA / AX nothing usable: a scanned PDF (one opaque page image), a canvas-drawn app, a
remote-desktop frame. For those, a screen parser in the style of microsoft/OmniParser turns a screenshot into
boxes ("Set-of-Mark"). This module maps those boxes into the SAME `UISnapshot` the LLM click executor already
uses, numbered v1..vN, so the model keeps the one `ui_click(target_id=...)` tool and `SafetyGate` checks the
result exactly like an accessibility element (risky labels such as "Send" or "Bezahlen" still need approval).

Rules this module keeps:
- Opt-in only. `VisionFallbackDriver(enabled=False)` (the default) never captures the screen. It also stays off
  while the accessibility snapshot has usable elements; document APIs (#150) run before any UI driver at all.
- Code resolves pixels, never the model: detector boxes in any common format are normalized, mapped from
  screenshot pixels to screen pixels (window offset + DPI scale), clipped to the screen and deduplicated.
- Screenshots stay local and short-lived: they live only inside `observe()`, are never written, logged or kept
  on the snapshot, and the only network detector accepts loopback URLs (a parser running on this machine).
"""
from __future__ import annotations

import base64
import json
import os
import urllib.request
from dataclasses import dataclass
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple

from ..recall.llm import is_loopback_url
from .models import UIElement, UISnapshot

Box = Tuple[float, float, float, float]
PixelRect = Tuple[int, int, int, int]  # x, y, w, h in screen pixels (UIElement.bounds)

BOX_FORMATS = ("xyxy_norm", "xyxy_px", "xywh_px", "cxcywh_norm")
OPT_IN_ENV = "ETC_VISION_GROUNDING"
VISION_ID_PREFIX = "v"
# Roles the model already knows from UIA; detector kinds map onto them.
_ROLE_BY_KIND = {"text": "Text", "icon": "Icon", "button": "Button", "input": "Edit", "edit": "Edit",
                 "checkbox": "CheckBox", "link": "Hyperlink", "image": "Image"}
_CONTROL_CHARS = {i: " " for i in list(range(0, 32)) + [127]}


@dataclass(frozen=True)
class Detection:
    """One box from a screen parser, still in the detector's own coordinate format."""
    box: Box
    kind: str = "icon"            # text | icon | button | input | ...
    label: str = ""               # OCR text or icon caption (untrusted screen data)
    confidence: float = 1.0
    interactable: bool = True


@dataclass(frozen=True)
class Screenshot:
    """Ephemeral pixels of one capture. `region` is where the image sits on the screen, in screen pixels;
    the image may be larger than the region (HiDPI capture), which the scale factor in to_screen_rect absorbs."""
    width: int
    height: int
    region: PixelRect
    data: bytes = b""             # e.g. PNG bytes for a local parser; never stored past observe()


Detector = Callable[[Screenshot], Sequence[Detection]]
CaptureFn = Callable[[], Optional[Screenshot]]


# ---------------------------------------------------------------------------------------------- geometry
def normalize_box(box: Sequence[float], fmt: str, image_w: int, image_h: int) -> Box:
    """Any supported detector box -> (x1, y1, x2, y2) as fractions 0..1 of the image, clamped and ordered."""
    if fmt not in BOX_FORMATS:
        raise ValueError(f"unknown box format {fmt!r}; use one of {BOX_FORMATS}")
    if len(box) != 4 or image_w <= 0 or image_h <= 0:
        raise ValueError("box needs 4 numbers and a non-empty image")
    a, b, c, d = (float(v) for v in box)
    if fmt == "xyxy_px":
        a, b, c, d = a / image_w, b / image_h, c / image_w, d / image_h
    elif fmt == "xywh_px":
        a, b, c, d = a / image_w, b / image_h, (a + c) / image_w, (b + d) / image_h
    elif fmt == "cxcywh_norm":
        a, b, c, d = a - c / 2, b - d / 2, a + c / 2, b + d / 2
    x1, x2 = sorted((_clamp01(a), _clamp01(c)))
    y1, y2 = sorted((_clamp01(b), _clamp01(d)))
    return x1, y1, x2, y2


def to_screen_rect(norm: Box, region: PixelRect) -> PixelRect:
    """Normalized image box -> integer screen rect inside `region` (window origin + size in screen pixels)."""
    rx, ry, rw, rh = region
    left, top = rx + round(norm[0] * rw), ry + round(norm[1] * rh)
    right, bottom = rx + round(norm[2] * rw), ry + round(norm[3] * rh)
    return left, top, max(0, right - left), max(0, bottom - top)


def clip_rect(rect: PixelRect, screen_w: int, screen_h: int) -> Optional[PixelRect]:
    """Cut a rect to the visible screen; None when nothing of it is on screen."""
    x, y, w, h = rect
    x1, y1 = max(0, x), max(0, y)
    x2, y2 = min(screen_w, x + w), min(screen_h, y + h)
    if x2 <= x1 or y2 <= y1:
        return None
    return x1, y1, x2 - x1, y2 - y1


def iou(a: PixelRect, b: PixelRect) -> float:
    ix = max(0, min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0]))
    iy = max(0, min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1]))
    inter = ix * iy
    union = a[2] * a[3] + b[2] * b[3] - inter
    return inter / union if union > 0 else 0.0


def reading_order(rects: Sequence[PixelRect]) -> List[int]:
    """Indices sorted top-to-bottom in rows, then left-to-right, so ids stay stable when boxes jitter a pixel."""
    if not rects:
        return []
    heights = sorted(r[3] for r in rects)
    tol = max(4, heights[len(heights) // 2] // 2)
    order = sorted(range(len(rects)), key=lambda i: (rects[i][1] + rects[i][3] / 2, rects[i][0]))
    rows: List[List[int]] = []
    row_y = None
    for i in order:
        cy = rects[i][1] + rects[i][3] / 2
        if row_y is None or cy - row_y > tol:
            rows.append([])
            row_y = cy
        rows[-1].append(i)
    return [i for row in rows for i in sorted(row, key=lambda j: rects[j][0])]


# ----------------------------------------------------------------------------------- detections -> UI
def detections_to_elements(detections: Iterable[Detection], screenshot: Screenshot, screen_w: int, screen_h: int,
                           box_format: str = "xyxy_norm", min_confidence: float = 0.3, min_side_px: int = 4,
                           dedupe_iou: float = 0.6, max_elements: int = 80,
                           avoid: Sequence[PixelRect] = ()) -> Tuple[UIElement, ...]:
    """Filter, map and number detector boxes as UIElements v1..vN (reading order).

    Keeps static text that carries a label (a scanned PDF is mostly text); drops: unlabelled static boxes,
    low confidence, off-screen, tiny, duplicates (keeps the more confident box) and
    boxes that overlap an existing accessibility element in `avoid` (UIA stays the source of truth there)."""
    kept: List[Tuple[PixelRect, Detection]] = []
    ranked = sorted((d for d in detections
                     if (d.interactable or d.label.strip()) and d.confidence >= min_confidence),
                    key=lambda d: d.confidence, reverse=True)
    for det in ranked:
        try:
            norm = normalize_box(det.box, box_format, screenshot.width, screenshot.height)
        except ValueError:
            continue
        rect = clip_rect(to_screen_rect(norm, screenshot.region), screen_w, screen_h)
        if rect is None or rect[2] < min_side_px or rect[3] < min_side_px:
            continue
        if any(iou(rect, other) >= dedupe_iou for other, _ in kept):
            continue
        if any(iou(rect, other) >= dedupe_iou for other in avoid):
            continue
        kept.append((rect, det))
        if len(kept) >= max_elements:
            break
    order = reading_order([r for r, _ in kept])
    return tuple(UIElement(f"{VISION_ID_PREFIX}{n}", _role(kept[i][1]), _clean_label(kept[i][1].label), kept[i][0])
                 for n, i in enumerate(order, start=1))


def ground_snapshot(base: UISnapshot, screenshot: Screenshot, detections: Iterable[Detection],
                    **options: Any) -> UISnapshot:
    """Base accessibility snapshot + vision elements. Usable UIA elements are kept (with their e-ids);
    vision boxes fill only the parts UIA could not read."""
    keep = tuple(e for e in base.elements if _usable(e))
    vision = detections_to_elements(detections, screenshot, base.width, base.height,
                                    avoid=[e.bounds for e in keep], **options)
    return UISnapshot(base.window_title, base.app_name, base.width, base.height, keep + vision, base.timestamp_ms)


def needs_grounding(snapshot: UISnapshot, min_usable: int = 1) -> bool:
    """True when accessibility gave fewer than `min_usable` usable elements (named, enabled, visible)."""
    return sum(1 for e in snapshot.elements if _usable(e)) < min_usable


def _usable(el: UIElement) -> bool:
    return el.enabled and bool(el.name.strip()) and el.bounds[2] > 0 and el.bounds[3] > 0


def _role(det: Detection) -> str:
    return _ROLE_BY_KIND.get(det.kind.lower(), "Icon")


def _clean_label(text: str, n: int = 120) -> str:
    text = " ".join(str(text or "").translate(_CONTROL_CHARS).split())
    return text[:n]


def _clamp01(v: float) -> float:
    return 0.0 if v < 0 else 1.0 if v > 1 else v


# ---------------------------------------------------------------------------------------- detectors
def omniparser_items_to_detections(items: Any) -> List[Detection]:
    """OmniParser `parsed_content_list` (bbox = normalized x1,y1,x2,y2) -> Detections. Bad items are skipped."""
    out: List[Detection] = []
    for item in items if isinstance(items, list) else []:
        if not isinstance(item, dict):
            continue
        bbox = item.get("bbox")
        if not (isinstance(bbox, (list, tuple)) and len(bbox) == 4
                and all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in bbox)):
            continue
        conf = item.get("confidence", item.get("score", 1.0))
        out.append(Detection(tuple(float(v) for v in bbox), str(item.get("type") or "icon"),
                             str(item.get("content") or ""),
                             float(conf) if isinstance(conf, (int, float)) and not isinstance(conf, bool) else 1.0,
                             bool(item.get("interactivity", True))))
    return out


class StaticDetector:
    """Replays fixed detections: tests, MOCK_MODE demos, and recorded parser output."""

    def __init__(self, detections: Sequence[Detection]) -> None:
        self.detections = list(detections)
        self.calls = 0

    def __call__(self, _shot: Screenshot) -> Sequence[Detection]:
        self.calls += 1
        return list(self.detections)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args: Any, **kwargs: Any) -> None:  # the local parser must not send us elsewhere
        return None


class LocalOmniParserDetector:
    """Calls an OmniParser server running on THIS machine (`omniparserserver`, POST /parse/ with base64_image).
    Non-loopback URLs are refused, so a screenshot never leaves the computer."""

    def __init__(self, url: str = "http://127.0.0.1:8000/parse/", timeout: float = 20.0) -> None:
        if not is_loopback_url(url):
            raise ValueError("the screen parser URL must be loopback (127.0.0.1, localhost or [::1])")
        self.url, self.timeout = url, timeout

    def __call__(self, shot: Screenshot) -> Sequence[Detection]:
        body = json.dumps({"base64_image": base64.b64encode(shot.data).decode("ascii")}).encode("utf-8")
        req = urllib.request.Request(self.url, data=body, method="POST",
                                     headers={"Content-Type": "application/json", "Accept": "application/json"})
        with urllib.request.build_opener(_NoRedirect).open(req, timeout=self.timeout) as resp:
            payload = json.loads(resp.read(20_000_000).decode("utf-8"))
        return omniparser_items_to_detections(payload.get("parsed_content_list") if isinstance(payload, dict)
                                              else None)


# ------------------------------------------------------------------------------------------- driver
def vision_opted_in(env: Optional[Dict[str, str]] = None) -> bool:
    return (env if env is not None else os.environ).get(OPT_IN_ENV, "").strip().lower() in ("1", "true", "yes", "on")


class VisionFallbackDriver:
    """Wraps any UIDriver. observe() returns the accessibility snapshot unchanged, unless vision grounding is
    enabled AND that snapshot has no usable elements; then it adds Set-of-Mark elements v1..vN.
    Every action (click/type/hotkey/scroll) goes to the wrapped driver; resolution and gating are unchanged."""

    def __init__(self, base: Any, capture: CaptureFn, detector: Detector, enabled: Optional[bool] = None,
                 min_usable: int = 1, **ground_options: Any) -> None:
        self.base = base
        self.capture = capture
        self.detector = detector
        self.enabled = vision_opted_in() if enabled is None else bool(enabled)
        self.min_usable = min_usable
        self.ground_options = ground_options
        self.last_source = "accessibility"   # accessibility | vision | vision-unavailable (for traces, no pixels)

    def observe(self) -> UISnapshot:
        snap = self.base.observe()
        if not self.enabled or not needs_grounding(snap, self.min_usable):
            self.last_source = "accessibility"
            return snap
        try:
            shot = self.capture()
            if shot is None:
                self.last_source = "vision-unavailable"
                return snap
            detections = list(self.detector(shot))
            grounded = ground_snapshot(snap, shot, detections, **self.ground_options)
        except Exception:  # a missing or crashing parser degrades to the plain snapshot (x,y fallback)
            self.last_source = "vision-unavailable"
            return snap
        finally:
            shot = None  # noqa: F841  drop the pixels: nothing below this line may keep them
        self.last_source = "vision"
        return grounded

    def foreground_title(self) -> str:
        return self.base.foreground_title()

    def click(self, x: int, y: int, button: str = "left", double: bool = False) -> None:
        self.base.click(x, y, button, double)

    def type_text(self, text: str, clear_first: bool = False, submit: bool = False) -> None:
        self.base.type_text(text, clear_first, submit)

    def hotkey(self, keys: Sequence[str]) -> None:
        self.base.hotkey(keys)

    def scroll(self, direction: str, amount: int = 3) -> None:
        self.base.scroll(direction, amount)
