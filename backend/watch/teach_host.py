"""Local Teach Eti process. One explicitly requested operation, one JSON stream."""
from __future__ import annotations

import json
import os
import select
import sys
import tempfile
import time
from pathlib import Path
from uuid import uuid4

from backend.watch.teach_mac import record


def emit(**event):
    print(json.dumps(event), flush=True)


def capture(root, apps, read, send=emit, recorder=record):
    if not apps or any(not isinstance(a, str) or not a.strip() for a in apps):
        raise ValueError("Choose the apps to record first.")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = None

    def stop():
        nonlocal name
        command = read()
        if command is None:
            return False
        name = command.get("save", "").strip()[:100]
        return True

    def update(session):
        if session["isRecording"]:
            send(session=session)

    with tempfile.TemporaryDirectory(dir=root) as temp:
        path = Path(temp) / "capture"
        try:
            recorder(path, apps, 120, stop, on_session=update)
        except ValueError:
            if name == "":
                return
            raise
        if not name:
            if name is None:
                raise ValueError("Recording limit reached. Record a shorter routine and save before two minutes.")
            return
        (path / "name.txt").write_text(name, encoding="utf-8")
        path.rename(root / uuid4().hex)
        send(saved=name)


def read_command():
    if not select.select([sys.stdin], [], [], 0)[0]:
        return None
    line = sys.stdin.readline()
    return json.loads(line) if line else {}  # parent closed the pipe



def eligible(root, allowed):
    from backend.watch.teach_kit import TARGETS

    saved = {}
    for path in root.glob("*/workflow.json"):
        try:
            blueprint = json.loads(path.read_text(encoding="utf-8"))
            apps = set(blueprint["apps"])
            cases = [key for key, targets in TARGETS.items() if apps & targets]
            if len(cases) != 1 or not apps.issubset(allowed):
                continue
            saved[path.parent.name] = (blueprint, cases[0], path.with_name("name.txt").read_text(encoding="utf-8"))
        except (OSError, KeyError, ValueError, TypeError):
            continue
    return saved


def match_recording(root, apps):
    """One user-armed, 45-second match. No screenshots, clipboard contents or typed text."""
    from backend.watch.confidence import ConfidenceMatcher
    from backend.watch.teach_kit import plan

    saved = eligible(root, apps)
    if not saved:
        raise ValueError("Record a supported example and select all its apps in Settings first.")
    if sys.platform != "darwin" or os.getenv("MOCK_MODE", "true") != "false":
        raise RuntimeError("Live matching is off.")
    import AppKit as kit
    import CoreFoundation as cf
    import Quartz as q
    import ApplicationServices as ax

    workspace = kit.NSWorkspace.sharedWorkspace()
    events = []
    matcher = ConfidenceMatcher()
    results = []

    def observe(proxy, kind, event, context):
        front = workspace.frontmostApplication()
        if front is None or front.localizedName() not in apps:
            return event
        if kind == q.kCGEventLeftMouseDown:
            point = q.CGEventGetLocation(event)
            events.append((front.processIdentifier(), "click", (point.x, point.y)))
        elif (kind == q.kCGEventKeyDown and q.CGEventGetFlags(event) & q.kCGEventFlagMaskCommand
              and q.CGEventGetIntegerValueField(event, q.kCGKeyboardEventKeycode) == 8):
            events.append((front.processIdentifier(), "copy", None))
        return event

    def attribute(element, key):
        error, value = ax.AXUIElementCopyAttributeValue(element, key, None)
        return "" if error else str(value or "")[:120]

    mask = (1 << q.kCGEventLeftMouseDown) | (1 << q.kCGEventKeyDown)
    tap = q.CGEventTapCreate(q.kCGSessionEventTap, q.kCGHeadInsertEventTap,
                             q.kCGEventTapOptionListenOnly, mask, observe, None)
    if tap is None:
        raise PermissionError()
    loop, mode = cf.CFRunLoopGetCurrent(), cf.kCFRunLoopDefaultMode
    source = cf.CFMachPortCreateRunLoopSource(None, tap, 0)
    cf.CFRunLoopAddSource(loop, source, mode)
    try:
        q.CGEventTapEnable(tap, True)
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline and read_command() is None:
            cf.CFRunLoopRunInMode(mode, 0.1, False)
            while events:
                pid, kind, point = events.pop(0)
                front = workspace.frontmostApplication()
                if not front or front.processIdentifier() != pid:
                    continue
                target = None
                if point:
                    app = ax.AXUIElementCreateApplication(pid)
                    error, el = ax.AXUIElementCopyElementAtPosition(app, *point, None)
                    if error or el is None or "secure" in attribute(el, "AXSubrole").lower():
                        continue
                    target = (attribute(el, "AXRole"), attribute(el, "AXTitle") or attribute(el, "AXDescription"))
                matcher.on_mac_event({k: v[0] for k, v in saved.items()},
                                     lambda key, score: results.append((key, score)), kind=kind, target=target)
                if results:
                    key, score = results[0]
                    _, case, name = saved[key]
                    item = plan([], case, root)
                    score["executionMode"] = item["confidence"]["executionMode"]
                    score["matchedSignals"].append("Recorded routine · " + name)
                    item["confidence"] = score
                    emit(plan=item)
                    return
        emit(error="No unique recording matched. Try the first click or copy again.")
    finally:
        q.CGEventTapEnable(tap, False)
        cf.CFRunLoopRemoveSource(loop, source, mode)
        cf.CFMachPortInvalidate(tap)


def main():
    os.umask(0o077)
    request = json.loads(sys.argv[1])
    if request["action"] == "match":
        match_recording(Path(request["root"]), request["apps"])
    elif request["action"] == "record":
        capture(Path(request["root"]), request["apps"], read_command)
    else:
        from backend.watch.teach_kit import plan, write_document

        item = plan(request["files"], request["case"], Path(request["root"]))
        if request["action"] == "plan":
            emit(plan=item)
        elif request["action"] == "run" and request["digest"] == item["digest"]:
            path = write_document(item, Path(request["root"]))
            emit(output=str(path))
        else:
            raise ValueError("Selection changed. Review the files again.")


if __name__ == "__main__":
    try:
        main()
    except PermissionError:
        emit(error="Check Accessibility, Input Monitoring, Screen Recording and folder permissions.")
    except ImportError:
        emit(error="The recorder needs the Mac bridges included in the packaged app.")
    except (ValueError, RuntimeError) as error:
        emit(error=str(error))
    except Exception:
        emit(error="Could not process the selection. Check the original demo files and try again.")
