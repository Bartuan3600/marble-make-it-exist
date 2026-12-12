"""Only generated images and synthetic windows. No desktop or macOS permissions needed."""
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from backend.executor.models import UIElement, UISnapshot
from backend.teach import Observation, compile_workflow
from backend.watch.teach_mac import record
from backend.watch.teach_replay import describe, eligible, run
from backend.watch.visual_navigation import VisualNavigation
from backend.watch.visual_click import Frame, locate, reference, uncovered


def canvas(*icons, bounds=(0, 0, 180, 90), noise=0, size=(180, 90)):
    width, height = size
    data = bytearray([240-noise]) * (width*height)
    for x, y in icons:
        for i in range(-8, 9):
            for j in range(-6, 7):
                if i < -3 or j > 1 or i == j:
                    data[(y+j)*width+x+i] = 28+noise
    return Frame(width, height, bytes(data), bounds)


class Grounding(unittest.TestCase):
    def test_move_retina_negative_origin_and_noise(self):
        image = canvas((37, 45))
        live = canvas((128, 62), bounds=(-720, -50, 360, 180), noise=4)
        match = locate(image, (37, 45), canvas((128, 62), noise=4))
        self.assertEqual(match, (128, 62))
        self.assertEqual(live.point(*match), (-463, 75))
        self.assertEqual(live.pixel((-463, 75)), match)
        self.assertIsNone(reference(b"x", live.bounds, (10, 10)))

    def test_changed_window_scale(self):
        image = canvas((37, 45))
        enlarged = bytes(v for j in range(90) for _ in range(2)
                         for v in image.pixels[j*180:(j+1)*180] for _ in range(2))
        live = Frame(360, 180, enlarged, (-300, 10, 180, 90))
        self.assertEqual(live.point(*locate(image, (37, 45), live)), (-263, 55))

    def test_blank_missing_and_duplicate(self):
        image = canvas((37, 45))
        for old, new in [(canvas(), image), (image, canvas()), (image, canvas((50, 60), (140, 50)))]:
            with self.assertRaises(ValueError):
                locate(old, (37, 45), new)

    def test_overlay_blocks_even_when_same_process(self):
        class Quartz:
            kCGWindowListOptionOnScreenOnly = kCGNullWindowID = 0
            kCGWindowOwnerPID, kCGWindowNumber, kCGWindowBounds, kCGWindowAlpha = range(4)
            windows = [{0: 1, 1: 5, 2: dict(X=0, Y=0, Width=100, Height=100)}]

            @classmethod
            def CGWindowListCopyWindowInfo(cls, *_):
                return cls.windows
        self.assertTrue(uncovered(Quartz, (1, 5, "Draft"), (40, 20)))
        Quartz.windows.insert(0, {0: 1, 1: 6, 2: dict(X=0, Y=0, Width=80, Height=80)})
        self.assertFalse(uncovered(Quartz, (1, 5, "Draft"), (40, 20)))


class Window:
    requires_approval = True
    identity = (123, 51, "")
    elements = ()

    def __init__(self):
        self.clicks = []
        self.frame = canvas((120, 45), bounds=(-190, 50, 180, 90))
        self.response = canvas(bounds=self.frame.bounds)
        self.delay = 0

    def observe(self):
        return UISnapshot(self.identity[2], "Canvas", 1000, 500, self.elements)

    def foreground_title(self):
        return self.identity[2]

    def visual_frame(self):
        if self.clicks:
            if self.delay:
                self.delay -= 1
            else:
                self.frame = self.response
        return self.frame, self.frame.pixels

    def visual_press(self, identity, bounds, point):
        self.clicks.append(point)


