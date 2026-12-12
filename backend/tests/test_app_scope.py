"""Synthetic app identities. No native permissions, app launches or clipboard reads."""
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from backend.teach import Observation, Recorder, compile_workflow
from backend.watch.app_scope import permitted, public_process, secure_role, selected
from backend.watch.cli import main
from backend.watch.confidence import ConfidenceMatcher, Context
from backend.watch.core import AllowList, WatchConfig, Watcher
from backend.watch.teach_host import capture
from backend.watch.teach_mac import record
from backend.watch.teach_replay import eligible


class AppScope(unittest.TestCase):
    def test_explicit_opt_in_and_localized_names(self):
        self.assertTrue(permitted(" Vorschau ", ["preview"]))
        self.assertTrue(AllowList(["Vorschau"]).allows("Preview"))
        for flag in (False, None, "true", 1):
            self.assertFalse(permitted("Diagram Desk", ["Mail", "*"], flag))
        self.assertTrue(permitted("Diagram Desk", [], True))
        self.assertFalse(permitted("Preview Pro", ["Preview"]))

    def test_own_process_private_apps_and_fields(self):
        for name in ("", "Etc.", "Pip", "Passwörter", "1Password", "SecurityAgent"):
            self.assertFalse(permitted(name, [name], True))
        self.assertFalse(public_process(os.getppid(), "fictional"))
        front = MagicMock()
        front.localizedName.return_value = "Renamed"
        front.processIdentifier.return_value = 74231
        for bundle in ("dev.pip.native", "com.apple.Passwords", "com.agilebits.onepassword7"):
            front.bundleIdentifier.return_value = bundle
            self.assertFalse(selected(front, [], True))
        self.assertTrue(secure_role("AXTextField", "AXSecureTextField"))
        self.assertTrue(secure_role("AXPasswordField"))
        self.assertFalse(secure_role("AXTextField", None))

    def test_watcher_stays_text_only_and_checks_before_reading_titles(self):
        reader = MagicMock()
        reader.front_app.return_value = "Design App", 114
        reader.window.return_value = "Draft", 5
        reader.public_context.return_value = False
        watcher = Watcher(WatchConfig(["Mail"], all_apps=True), reader=reader,
                          idle_ms=lambda: 0, clock_ms=lambda: 0, wall_ms=lambda: 0, screenshot=MagicMock())
        self.assertIsNone(watcher.screenshot)
        self.assertFalse(watcher.read_window()[1])
        reader.window.assert_not_called()
        reader.public_context.return_value = True
        self.assertTrue(watcher.read_window()[1])
        reader.front_app.return_value = "Etc.", 110
        self.assertFalse(watcher.read_window()[1])
        reader.window.assert_called_once_with(114)
        self.assertEqual(main(["--on", "--all-apps", "--allow-remote", "--api", "https://example.org"],
                              env={}, log=lambda _: None), 2)

    def test_recorded_apps_are_concrete_and_scope_is_rechecked(self):
        recorder = Recorder()
        recorder.start(["Mail"], all_apps=True)
        self.assertFalse(recorder.capture(Observation("Etc.", "", "click")))
        self.assertFalse(recorder.capture(Observation("Other", "", "type", secure=True)))
        self.assertTrue(recorder.capture(Observation("Vorschau", "Invoice", "copy", "AXTextArea",
                                                      clipboard_revision=4)))
        self.assertTrue(recorder.capture(Observation("Numbers", "Orders", "paste", "AXCell",
                                                      clipboard_revision=4)))
        bp = recorder.stop()
        self.assertEqual(bp.apps, ["Vorschau", "Numbers"])
        self.assertEqual(bp.steps[0]["slot"], bp.steps[1]["slot"])
        ctx = Context("Preview", ("Numbers", "Preview"), "Invoice", "copy", "AXTextArea")
        self.assertIsNotNone(ConfidenceMatcher().match(json.loads(bp.to_json()), ctx))
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            folder = root / ("f"*32)
            folder.mkdir()
            (folder / "name.txt").write_text("Invoices")
            path = folder / "workflow.json"
            path.write_text(bp.to_json())
            self.assertFalse(eligible(root, ["Mail"]))
            self.assertTrue(eligible(root, ["Mail"], all_apps=True))
            self.assertTrue(eligible(root, ["Numbers", "Preview"]))
            path.write_text(compile_workflow([Observation("Etc.", "Home", "click")]).to_json())
            self.assertFalse(eligible(root, [], all_apps=True))

    def test_record_copy_in_preview_and_paste_in_numbers_with_no_selected_names(self):
        kit, ax, q, cf, mac = (MagicMock() for _ in range(5))
        front = kit.NSWorkspace.sharedWorkspace.return_value.frontmostApplication.return_value
        kit.NSPasteboard.generalPasteboard.return_value.changeCount.return_value = 12
        mac.window.side_effect = lambda pid: ("Invoice" if pid == 31 else "Orders", pid+10)
        state = {"tick": 0}
        def attr(element, key, _):
            value = {"AXFocusedUIElement": "field", "AXFocusedWindow": "window",
                     "AXRole": "AXTextArea" if state["tick"] == 1 else "AXCell"}.get(key)
            return (0, value) if value else (1, None)
        ax.AXUIElementCopyAttributeValue.side_effect = attr
        q.kCGEventLeftMouseDown, q.kCGEventKeyDown = 1, 10
        q.kCGEventFlagMaskCommand = 1
        q.CGEventGetFlags.return_value = 1

        def tick(*_):
            state["tick"] += 1
            copy = state["tick"] == 1
            front.localizedName.return_value = "Vorschau" if copy else "Numbers"
            front.processIdentifier.return_value = 31 if copy else 32
            front.bundleIdentifier.return_value = "com.apple.Preview" if copy else "com.apple.iWork.Numbers"
            q.CGEventGetIntegerValueField.return_value = 8 if copy else 9
            q.CGEventTapCreate.call_args.args[-2](None, 10, object(), None)

        cf.CFRunLoopRunInMode.side_effect = tick
        shot = MagicMock(return_value=b"synthetic")
        modules = dict(AppKit=kit, ApplicationServices=ax, Quartz=q, CoreFoundation=cf)
        with (tempfile.TemporaryDirectory() as temp,
              patch.dict("sys.modules", modules), patch("sys.platform", "darwin"),
              patch.dict("os.environ", {"MOCK_MODE": "false"}),
              patch("backend.watch.teach_mac.MacSystem", return_value=mac),
              patch("backend.watch.teach_mac.ScreencaptureShot", return_value=shot)):
            root = Path(temp)
            capture(root, ["Mail"], lambda: {"save": "Test"} if state["tick"] == 2 else None,
                    lambda **event: None, record, all_apps=True)
            steps = next(iter(eligible(root, ["Mail"], all_apps=True).values()))[0]["steps"]
            self.assertEqual([(s["app"], s["kind"]) for s in steps], [("Vorschau", "copy"), ("Numbers", "paste")])
            self.assertEqual(steps[0]["slot"], steps[1]["slot"])
            self.assertEqual(shot.call_count, 2)
