"""Typed data for the LLM-steerable UI executor (stdlib only, Python 3.9+).

The LLM never guesses pixels: it sees a numbered element list (UISnapshot.to_prompt_text) and answers with
a UIAction that names an element id (e.g. "e3"). Coordinates are resolved by code from the snapshot.
"""
from __future__ import annotations

import hashlib
import json
import time
from dataclasses import asdict, dataclass, field
from enum import Enum
from typing import Optional, Tuple

ACTION_KINDS = ("click", "double_click", "right_click", "type", "hotkey", "scroll", "wait", "done")
POINTER_KINDS = ("click", "double_click", "right_click")


class RiskLevel(str, Enum):
    SAFE = "safe"
    REVIEW = "review"
    BLOCKED = "blocked"


@dataclass(frozen=True)
class UIElement:
    id: str
    role: str
    name: str
    bounds: Tuple[int, int, int, int] = (0, 0, 0, 0)  # x, y, w, h in screen pixels
    enabled: bool = True
    value: Optional[str] = None
    focused: bool = False

    @property
    def center(self) -> Tuple[int, int]:
        x, y, w, h = self.bounds
        return x + w // 2, y + h // 2

    def to_prompt_line(self) -> str:
        x, y, w, h = self.bounds
        line = f'[{self.id}] {self.role} "{_clip(self.name, 60)}" @({x},{y},{w},{h})'
        if self.value not in (None, ""):
            line += f' value="{_clip(str(self.value), 40)}"'
        if not self.enabled:
            line += " disabled"
        if self.focused:
            line += " focused"
        return line


@dataclass(frozen=True)
class UISnapshot:
    window_title: str
    app_name: str
    width: int
    height: int
    elements: Tuple[UIElement, ...] = ()
    timestamp_ms: int = field(default_factory=lambda: int(time.time() * 1000))

    def element(self, element_id: str) -> Optional[UIElement]:
        for el in self.elements:
            if el.id == element_id:
                return el
        return None

    def to_prompt_text(self, max_elements: int = 80) -> str:
        """Compact, numbered element list an LLM (e.g. qwen2.5:7b) can pick targets from."""
        head = f'Window: "{_clip(self.window_title, 80)}" app={self.app_name} screen={self.width}x{self.height}'
        lines = [head, "Elements (use the [id] as target_id; never invent coordinates):"]
        lines += [el.to_prompt_line() for el in self.elements[:max_elements]]
        if len(self.elements) > max_elements:
            lines.append(f"... {len(self.elements) - max_elements} more elements omitted")
        if not self.elements:
            lines.append("(no element tree available; coordinates x,y allowed inside the screen)")
        return "\n".join(lines)

    def state_hash(self) -> str:
        """Hash of what the user could see (title + elements); timestamp excluded so equal UIs hash equal."""
        data = {"t": self.window_title, "a": self.app_name,
                "e": [[e.id, e.role, e.name, list(e.bounds), e.enabled, e.value, e.focused] for e in self.elements]}
        return hashlib.sha256(json.dumps(data, sort_keys=True).encode("utf-8")).hexdigest()[:16]


@dataclass(frozen=True)
class UIAction:
    kind: str
    target_id: Optional[str] = None
    x: Optional[int] = None
    y: Optional[int] = None
    text: Optional[str] = None
    keys: Tuple[str, ...] = ()
    direction: Optional[str] = None  # "up" | "down" | "left" | "right"
    amount: int = 0
    reason: str = ""
    clear_first: bool = False
    submit: bool = False

    def __post_init__(self) -> None:
        if self.kind not in ACTION_KINDS:
            raise ValueError(f"unknown action kind {self.kind!r}")

    def to_dict(self) -> dict:
        d = asdict(self)
        d["keys"] = list(self.keys)
        return {k: v for k, v in d.items() if v not in (None, (), [], "", 0, False) or k == "kind"}


@dataclass
class ActionResult:
    ok: bool
    action: UIAction
    resolved_coords: Optional[Tuple[int, int]] = None
    before_hash: str = ""
    after_hash: str = ""
    changed: bool = False
    message: str = ""


def _clip(text: str, n: int) -> str:
    text = " ".join(str(text).split()).replace('"', "'")
    return text if len(text) <= n else text[: n - 1] + "…"
