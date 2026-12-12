"""A bounded observe → locate → approve → click → inspect policy for one recorded target."""
from __future__ import annotations

import hashlib
import json
import time

from backend.executor.models import UIElement, UISnapshot
from backend.watch.confidence import _pattern
from backend.watch.visual_click import MissingTarget, changed, locate


class VisualNavigation:
    requires_approval = True

    def __init__(self, driver, step, reference, stopped, following=None):
        self.driver = driver
        self.step = step
        self.original, self.pixel = reference
        self.stopped = stopped
        self.following = following
        self.identity = driver.identity
        self.pressed = self.effect_seen = False
        self.attempts = 0
        self.before = self.after = None

    def foreground_title(self):
        return self.driver.foreground_title()

    def screenshot(self):
        return self.jpeg

    def acquire(self):
        for attempt in range(4):
            try:
                return self.observe()
            except MissingTarget:
                if attempt == 3:
                    raise
                time.sleep(.2)

    def next_target_appeared(self, frame, title):
        """A toolbar may stay unchanged while its action opens a different pane."""
        if not self.following:
            return False
        template, reference = self.following
        if not (_pattern(template, title) or template == title == ""):
            return False
        try:
            locate(*reference, self.baseline)
        except MissingTarget:
            try:
                locate(*reference, frame)
                return True
            except ValueError:
                return False
        except ValueError:
            return False  # an ambiguous baseline cannot prove the target was absent
        return False

    def observe(self):
        if self.stopped():
            raise ValueError("Stopped visual navigation.")
        frame, self.jpeg = self.driver.visual_frame()
        pid, wid, title = self.driver.identity
        if (pid, wid) != self.identity[:2]:
            raise ValueError("The selected window changed.")
        anchor = self.step["anchor"]
        if self.pressed:
            self.effect_seen = (changed(self.baseline, frame, self.target)
                                or self.next_target_appeared(frame, title))
            elements = ()
        else:
            if title != self.identity[2] or (title and not _pattern(anchor["window"]["title"], title)):
                raise ValueError("The selected window changed.")
            self.target = locate(self.original, self.pixel, frame)
            self.baseline = frame
            self.point = frame.point(*self.target)
            # Gate in image space. Only visual_press receives desktop coordinates.
            # Bind approval to the image and window position, even on secondary displays.
            x, y = self.target
            # Animations in unrelated parts of the window may continue during review.
            patch = b"".join(frame.pixels[row*frame.width+max(0, x-32):row*frame.width+min(frame.width, x+33)]
                             for row in range(max(0, y-24), min(frame.height, y+25)))
            fingerprint = hashlib.sha256(patch + repr(frame.bounds).encode()).hexdigest()
            elements = (UIElement("v1", "visual", anchor["label"] or "Recorded icon",
                                  (*self.target, 1, 1), value=fingerprint),)
        self.snapshot = UISnapshot(title, self.step["app"], frame.width, frame.height, elements)
        return self.snapshot

    def click(self, x, y, button, double):
        if self.pressed or button != "left" or double or (x, y) != self.target or self.stopped():
            raise PermissionError("Unexpected visual action.")
        self.driver.visual_press(self.identity, self.baseline.bounds, self.point)
        self.pressed = True

    def decide(self, messages, tools):
        """One dispatch only. A delayed response earns observations, never a second click."""
        self.attempts += 1
        if self.stopped():
            name, args = "ui_done", {"success": False}
        elif self.pressed and self.effect_seen:
            name, args = "ui_done", {"success": True}
        elif self.attempts == 1 and self.snapshot.elements:
            name, args = "ui_click", {"target_id": self.snapshot.elements[0].id}
        elif self.pressed and self.attempts < 5:
            time.sleep(.15)
            name, args = "ui_observe", {}
        else:
            name, args = "ui_done", {"success": False}
        return {"role": "assistant", "tool_calls": [
            {"id": f"visual-{self.attempts}", "type": "function",
             "function": {"name": name, "arguments": json.dumps(args)}}]}
