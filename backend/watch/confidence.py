"""Score a saved Teach Eti blueprint on a foreground event. No polling or actions."""
from __future__ import annotations

import os
import re
import sys
from dataclasses import dataclass
from urllib.parse import urlsplit

from backend.telemetry.langfuse_client import TelemetryClient
from backend.watch.app_scope import key as app_key, selected

MODES = ("instantAPI", "mouseAndKeys", "hybrid")


def swift_payload(match):
    """Swift ExecutionPath raw values differ from the engine's blueprint enum."""
    modes = {"instantAPI": "instant_api", "mouseAndKeys": "mouse_and_keys", "hybrid": "hybrid"}
    return {**match, "executionMode": modes[match["executionMode"]]}


@dataclass(frozen=True)
class Context:
    active: str
    open_apps: tuple[str, ...]
    title: str
    kind: str
    role: str = ""
    label: str = ""
    headers: tuple[str, ...] = ()
    url: str = ""


def _pattern(template, actual):
    """Match only literal text and the recorder's numeric placeholder."""
    if not template or not actual:
        return False
    pattern = r"[0-9]+".join(re.escape(p) for p in template.split("{number}"))
    return re.fullmatch(pattern, actual, re.IGNORECASE) is not None


def _window(window, context):
    if window.get("url"):
        return _pattern(window["url"], context.url)
    extension = window.get("extension", "").casefold()
    return _pattern(window.get("title"), context.title) or (
        extension.startswith(".") and any(
            s.casefold().endswith(extension) for s in (context.title, urlsplit(context.url).path)
        )
    )


def _trigger(step, context):
    anchor = step["anchor"]
    role, label = anchor.get("role"), anchor.get("label")
    return (step["kind"] == context.kind and bool(role or label)
            and (not role or role == context.role)
            and (not label or label.casefold() == context.label.casefold()))


class ConfidenceMatcher:
    def __init__(self, threshold=70, telemetry=None):
        if not 0 <= threshold <= 100:
            raise ValueError("Expected a percentage")
        self.threshold = threshold
        self.telemetry = telemetry or TelemetryClient()

    def match(self, blueprint, context):
        """Return the RoutineCard payload or None. App identity is a hard prerequisite."""
        if blueprint.get("version") != 1 or blueprint.get("executionMode") not in MODES:
            return None
        steps = blueprint.get("steps") or []
        apps = {app_key(a) for a in blueprint.get("apps") or ()}
        if not steps or not apps or not apps.issubset(map(app_key, context.open_apps)):
            return None
        first = next((s for s in steps if s["kind"] in {"click", "focus", "copy"}), steps[0])
        if app_key(context.active) not in apps or app_key(first["app"]) != app_key(context.active):
            return None
        window = first["anchor"]["window"]
        columns = {s["anchor"]["column"].casefold() for s in steps
                   if app_key(s["app"]) == app_key(context.active) and s["anchor"]["window"] == window
                   and s["anchor"].get("column")}
        signals = [
            (25, "Required apps open and trigger app active", True),
            (25, "Window matches", _window(window, context)),
            (35, "First action matches", _trigger(first, context)),
            (15, "Table headers match", bool(columns) and columns.issubset(
                h.casefold() for h in context.headers)),
        ]
        percent = sum(weight for weight, _, hit in signals if hit)
        self.telemetry.record_span("teach.match", {"percent": percent, "threshold": self.threshold})
        if percent < self.threshold:
            return None
        return {"percent": percent, "executionMode": blueprint["executionMode"],
                "matchedSignals": [name for _, name, hit in signals if hit]}

    def best(self, saved, context):
        """Match {routine_id: decoded WorkflowBlueprint}. Suppress ambiguous ties."""
        found = []
        for key, blueprint in saved.items():
            try:
                payload = self.match(blueprint, context)
            except (TypeError, ValueError, KeyError, AttributeError):
                continue  # a malformed local file cannot take down the watcher
            if payload:
                found.append((key, payload))
        found.sort(key=lambda pair: pair[1]["percent"], reverse=True)
        if not found or (len(found) > 1 and found[0][1]["percent"] == found[1][1]["percent"]):
            return None
        return found[0]

    def on_mac_event(self, saved, emit, *, kind="focus", target=None, headers=(), url=""):
        """Call on a watcher focus event or pass (role, label) from a click/copy.
        emit(routine_id, payload) is called only for a unique qualifying routine.
        """
        if sys.platform != "darwin" or os.getenv("MOCK_MODE", "true").lower() not in ("0", "false", "no"):
            return
        from AppKit import NSWorkspace
        from backend.watch.macos import MacSystem

        workspace = NSWorkspace.sharedWorkspace()
        mac = MacSystem()
        front = workspace.frontmostApplication()
        if not selected(front, [a for bp in saved.values() for a in bp.get("apps", [])]):
            return
        pid = front.processIdentifier()
        apps = tuple(str(app.localizedName()) for app in workspace.runningApplications())
        title, _ = mac.window(pid)
        role, label = target or mac.focused(pid) or ("", "")
        context = Context(str(front.localizedName()), apps, title, kind, role, label, tuple(headers), url)
        result = self.best(saved, context)
        if result and workspace.frontmostApplication().processIdentifier() == pid and mac.window(pid)[0] == title:
            emit(result[0], swift_payload(result[1]))
