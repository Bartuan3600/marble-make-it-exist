"""Portable fake-only checks. No Win32 calls, active windows or app profiles."""
import contextlib
import io
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

if "--bundled" in sys.argv:
    sys.argv.remove("--bundled")  # Use only the embedded interpreter's isolated ._pth.
else:
    ROOT = Path(__file__).resolve().parents[2]
    sys.path.insert(0, str(ROOT / "desktop-windows"))
    sys.path.insert(0, str(ROOT))
from backend.watch.windows import (  # noqa: E402
    NativeReader, WindowsWatch, WindowState, allowed_apps, idle_delta, local_poster, main, safe_text,
)
from watch_worker import offline, run  # noqa: E402

APP = WindowState("chrome", pid=11, window_id=101)
SECOND = WindowState("chrome", pid=11, window_id=102)
PRIVATE = WindowState("private", pid=12, window_id=103)
TEXT = "Invoice INV-204. We will pay on 2026-12-17."


class Reader:
    def __init__(self):
        self.window, self.idle_ms, self.text = APP, 0, TEXT
        self.reads, self.polls = 0, 0
        self.during_read = lambda: None

    def foreground(self):
        return self.window

    def idle(self):
        self.polls += 1
        return self.idle_ms

    def read(self, window):
        assert window in (APP, SECOND)
        self.reads += 1
        self.during_read()
        return self.text