class VisualReplay(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.key = "e"*32
        self.folder = self.root / self.key
        self.folder.mkdir()
        (self.folder / "name.txt").write_text("Canvas")
        self.before = self.folder / "0-before.jpg"
        self.before.write_bytes(b"synthetic")
        self.image = canvas((44, 49))
        self.window = Window()
        self.prompts = []
        self.save()
        self.approve = lambda: True

    def save(self, role="visual", title=""):
        self.window.identity = (123, 51, title)
        ref = reference(self.before.read_bytes(), self.image.bounds, (44, 49))
        step = Observation("Canvas", title, "click", role, "Star", before=self.before.name, image=ref)
        bp = compile_workflow([step])
        (self.folder / "workflow.json").write_text(bp.to_json())
        self.request = dict(describe(self.key, eligible(self.root, ["Canvas"])), visual=True)

    def replay(self):
        def confirm(title, detail, point):
            self.prompts.append(point)
            return self.approve()
        with patch("backend.watch.visual_click.decode", return_value=self.image):
            return run(self.root, ["Canvas"], self.request, {}, confirm, lambda **e: None, lambda: False,
                       driver_factory=lambda **kw: self.window, wait=lambda *_: None)

    def test_untitled_window_delayed_result_and_exact_approval(self):
        self.window.delay = 2
        self.assertEqual(self.replay()["summary"], "1 actions checked")
        self.assertEqual(self.prompts, [(-70, 95)])
        self.assertEqual(self.window.clicks, self.prompts)

    def test_two_pages_relocate_each_target_with_separate_permissions(self):
        self.save("visual", "Overview")
        steps = [Observation("Canvas", title, "click", "visual", "Star", before=self.before.name,
                             image=reference(self.before.read_bytes(), self.image.bounds, (44, 49)))
                 for title in ("Overview", "Details")]
        (self.folder / "workflow.json").write_text(compile_workflow(steps).to_json())
        self.request = dict(describe(self.key, eligible(self.root, ["Canvas"])), visual=True)
        other = Window()
        other.identity = (123, 51, "Details")
        other.frame = canvas((70, 30), bounds=other.frame.bounds)
        windows = iter([self.window, other])
        def driver(**kwargs):
            return next(windows)
        with patch("backend.watch.visual_click.decode", return_value=self.image):
            result = run(self.root, ["Canvas"], self.request, {},
                         lambda title, detail, point: self.prompts.append(point) is None,
                         lambda **e: None, lambda: False, driver_factory=driver, wait=lambda *_: None)
        self.assertEqual(self.prompts, [(-70, 95), (-120, 80)])
        self.assertEqual(self.prompts, self.window.clicks + other.clicks)
        self.assertEqual(result["summary"], "2 actions checked")

    def test_window_replaced_while_reviewing(self):
        def replace():
            self.window.identity = (123, 52, "")
            return True
        self.approve = replace
        with self.assertRaises(ValueError):
            self.replay()
        self.assertFalse(self.window.clicks)

    def test_disabled_or_ambiguous_ax_never_falls_through(self):
        self.save("AXButton", "Board")
        e = UIElement("e1", "AXButton", "Star")
        for elements in [(UIElement("e1", "AXButton", "Star", enabled=False),), (e, e)]:
            self.window.elements = elements
            with self.assertRaises(ValueError):
                self.replay()
        self.assertEqual(self.prompts, [])
        self.window.elements = ()
        self.replay()
        self.assertEqual(len(self.window.clicks), 1)

    def test_no_opt_in_or_modified_reference(self):
        self.request["visual"] = False
        with self.assertRaises(ValueError):
            self.replay()
        self.request["visual"] = True
        self.before.write_bytes(b"other")
        with self.assertRaises(ValueError):
            self.replay()
        self.assertFalse(self.prompts)

    def test_new_target_in_other_pane_can_confirm_navigation(self):
        old = self.window.frame
        pixels = bytearray(old.pixels)
        for j in range(24, 37):
            pixels[j*180+30:j*180+42] = bytes([55])*12
        opened = Frame(180, 90, bytes(pixels), old.bounds)
        nav = VisualNavigation(self.window, {"app": "Canvas", "anchor": {"label": "Star",
                               "window": {"title": ""}}}, (self.image, (44, 49)), lambda: False,
                               ("", (opened, (36, 30))))
        nav.acquire()
        self.assertFalse(nav.next_target_appeared(old, ""))
        self.assertFalse(nav.next_target_appeared(opened, "Other"))
        self.assertTrue(nav.next_target_appeared(opened, ""))
        nav.baseline = opened
        self.assertFalse(nav.next_target_appeared(opened, ""))

    def test_denial_and_movement_during_approval(self):
        self.approve = lambda: False
        with self.assertRaises(ValueError):
            self.replay()

        def move():
            self.window.frame = canvas((130, 45), bounds=self.window.frame.bounds)
            return True

        self.approve = move
        with self.assertRaises(ValueError):
            self.replay()
        self.assertEqual(len(self.prompts), 2)
        self.assertFalse(self.window.clicks)

    def test_unrelated_change_is_not_success_or_a_retry(self):
        self.window.response = canvas((120, 45), (24, 20), bounds=self.window.frame.bounds)
        with self.assertRaises(ValueError):
            self.replay()
        self.assertEqual(len(self.window.clicks), 1)

class Recording(unittest.TestCase):
    def test_no_accessibility_tree_records_only_selected_window_before_click(self):
        kit, ax, q, cf, mac = (MagicMock() for _ in range(5))
        front = kit.NSWorkspace.sharedWorkspace.return_value.frontmostApplication.return_value
        front.localizedName.return_value = "Canvas"
        front.bundleIdentifier.return_value = "test.canvas"
        front.processIdentifier.return_value = 10
        mac.window.return_value = ("", 42)
        ax.AXUIElementCopyAttributeValue.return_value = (1, None)
        ax.AXUIElementCopyElementAtPosition.return_value = (1, None)
        q.kCGEventLeftMouseDown, q.kCGEventKeyDown = 1, 10
        q.CGEventGetTimestamp.side_effect = lambda _: time.monotonic_ns()
        q.CGEventGetLocation.return_value.x = -150
        q.CGEventGetLocation.return_value.y = 90
        kit.NSImage.alloc.return_value.initWithData_.return_value = None
        ticks = 0

        def tick(*_):
            nonlocal ticks
            ticks += 1
            if ticks == 2:
                q.CGEventTapCreate.call_args.args[-2](None, 1, object(), None)

        cf.CFRunLoopRunInMode.side_effect = tick
        shot = MagicMock(side_effect=[b"before", b"after"])
        modules = dict(AppKit=kit, ApplicationServices=ax, Quartz=q, CoreFoundation=cf)
        with (tempfile.TemporaryDirectory() as temp,
              patch.dict("sys.modules", modules), patch("sys.platform", "darwin"),
              patch.dict("os.environ", {"MOCK_MODE": "false"}),
              patch("backend.watch.teach_mac.MacSystem", return_value=mac),
              patch("backend.watch.teach_mac.window_bounds", return_value=(-200, 30, 180, 90)),
              patch("backend.watch.teach_mac.ScreencaptureShot", return_value=shot)):
            directory = Path(temp) / "session"
            result = record(directory, ["Canvas"], stopped=lambda: ticks == 2, visual=True)
            self.assertEqual(len(result.steps), 1)
            step = result.steps[0]
            self.assertEqual(step["anchor"]["role"], "visual")
            self.assertEqual(step["anchor"]["image"], reference(b"before", (0, 0, 180, 90), (50, 60)))
            self.assertEqual((directory / step["frames"]["before"]).read_bytes(), b"before")
            self.assertEqual((directory / step["frames"]["after"]).read_bytes(), b"after")
