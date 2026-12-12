"""Stage-only privacy tests. Never call macOS, even when running on a Mac."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

ROOT = Path(sys.argv.pop())
sys.path.insert(0, str(ROOT))
from backend.api.server import PipApp
from backend.watch.axtext import TextBounds, TextResult
from backend.watch.macos import MacSystem, _AxTextAccessor
from desktop_macos.watch import MacReader, current_signal, make_watcher
from desktop_macos import worker


class FakeReader:
    app = "TextEdit"
    idle = 0
    title = "INV-204 invoice"
    text = "Invoice INV-204. We expect to pay soon."
    reads = 0

    def front_app(self):
        return self.app, 42

    def window(self, pid):
        self.reads += 1
        return self.title, 7

    def focused(self, pid):
        return None

    def window_text(self, pid, bounds):
        return TextResult(text=self.text)

    def idle_ms(self):
        return self.idle

    def accessibility_ok(self):
        return True


class PrivacyTests(unittest.TestCase):
    def setUp(self):
        self.reader = FakeReader()
        self.api = PipApp()
        self.calls = []
        handle = self.api.handle

        def record(method, path, body):
            self.calls.append(path)
            return handle(method, path, body)
        self.api.handle = record
        self.watcher = make_watcher(["TextEdit"], self.reader, self.api)
        self.watcher.clock_ms = lambda: self.reader.idle

    def pause(self):
        self.watcher.tick()
        self.reader.idle = 2100
        self.watcher.tick()
        self.watcher.tick()

    def test_allowed_only_in_process_notice_and_no_window_content_on_stdio(self):
        self.assertIsNone(self.watcher.screenshot)
        self.pause()
        self.assertEqual(self.calls, ["/api/v1/notice"])
        self.assertEqual(current_signal(self.watcher), "invoice")
        self.reader.app = "Other"
        self.watcher.tick()
        self.assertIsNone(current_signal(self.watcher))

    def test_other_app_is_not_inspected(self):
        self.reader.app = "Mail"
        self.pause()
        self.assertEqual((self.reader.reads, self.calls), (0, []))

    def test_no_accessibility_and_no_apps_fail_closed(self):
        for apps in ([], ["Terminal"], ["Mail,Numbers"]):
            with self.assertRaises(PermissionError):
                make_watcher(apps, self.reader, self.api)
        self.reader.accessibility_ok = lambda: False
        with self.assertRaises(PermissionError):
            make_watcher(["Mail"], self.reader, self.api)

    def test_no_private_title_or_secret(self):
        self.reader.title = "Private Browsing"
        self.pause()
        self.assertEqual(self.calls, [])
        self.assertEqual(self.watcher.poster({"app": "TextEdit", "window_title": "Invoice",
                                              "visible_text": "password field"}), {})
        self.assertEqual(self.calls, [])

    def test_even_remaining_text_from_a_secure_window_is_held_back(self):
        reader = MacReader.__new__(MacReader)
        for result in (TextResult(text="invoice", skipped_secure=1), TextResult(text="password")):
            with patch.object(MacSystem, "window_text", return_value=result):
                self.assertEqual(reader.window_text(42, TextBounds()).text, "")
        self.assertIsNone(reader.focused(42))

    def test_secure_role_and_subrole_never_read_values(self):
        for key in ("AXRole", "AXSubrole"):
            attrs = {"AXRole": "AXTextField", "AXSubrole": "", key: "AXSecureTextField"}
            reader = MacReader.__new__(MacReader)
            reader._ax_string = lambda node, attr: attrs[attr]  # Any value query fails the test.
            self.assertEqual(_AxTextAccessor(reader).describe(1).strings, ())

    def test_name_alone_cannot_authorize_another_bundle(self):
        reader = MacReader.__new__(MacReader)
        reader.selected = {"TextEdit"}
        with patch.object(MacSystem, "front_app", return_value=("TextEdit", 42)), \
                patch("desktop_macos.watch.bundle_id", return_value="example.other"):
            self.assertIsNone(reader.front_app())

    def test_worker_network_guard(self):
        for event in ("socket.connect", "socket.bind", "socket.getaddrinfo", "socket.sendto"):
            with self.assertRaises(PermissionError):
                worker.offline(event, ())

    def test_permission_report_exposes_only_flags(self):
        def fake(args, env, log):
            self.assertEqual((args, env), (["--check"], {}))
            log("Responsible app (pid 111): /private/example")
            log("Accessibility:    NOT usable")
            log("Screen Recording: usable")
            return 0
        with patch("backend.watch.cli.main", fake), patch.object(worker, "emit") as output:
            worker.check()
            output.assert_called_once_with({"checked": True, "accessibility": False, "screen": True})


if __name__ == "__main__":
    unittest.main()