class WindowsTests(unittest.TestCase):
    def setUp(self):
        self.reader = Reader()
        self.events = []
        self.watch = WindowsWatch("Chrome.exe", self.reader, self.post, lambda: self.now)

    def post(self, event):
        self.events.append(event)
        return {"decision": "offer", "pill_text": "synthetic reply"}

    def tick(self, now, idle):
        self.now, self.reader.idle_ms = now, idle
        return self.watch.tick()

    def test_explicit_names_only(self):
        self.assertEqual(allowed_apps(" Outlook,Chrome.exe,EXCEL,Slack,CHROME "),
                         ["chrome", "excel", "outlook", "slack"])
        for bad in ("", " ", "*,Chrome", "foo,,bar", r"C:\tools\app.exe", ".exe",
                    "chrome/", "chrome.", "chrome.exe -p", "Chrome,Bitwarden.exe", "CREDENTIALUIBROKER", "KeePassXC",
                    "chrome\nprivate", "App," * 16 + "A"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                WindowsWatch(bad, self.reader)

    def test_no_cli_default_or_implicit_send(self):
        for args in ([], ["--dry-run"], ["--apps", "Chrome"]):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                main(args)
        with patch("backend.watch.windows.NativeReader") as native, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(main(["--apps", "*", "--dry-run"]), 1)
            native.assert_not_called()

    def test_disallowed_windows_are_not_sampled(self):
        for window in (None, PRIVATE, WindowState("chrome-helper", pid=9, window_id=8)):
            self.reader.window = window
            self.tick(0, 0)
            self.tick(6000, 6000)
        self.assertEqual((self.reader.reads, self.reader.polls, self.events), (0, 0, []))

    def test_requires_stable_window_and_activity(self):
        self.tick(0, 100000)
        self.tick(3000, 103000)
        self.assertEqual(self.reader.reads, 0)
        self.tick(3100, 1)
        self.tick(5000, 1901)
        self.assertEqual(self.reader.reads, 0)
        self.assertEqual(self.tick(5100, 2001), "suggestion")
        self.tick(30000, 26901)
        self.assertEqual(self.reader.reads, 1)
        self.assertEqual(len(self.events), 1)
        event = self.events[0]
        self.assertEqual(event["case_id"], "INV-204")
        self.assertEqual(event["visible_text"], TEXT)
        self.assertEqual(event["window_title"], "")
        self.assertEqual(event["surface"], "desktop")
        self.assertFalse(event["user_typing"])
        self.assertNotIn("screenshot_b64", event)

    def test_window_handles_reset_even_for_same_app(self):
        self.tick(0, 0)
        self.reader.window = SECOND
        self.tick(1800, 20)
        self.tick(3800, 1999)
        self.assertEqual(self.reader.reads, 0)
        self.assertEqual(self.tick(3900, 2100), "suggestion")

    def test_private_switch_and_unavailable_idle_reset_pause(self):
        self.tick(0, 0)
        self.reader.window = PRIVATE
        self.tick(1000, 1000)
        self.reader.window = APP
        self.tick(2000, 0)
        self.tick(3900, None)
        self.tick(4000, 2000)
        self.assertEqual(self.reader.reads, 0)

    def test_suppress_changed_window_or_new_input_mid_read(self):
        for prop, value in [("window", PRIVATE), ("idle_ms", 0), ("idle_ms", None)]:
            with self.subTest(prop=prop):
                self.setUp()
                self.tick(0, 0)
                self.reader.during_read = lambda: setattr(self.reader, prop, value)
                self.assertIsNone(self.tick(2000, 2000))
                self.assertFalse(self.events)

    def test_redact_markers_values_and_oversize_samples(self):
        for marker in ["password", "PIN", "credit card number", "one-time code", "Token",
                       "secret", "passwort", "API key", "Bearer example", "1234 5678 9012 3456",
                       "OTP", "123456", "***", "x" * 4001, "\0"]:
            with self.subTest(marker=marker):
                self.assertEqual(safe_text(TEXT + "\n" + marker), "")
        self.reader.text = "password\nsynthetic value"
        self.tick(0, 0)
        self.assertIsNone(self.tick(2200, 2200))
        self.assertFalse(self.events)

    def test_cooldown_dedup_and_changed_content(self):
        self.tick(0, 0)
        self.tick(2000, 2000)
        self.tick(8000, 2000)
        self.assertEqual(len(self.events), 1)
        self.reader.text = "New invoice INV-118 due soon"
        self.tick(10000, 2000)
        self.assertEqual(len(self.events), 1)
        self.tick(22100, 14100)
        self.assertEqual(len(self.events), 2)
        self.assertEqual(self.events[-1]["case_id"], "INV-118")

    def test_dry_run_never_returns_or_prints_raw_text(self):
        self.watch.post = None
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.tick(0, 0)
            self.assertEqual(self.tick(2000, 2000), "dry-run")
        self.assertFalse(out.getvalue())
        self.assertFalse(self.events)
        self.assertNotIn(TEXT, repr(vars(self.watch)))

    def test_dword_rollover(self):
        self.assertEqual(idle_delta(32, 0xFFFFFFF0), 48)

    def test_native_identity_and_handle_cleanup_with_fake_win32(self):
        # Bypass __init__ so no system DLL is bound or called on any platform.
        native = object.__new__(NativeReader)
        closed = []
        native.front = lambda: APP.window_id
        native.open = lambda access, inherit, pid: 123 if (access, inherit, pid) == (0x1000, False, APP.pid) else 0
        native.close = closed.append

        def owner(hwnd, pid):
            pid._obj.value = APP.pid
            return 1

        def image(handle, flags, name, size):
            name.value = "Chrome.EXE"
            return True

        native.owner, native.image = owner, image
        self.assertEqual(native.foreground(), APP)
        native.front = unittest.mock.Mock(side_effect=[APP.window_id, PRIVATE.window_id])
        self.assertIsNone(native.foreground())
        native.front = lambda: APP.window_id
        native.image = lambda *args: False
        self.assertIsNone(native.foreground())
        self.assertEqual(closed, [123, 123, 123])
        native.input = lambda info: False
        self.assertIsNone(native.idle())

    def test_loopback_only_and_no_redirects(self):
        for url in ["https://127.0.0.1:8000", "http://localhost:8000", "http://127.0.0.1.evil:80",
                    "http://127.0.0.1:8080/a", "http://user@127.0.0.1:80", "http://127.0.0.1:65536",
                    "http://127.0.0.1:0", "http://127.0.0.1:80?"]:
            with self.subTest(url=url), self.assertRaises(ValueError):
                local_poster(url)
        with patch("backend.watch.windows.http.client.HTTPConnection") as factory:
            connection = factory.return_value
            response = connection.getresponse.return_value
            response.status = 302
            with self.assertRaises(RuntimeError):
                local_poster("http://127.0.0.1:8000")({"synthetic": True})
            factory.assert_called_once_with("127.0.0.1", 8000, timeout=3)
            self.assertEqual(connection.request.call_args.args[:2], ("POST", "/api/v1/notice"))
            connection.close.assert_called_once()
            response.read.assert_not_called()

    def test_packaged_watch_rejects_network_operations(self):
        for event in ("socket.connect", "socket.bind", "socket.getaddrinfo", "socket.sendto"):
            with self.subTest(event=event), self.assertRaises(PermissionError):
                offline(event, ())
        offline("open", ())

    def test_worker_refuses_to_start_without_consent(self):
        for config in ({"apps": "Chrome"}, {"apps": "", "consent": True}, {"apps": "*", "consent": True}):
            with self.assertRaises(ValueError):
                run(io.StringIO(json.dumps(config) + "\n"), self.fail, lambda path: self.fail())

    def test_private_worker_real_mock_api_with_fake_reader_and_eof(self):
        messages = []
        config = json.dumps({"apps": "Chrome", "consent": True})
        reader = self.reader
        ticks = iter([0, 2200])

        # Supply only a fake reader and fake monotonic clock to the packaged
        # protocol. No network, installed app or user-configured database.
        def factory(apps, source, post):
            return WindowsWatch(apps, source, post, lambda: next(ticks))

        with patch.dict(os.environ, {"MOCK_MODE": "true"}, clear=True), \
                patch("watch_worker.WindowsWatch", side_effect=factory):
            self.reader.idle_ms = 0
            # Advance idle before each read, independent of the detector clock.
            self.reader.idle = unittest.mock.Mock(side_effect=[0, 2200, 2200])
            run(io.StringIO(config + "\npoll\npoll\n"), messages.append, lambda path: reader)
        self.assertEqual(messages[:2], ["ready", "idle"])
        self.assertIn(messages[2], ["suggestion", "quiet"])
        self.assertEqual(len(messages), 3)
        self.assertNotIn(TEXT, repr(messages))


if __name__ == "__main__":
    unittest.main()
