"""SafetyGate: every LLM-proposed UI action is classified before it may touch the screen."""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from typing import Iterable, Optional, Tuple

from .models import POINTER_KINDS, RiskLevel, UIAction, UISnapshot

# Labels whose activation sends, pays, deletes or otherwise leaves the machine / cannot be taken back.
DEFAULT_REVIEW_TERMS: Tuple[str, ...] = (
    "send", "pay", "delete", "remove", "submit", "purchase", "buy", "checkout", "confirm transfer", "transfer",
    "publish", "post", "sign", "order", "erase", "format", "uninstall",
    "abschicken", "absenden", "löschen", "loeschen", "entfernen", "bezahlen", "zahlen", "senden", "kaufen",
    "bestellen", "überweisen", "ueberweisen",
)
# Beginnings of words on buttons that commit something. Used when a model may pick a renamed control: a wrong pick must
# never be one of these, so harmless look-alikes ("Payment date") are left out too and the replay stops for the person.
COMMIT_STEMS: Tuple[str, ...] = (
    "send", "pay", "delet", "remov", "submit", "submission", "purchas", "buy", "checkout", "transfer", "publish",
    "post", "sign", "order", "eras", "format", "uninstall", "releas", "approv", "reject", "confirm", "wire", "wiring",
    "refund", "issu", "authoris", "authoriz", "accept", "cancel", "clos", "archiv", "void", "declin", "deny", "denied", "proceed", "envoy", "supprim", "dismiss",
    "discard", "revok", "revers", "terminat", "withdraw", "settl", "execut", "disburs", "finalis", "finaliz", "final",
    "commit", "agree", "book", "clear", "reset", "overwrit", "replac", "shar", "forward", "reply", "invit", "writ",
    "senden", "sende", "absend", "abschick", "schick", "versend", "verschick", "lösch", "loesch", "entfern", "bezahl",
    "zahl", "auszahl", "einzahl", "kauf", "bestell", "überweis", "ueberweis", "freigeb", "freigab", "genehmig",
    "ablehn", "bestätig", "bestaetig", "stornier", "storno", "erstatt", "rückerstatt", "rueckerstatt", "annehm",
    "akzeptier", "abbrech", "abbruch", "schließ", "schliess", "abschließ", "abschliess", "archivier", "veröffentlich",
    "veroeffentlich", "buch", "verbuch", "unterschreib", "unterzeichn", "signier", "ausführ", "ausfuehr", "kündig",
    "kuendig", "verwerf", "zurückweis", "zurueckweis", "widerruf", "teilen", "weiterleit", "antwort", "erteil",
)
_COMMIT = re.compile(r"(?<!\w)(?:" + "|".join(sorted({t.casefold() for t in COMMIT_STEMS}, key=len, reverse=True)) +
                     r"|(?:ok|okay|yes|ja)(?!\w))")


def commits(label: str) -> bool:
    """True when a button's label may send, pay, approve, refuse, close or delete something."""
    return bool(_COMMIT.search(unicodedata.normalize("NFKC", label or "").casefold()))


# Hotkeys that close, delete or submit without a visible target.
REVIEW_HOTKEYS = ({"alt", "f4"}, {"ctrl", "w"}, {"delete"}, {"shift", "delete"}, {"ctrl", "enter"},
                  {"ctrl", "shift", "delete"}, {"win", "r"}, {"ctrl", "alt", "delete"})
DEFAULT_MAX_STEPS = 8


@dataclass(frozen=True)
class GateDecision:
    risk: RiskLevel
    reason: str
    coords: Optional[Tuple[int, int]] = None

    @property
    def allowed_without_approval(self) -> bool:
        return self.risk is RiskLevel.SAFE


