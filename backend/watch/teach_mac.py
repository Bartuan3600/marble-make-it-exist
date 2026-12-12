"""Opt-in Mac recording for fictional workflows.

Run with MOCK_MODE=false python3 -m backend.watch.teach_mac /new/session-dir TextEdit Numbers
Requires PyObjC Cocoa, ApplicationServices and Quartz, Accessibility, Input Monitoring
and Screen Recording. Close unrelated documents. The session folder contains private
window images and labels. It must be outside the repository. No clipboard contents
or typed characters are read. Only the copy/paste relationship is needed.
"""
from __future__ import annotations

import argparse
import os
import sys
import time
from pathlib import Path
from urllib.parse import unquote, urlsplit

from backend.teach import Observation, Recorder
from backend.watch.visual_click import reference, window_bounds
from backend.watch.macos import MacSystem, ScreencaptureShot


def record(directory: Path, apps: list[str], seconds=45, stopped=lambda: False, *, on_session=None, name="", visual=False):
    if sys.platform != "darwin" or os.getenv("MOCK_MODE", "true").lower() not in ("0", "false", "no"):
        raise RuntimeError("Live Mac recording is off. Use Recorder with fictional observations offline.")
    if not 0 < seconds <= 120 or not apps or directory.resolve().is_relative_to(Path.cwd().resolve()):
        raise ValueError("Choose apps, 1–120 seconds and a new folder outside the working directory")
    import AppKit as kit
    import ApplicationServices as ax
    import Quartz as q
    import CoreFoundation as cf

    mac = MacSystem()
    if not mac.accessibility_ok() or not mac.screen_recording_ok() or not q.CGPreflightListenEventAccess():
        raise PermissionError("Accessibility, Screen Recording and Input Monitoring are required")
    directory.mkdir(mode=0o700)
    recorder = Recorder(on_session=on_session, name=name)
    workspace = kit.NSWorkspace.sharedWorkspace()
    shot = ScreencaptureShot(max_px=720)
    queue = []
    failed = False

    def receive(proxy, kind, event, context):
        nonlocal failed
        if not recorder.active:
            return event
        if kind not in (q.kCGEventLeftMouseDown, q.kCGEventKeyDown):
            failed = True  # tap disabled, never silently save a partial routine
            return event
        front = workspace.frontmostApplication()
        if not front or front.localizedName() not in recorder.allowed:
            return event
        point = None
        if kind == q.kCGEventLeftMouseDown:
            p = q.CGEventGetLocation(event)
            point = (p.x, p.y)
            action = "click"
        elif q.CGEventGetFlags(event) & q.kCGEventFlagMaskCommand:
            action = {8: "copy", 9: "paste"}.get(q.CGEventGetIntegerValueField(event, q.kCGKeyboardEventKeycode))
            if not action:
                return event
        else:
            action = "type"  # never decode character data
        timestamp = q.CGEventGetTimestamp(event) if point else None
        item = (front.processIdentifier(), action, point, timestamp)
        if action != "type" or not queue or queue[-1] != item:
            queue.append(item)
        return event

    def attr(element, key):
        if element is not None:
            err, value = ax.AXUIElementCopyAttributeValue(element, key, None)
            if not err:
                return value
        return None

    def label(element):
        return str(attr(element, "AXTitle") or attr(element, "AXDescription") or "")[:120]

    def current():
        front = workspace.frontmostApplication()
        if not front or front.localizedName() not in recorder.allowed:
            return None
        pid = front.processIdentifier()
        app = ax.AXUIElementCreateApplication(pid)
        ax.AXUIElementSetMessagingTimeout(app, 0.15)
        focus = attr(app, "AXFocusedUIElement")
        window = attr(app, "AXFocusedWindow")
        if secure(focus) or (not visual and (window is None or focus is None)):
            return None
        title, wid = mac.window(pid)
        if not wid:
            return None
        return (pid, wid), str(front.localizedName()), title, app, window, focus

    def secure(element):
        return any("secure" in str(attr(element, key)).lower() for key in ("AXRole", "AXSubrole"))

    def save(data, name):
        if not data:
            return ""
        (directory / name).write_bytes(data)
        return name

    def crop(data, wid, point, name):
        if not data or not point:
            return ""
        info = q.CGWindowListCopyWindowInfo(q.kCGWindowListOptionIncludingWindow, wid)
        if not info:
            return ""
        b = info[0][q.kCGWindowBounds]
        image = kit.NSImage.alloc().initWithData_(kit.NSData.dataWithBytes_length_(data, len(data)))
        if not image or not b["Width"] or not b["Height"]:
            return ""
        width, height = image.size()
        x = (point[0] - b["X"]) * width / b["Width"]
        y = height - (point[1] - b["Y"]) * height / b["Height"]
        if not (0 <= x < width and 0 <= y < height):
            return ""
        tile = kit.NSImage.alloc().initWithSize_((96, 48))
        tile.lockFocus()
        try:
            image.drawInRect_fromRect_operation_fraction_(
                ((0, 0), (96, 48)), ((x - 48, y - 24), (96, 48)), kit.NSCompositingOperationCopy, 1.0)
        finally:
            tile.unlockFocus()
        return save(bytes(tile.TIFFRepresentation()), name)

    mask = (1 << q.kCGEventLeftMouseDown) | (1 << q.kCGEventKeyDown)
    tap = q.CGEventTapCreate(q.kCGSessionEventTap, q.kCGHeadInsertEventTap,
                             q.kCGEventTapOptionListenOnly, mask, receive, None)
    if tap is None:
        raise PermissionError("Could not start listen-only event tap")
    source = cf.CFMachPortCreateRunLoopSource(None, tap, 0)
    loop = cf.CFRunLoopGetCurrent()
    mode = cf.kCFRunLoopDefaultMode
    deadline = time.monotonic() + seconds
    before, last = None, None
    captured, geometry, last_title = 0, None, None
    previous = None
    try:
        recorder.start(apps)
        cf.CFRunLoopAddSource(loop, source, mode)
        q.CGEventTapEnable(tap, True)
        while time.monotonic() < deadline and not stopped() and len(recorder.events) < 100:
            cf.CFRunLoopRunInMode(mode, 0.12, False)
            if failed:
                raise RuntimeError("Recording interrupted")
            state = current()
            if state is None:
                queue.clear()
                before, last, previous = None, None, None
                continue
            identity, name, title, app, window, focus = state
            pid, wid = identity
            if identity != last:
                before, previous = None, None
            # Keep one pre-click image in memory. A post-click screenshot must never
            # become the reference for an event queued during screencapture.
            if not queue and before and (not visual or time.monotonic_ns() - captured < 400_000_000):
                continue
            bounds = window_bounds(q, wid) if visual else None
            after = shot(wid)
            finished = time.monotonic_ns()
            if visual:
                check = current()
                if not check or check[0] != identity or bounds != window_bounds(q, wid):
                    before, last, previous = None, None, None
                    queue.clear()
                    continue
            last = identity
            # A click can arrive during an idle capture. Retain the preceding
            # sample until events from that interval have drained, only in RAM.
            next_previous = (before, geometry, captured, last_title) if visual and not queue else None
            while queue and len(recorder.events) < 100:
                owner, kind, point, timestamp = queue.pop(0)
                if owner != pid:
                    continue
                if visual and not point and focus is None:
                    continue
                image = None
                if point and visual:
                    if not bounds or not (bounds[0] <= point[0] < bounds[0]+bounds[2]
                                         and bounds[1] <= point[1] < bounds[1]+bounds[3]):
                        continue
                    if timestamp < captured and previous is not None:
                        before, geometry, captured, last_title = previous
                    previous = None
                    if before and geometry == bounds and 0 <= timestamp - captured < 1_500_000_000:
                        image = reference(before, bounds, point)
                target = focus
                if point:
                    error, target = ax.AXUIElementCopyElementAtPosition(app, *point, None)
                    if error:
                        target = None
                if secure(target) or (kind == "type" and attr(target, "AXRole") not in
                                      ("AXTextField", "AXTextArea", "AXComboBox", "AXCell")):
                    continue
                role = str(attr(target, "AXRole") or "visual")
                if visual and point and (
                        (image and last_title != title)
                        or role in {"AXGroup", "AXWebArea", "AXWindow", "AXScrollArea", "AXImage",
                                    "AXUnknown", "AXApplication", "AXLayoutArea"}
                        or not label(target) and role not in {"AXTextField", "AXTextArea", "AXComboBox", "AXCell"}):
                    role = "visual"
                    if not image:
                        raise ValueError("No pre-click image. Pause briefly after switching windows and record again.")
                headers = attr(target, "AXColumnHeaderUIElements") or []
                column = label(headers[0] if headers else attr(target, "AXColumnHeaderUIElement"))
                path = unquote(urlsplit(str(attr(window, "AXDocument") or "")).path)
                revision = kit.NSPasteboard.generalPasteboard().changeCount() if kind in ("copy", "paste") else None
                index = len(recorder.events)
                if kind == "type" and index:
                    prior = recorder.events[-1]
                    if (prior.kind, prior.app, prior.title, prior.label) == (kind, name, title, label(target)):
                        save(after, prior.after or f"{index-1}-after.jpg")
                        continue
                recorder.capture(Observation(
                    name, last_title if image else title, kind, role, label(target), path, column,
                    image=image,
                    clipboard_revision=revision, before=save(before, f"{index}-before.jpg"),
                    after=save(after, f"{index}-after.jpg"),
                    crop=crop(before or after, wid, point, f"{index}-crop.tiff")))
                if point and visual:
                    before = None  # a second click needs its own observation
            before, geometry, captured, last_title = after, bounds, finished, title
            previous = next_previous
    finally:
        q.CGEventTapEnable(tap, False)
        cf.CFRunLoopRemoveSource(loop, source, mode)
        cf.CFMachPortInvalidate(tap)
        queue.clear()
    result = recorder.stop()
    (directory / "workflow.json").write_text(result.to_json(), encoding="utf-8")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("apps", nargs="+")
    parser.add_argument("--seconds", type=int, default=45)
    args = parser.parse_args()
    print("Recording selected apps only. Ctrl-C cancels. Local images remain in the session folder.")
    print(len(record(args.directory, args.apps, args.seconds).steps), "steps saved")
