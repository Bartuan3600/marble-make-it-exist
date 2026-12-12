"""Teach Eti. Only explicit sessions produce reusable, data-free action parameters."""
from __future__ import annotations

import json
import re
import time
from dataclasses import asdict, dataclass
from pathlib import Path

from backend.telemetry.langfuse_client import TelemetryClient
from backend.watch.app_scope import permitted

DOCUMENTS = {".docx": "paragraph", ".pdf": "field", ".md": "listItem",
             ".txt": "line", ".rtf": "paragraph"}
TABLES = {".xlsx", ".csv", ".tsv", ".numbers"}


@dataclass(frozen=True)
class WorkflowBlueprint:
    apps: list[str]
    steps: list[dict]
    executionMode: str
    version: int = 1

    def to_json(self):
        return json.dumps(asdict(self), ensure_ascii=False, sort_keys=True)

    @classmethod
    def from_json(cls, data):
        result = cls(**json.loads(data))
        if result.version != 1 or not result.steps or not result.apps:
            raise ValueError("Unsupported or empty workflow")
        return result


@dataclass(frozen=True)
class Observation:
    app: str
    title: str
    kind: str
    role: str = ""
    label: str = ""
    path: str = ""
    column: str = ""
    id_column: str = ""
    clipboard_revision: int | None = None
    before: str = ""
    after: str = ""
    crop: str = ""
    secure: bool = False
    image: dict | None = None


def compile_workflow(events: list[Observation]) -> WorkflowBlueprint:
    steps, modes, clipboard = [], set(), {}
    slot_count = 0
    for event in events:
        if event.secure or not event.app or event.kind not in {"copy", "paste", "click", "type", "focus"}:
            raise ValueError("Unsafe or unsupported event")
        ext = Path(event.path or event.title).suffix.lower()
        window = {"title": re.sub(r"\d+", "{number}", event.title)}
        if ext in TABLES or ext in DOCUMENTS:
            window["extension"] = ext
        anchor = {"role": event.role, "label": event.label, "window": window}
        if event.kind == "click" and event.image:
            anchor["image"] = event.image
        if event.crop:
            anchor["crop"] = event.crop
        if event.column:
            # Do not keep a physical address as a semantic control label.
            anchor.update(label=event.column, column=event.column, row="nextEmpty")
            if event.id_column:
                anchor.update(row="matchingID", idColumn=event.id_column)
        elif ext in DOCUMENTS:
            anchor["document"] = DOCUMENTS[ext]

        step = {"app": event.app, "kind": event.kind, "anchor": anchor,
                "frames": {"before": event.before, "after": event.after}}
        if event.kind in {"copy", "paste", "type"}:
            revision = event.clipboard_revision
            slot = clipboard.get(revision) if event.kind == "paste" else None
            if slot is None:
                slot_count += 1
                slot = "{{slot_%d}}" % slot_count
            if event.kind == "copy" and revision is not None:
                clipboard = {revision: slot}
            step["slot"] = slot
        if event.kind in {"type", "paste"}:
            step["expected"] = {"value": step["slot"]}
        elif event.after:
            step["expected"] = {"frame": event.after}
        else:
            step["expected"] = {"reviewRequired": True}
        api = (event.column and ext in TABLES - {".numbers"}) or ext in DOCUMENTS.keys() - {".pdf"}
        modes.add("instantAPI" if api and event.kind in {"copy", "paste", "type"} else "mouseAndKeys")
        steps.append(step)
    if not steps:
        raise ValueError("No recorded actions")
    return WorkflowBlueprint(list(dict.fromkeys(e.app for e in events)), steps,
                             "hybrid" if len(modes) > 1 else modes.pop())


class Recorder:
    """The host owns Start/Stop. Window images stay in its private session directory."""

    def __init__(self, telemetry=None, *, on_session=None, name=""):
        self.telemetry = telemetry or TelemetryClient()
        self.on_session = on_session
        self.name = name
        self.active = False
        self.events = []

    def start(self, apps, *, all_apps=False):
        if self.active or (not apps and all_apps is not True) or not all(apps):
            raise ValueError("Start once with explicit app names")
        self.allowed = frozenset(apps)
        self.all_apps = all_apps is True
        self.events = []
        self.trace = self.telemetry.record_span("teach.start", {"apps": len(self.allowed)})
        self.started = time.monotonic()
        self.active = True
        self._emit()

    def _emit(self):
        """TeachRecordingSession for the SwiftUI host. Never send image paths or data."""
        if not self.on_session:
            return
        steps = []
        for i, event in enumerate(self.events):
            if event.column:
                kind = "table_column"
            elif event.kind in {"copy", "paste"}:
                kind = "clipboard_slot"
            elif event.crop and event.role in {"", "visual"}:
                kind = "screenshot_crop"
            elif event.role == "AXButton" or event.kind == "click":
                kind = "ui_button"
            else:
                kind = "document_pattern"
            steps.append({"id": str(i + 1), "appName": event.app,
                          "controlLabel": event.column or event.label or event.kind,
                          "anchorKind": kind, "hasKeyframeCrop": bool(event.crop)})
        self.on_session({"isRecording": self.active, "elapsedSeconds": int(time.monotonic() - self.started),
                         "activeApps": list(dict.fromkeys(e.app for e in reversed(self.events))),
                         "capturedSteps": steps, "blueprintName": self.name})

    def capture(self, event):
        if not self.active or not permitted(event.app, self.allowed, self.all_apps) or event.secure:
            return False
        self.events.append(event)
        self._emit()
        self.telemetry.record_span("teach.observe", {"kind": event.kind, "crop": bool(event.crop)},
                                   trace_id=self.trace)
        return True

    def stop(self):
        if not self.active:
            raise ValueError("Recording is off")
        self.active = False
        self._emit()
        self.telemetry.record_span("teach.stop", {"steps": len(self.events)}, trace_id=self.trace)
        return compile_workflow(self.events)