class SafetyGate:
    def __init__(self, max_steps: int = DEFAULT_MAX_STEPS, review_terms: Iterable[str] = DEFAULT_REVIEW_TERMS,
                 max_text_len: int = 2000) -> None:
        self.max_steps = max_steps
        self.max_text_len = max_text_len
        terms = sorted({t.lower() for t in review_terms}, key=len, reverse=True)
        # word-boundary match so "Sender" or "Paste" do not trip "send"/"pay"... but "Send now" does.
        self._pattern = re.compile(r"(?<![\w])(" + "|".join(re.escape(t) for t in terms) + r")(?![\w])", re.I)

    # -- individual checks -------------------------------------------------------------------------
    def risky_label(self, text: str) -> Optional[str]:
        m = self._pattern.search(text or "")
        return m.group(1).lower() if m else None

    @staticmethod
    def in_bounds(x: int, y: int, snapshot: UISnapshot) -> bool:
        return 0 <= x <= snapshot.width - 1 and 0 <= y <= snapshot.height - 1

    @staticmethod
    def focus_ok(observed: UISnapshot, current_title: str) -> bool:
        return observed.window_title == current_title

    # -- main entry ---------------------------------------------------------------------------------
    def check(self, action: UIAction, snapshot: UISnapshot, step_index: int,
              current_title: Optional[str] = None) -> GateDecision:
        """step_index is 0-based. current_title is the foreground title right before acting."""
        if step_index >= self.max_steps:
            return GateDecision(RiskLevel.BLOCKED, f"max steps ({self.max_steps}) reached")
        if current_title is not None and not self.focus_ok(snapshot, current_title):
            return GateDecision(RiskLevel.BLOCKED,
                                f"focus changed: observed {snapshot.window_title!r}, now {current_title!r}")
        if action.kind in ("wait", "done"):
            return GateDecision(RiskLevel.SAFE, action.kind)

        coords: Optional[Tuple[int, int]] = None
        label = ""
        if action.kind in POINTER_KINDS or (action.kind == "type" and (action.target_id or action.x is not None)):
            if action.target_id:
                el = snapshot.element(action.target_id)
                if el is None:
                    return GateDecision(RiskLevel.BLOCKED, f"unknown target_id {action.target_id!r}")
                if not el.enabled:
                    return GateDecision(RiskLevel.BLOCKED, f"target {el.id} is disabled")
                coords, label = el.center, f"{el.role} {el.name}"
            elif action.x is not None and action.y is not None:
                coords = (int(action.x), int(action.y))
                hit = _element_at(snapshot, *coords)
                label = f"{hit.role} {hit.name}" if hit else ""
            else:
                return GateDecision(RiskLevel.BLOCKED, f"{action.kind} needs target_id or x,y")
            if not self.in_bounds(coords[0], coords[1], snapshot):
                return GateDecision(RiskLevel.BLOCKED, f"coordinates {coords} outside screen "
                                                       f"{snapshot.width}x{snapshot.height}", coords)
        if action.kind == "type":
            if action.text is None:
                return GateDecision(RiskLevel.BLOCKED, "type needs text")
            if len(action.text) > self.max_text_len:
                return GateDecision(RiskLevel.BLOCKED, "text too long")
            if action.submit:
                return GateDecision(RiskLevel.REVIEW, "type+submit (Enter) may send a form", coords)
        if action.kind == "hotkey":
            keys = {k.lower() for k in action.keys}
            if not keys:
                return GateDecision(RiskLevel.BLOCKED, "hotkey needs keys")
            if any(keys == combo for combo in REVIEW_HOTKEYS) or ("enter" in keys and len(keys) == 1):
                return GateDecision(RiskLevel.REVIEW, f"hotkey {'+'.join(action.keys)} may close/send/delete")
        if action.kind == "scroll":
            if action.direction not in ("up", "down", "left", "right"):
                return GateDecision(RiskLevel.BLOCKED, "scroll needs direction up/down/left/right")

        hit_term = self.risky_label(label) if label else None
        if hit_term:
            return GateDecision(RiskLevel.REVIEW, f"target looks destructive/external ({hit_term!r}: {label})", coords)
        return GateDecision(RiskLevel.SAFE, "ok", coords)


def _element_at(snapshot: UISnapshot, x: int, y: int):
    hits = [e for e in snapshot.elements
            if e.bounds[0] <= x < e.bounds[0] + e.bounds[2] and e.bounds[1] <= y < e.bounds[1] + e.bounds[3]]
    return min(hits, key=lambda e: e.bounds[2] * e.bounds[3]) if hits else None
