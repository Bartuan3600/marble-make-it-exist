"""Bounded walk over an Accessibility tree to collect the visible text of one window.

Pure: the tree is reached only through an accessor object, so tests use a fake tree
and macos.py plugs in the real AX calls. Bounds: depth, node count, time, characters.
Secure (password) fields are skipped with their whole subtree.
"""

from __future__ import annotations

import hashlib
import time
from dataclasses import dataclass
from typing import Callable, List, Optional, Sequence, Tuple

# Roles whose own strings are worth reading. Containers are walked, not read.
TEXT_ROLES = frozenset(
    {
        "AXStaticText", "AXTextField", "AXTextArea", "AXCell", "AXButton", "AXLink",
        "AXHeading", "AXMenuButton", "AXPopUpButton", "AXComboBox", "AXCheckBox",
        "AXRadioButton", "AXTab", "AXRow",
    }
)
SECURE = "AXSecureTextField"


@dataclass(frozen=True)
class TextBounds:
    max_depth: int = 30
    max_nodes: int = 2000
    budget_ms: float = 150.0
    max_chars: int = 4000


@dataclass(frozen=True)
class AxNode:
    """What the walker needs from one element."""

    role: str
    subrole: str = ""
    strings: Tuple[str, ...] = ()  # AXValue, AXTitle, AXDescription (strings only)
    secure: bool = False


@dataclass(frozen=True)
class TextResult:
    text: str = ""
    nodes: int = 0
    elapsed_ms: float = 0.0
    stopped: str = ""  # "", "depth", "nodes", "time", "chars", "no_window", "no_access"
    skipped_secure: int = 0


class TextAccessor:
    """Interface for the tree. `describe` must not read values of secure fields."""

    def describe(self, node) -> AxNode:
        raise NotImplementedError

    def children(self, node) -> Sequence:
        raise NotImplementedError


def is_secure(info: AxNode) -> bool:
    return info.secure or info.role == SECURE or info.subrole == SECURE


def _clean(s: str) -> str:
    return " ".join((s or "").split())


def collect_text(
    root,
    accessor: TextAccessor,
    bounds: TextBounds = TextBounds(),
    clock_ms: Callable[[], float] = lambda: time.perf_counter() * 1000,
) -> TextResult:
    """Depth-first, children in AX order (= reading order in practice), deduped."""
    start = clock_ms()
    if root is None:
        return TextResult(stopped="no_window")
    parts: List[str] = []
    seen = set()
    chars = 0
    nodes = 0
    secure = 0
    stopped = ""
    cut_depth = False
    stack: List[Tuple[object, int]] = [(root, 0)]
    while stack:
        if nodes >= bounds.max_nodes:
            stopped = "nodes"
            break
        if clock_ms() - start > bounds.budget_ms:
            stopped = "time"
            break
        node, depth = stack.pop()
        nodes += 1
        info = accessor.describe(node)
        if is_secure(info):
            secure += 1
            continue
        if info.role in TEXT_ROLES:
            for raw in info.strings:
                s = _clean(raw)
                if not s or s in seen:
                    continue
                seen.add(s)
                sep = 1 if parts else 0
                room = bounds.max_chars - chars - sep
                if room <= 0:
                    stopped = "chars"
                    break
                parts.append(s[:room])
                chars += sep + min(len(s), room)
                if len(s) > room:
                    stopped = "chars"
                    break
            if stopped:
                break
        kids = list(accessor.children(node))
        if depth >= bounds.max_depth:
            cut_depth = cut_depth or bool(kids)  # keep reading siblings; just note the cut
            continue
        for kid in reversed(kids):  # stack: push last first so the first child is read first
            stack.append((kid, depth + 1))
    return TextResult(
        text="\n".join(parts)[: bounds.max_chars],
        nodes=nodes,
        elapsed_ms=clock_ms() - start,
        stopped=stopped or ("depth" if cut_depth else ""),
        skipped_secure=secure,
    )


def fingerprint(text: str, focus: Optional[Tuple[str, str]]) -> str:
    """Cheap identity of what the window shows: AX text + focused control."""
    role, title = focus or ("", "")
    raw = f"{text}\n\x00{role}\x00{title}"
    return hashlib.sha1(raw.encode("utf-8", "replace")).hexdigest()[:16]


def want_screenshot(
    text: str, min_chars: int, screen_ok: bool, no_screenshots: bool = False, dry_run: bool = False
) -> bool:
    """Picture only when the text is too short to be useful and capture is allowed."""
    if no_screenshots or dry_run or not screen_ok:
        return False
    return len(text.strip()) < max(0, min_chars)


def preview(text: str, n: int = 40) -> str:
    """Length + first n chars, for logs. Never the full text."""
    head = _clean(text)[:n]
    return f"<{len(text)} chars: {head!r}>"
