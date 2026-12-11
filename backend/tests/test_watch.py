"""Mac watcher: pure logic with fakes. No osascript, screencapture, screen or network."""

from __future__ import annotations

import base64
import os
import subprocess
import unittest
import unittest.mock

from backend.watch import cli
from backend.watch.core import (
    MAX_SCREENSHOT_B64,
    OTHER_APP,
    AllowList,
    CountingStepSink,
    MomentDetector,
    StepRecorder,
    StepSink,
    WatchConfig,
    Watcher,
    WindowState,
    build_notice_event,
    check_base_url,
    compile_case_regex,
    default_base_url,
    describe_decision,
    describe_event,
    extract_case_id,
    fallback_case_id,
    parse_apps,
)
from backend.watch.macos import ScreencaptureShot, parse_ioreg_idle_ms, parse_lsappinfo

INV = WindowState(app="Safari", title="Invoice INV-204 — Marble", pid=7, window_id=42)


class FakeClock:
    def __init__(self, t=0):
        self.t = t

    def __call__(self):
        return self.t


class FakeSystem:
    """Stands in for MacSystem: front app, window title, focus, idle, permissions."""

    def __init__(self, app="Safari", title="Invoice INV-204 — Marble", pid=7, window_id=42):
        self.app, self.title, self.pid, self.window_id = app, title, pid, window_id
        self.idle = 0
        self.focus = ("AXTextArea", "Reply")
        self.window_calls = 0
        self.focus_calls = 0

    def front_app(self):
        return (self.app, self.pid) if self.app else None

    def window(self, pid):
        self.window_calls += 1
        return self.title, self.window_id

    def focused(self, pid):
        self.focus_calls += 1
        return self.focus

    def idle_ms(self):
        return self.idle

    def screen_recording_ok(self):
        return False

    def accessibility_ok(self):
        return True


class ListSink(StepSink):
    def __init__(self):
        self.steps = []

    def emit(self, step):
        self.steps.append(step)


def make_watcher(system, clock, apps=("Safari",), dry_run=False, shot=None, poster=None, **kw):
    logs = []
    sink = ListSink()
    w = Watcher(
        WatchConfig(apps=list(apps), dry_run=dry_run, session_id="s-test", **kw),
        reader=system,
        idle_ms=system.idle_ms,
        clock_ms=clock,
        wall_ms=lambda: 1_700_000_000_000 + clock.t,
        screenshot=shot,
        poster=poster,
        sink=sink,
        log=logs.append,
        async_post=False,
    )
    return w, logs, sink


def drive(watcher, system, clock, idle_series, step_ms=300):
    """Each item: idle value for one tick; clock advances step_ms after each tick."""
    fired = []
    for idle in idle_series:
        system.idle = idle
        event = watcher.tick()
        if event:
            fired.append((clock.t, event))
        clock.t += step_ms
    return fired


def pause_after_typing(ticks_typing=3, ticks_idle=10, step_ms=300):
    return [100] * ticks_typing + [step_ms * (i + 1) for i in range(ticks_idle)]


class DetectorTests(unittest.TestCase):
    def test_fires_once_after_pause_following_activity(self):
        d = MomentDetector(pause_ms=2000)
        results = []
        t = 0
        for idle in [100, 200] + list(range(300, 4000, 300)):
            results.append(d.update(t, INV, idle, allowed=True, case_id="INV-204"))
            t += 300
        fires = [r for r in results if r.fire]
        self.assertEqual(len(fires), 1)
        first = next(i for i, r in enumerate(results) if r.fire)
        self.assertEqual(results[first - 1].reason, "waiting_for_pause")
        self.assertEqual(results[-1].reason, "already_fired")

    def test_never_fires_while_typing(self):
        d = MomentDetector(pause_ms=600)
        for t in range(0, 20000, 300):
            v = d.update(t, INV, 250, allowed=True)
            self.assertFalse(v.fire)
            self.assertEqual(v.reason, "user_active")

    def test_floor_is_600_even_if_configured_lower(self):
        d = MomentDetector(pause_ms=100, floor_ms=50)
        self.assertEqual(d.floor_ms, 600)
        self.assertEqual(d.pause_ms, 600)
        self.assertFalse(d.update(0, INV, 599, True).fire)

    def test_window_that_appears_while_user_is_away_does_not_fire(self):
        d = MomentDetector(pause_ms=2000)
        # user idle for a minute; a window pops up by itself
        verdicts = [d.update(60000 + i * 300, INV, 60000 + i * 300, True) for i in range(20)]
        self.assertFalse(any(v.fire for v in verdicts))
        self.assertEqual(verdicts[-1].reason, "no_activity_in_window")

    def test_window_switch_resets_and_needs_stability(self):
        d = MomentDetector(pause_ms=2000, cooldown_ms=0)
        other = WindowState(app="Safari", title="Invoice INV-205")
        t = 0
        for idle in [100] + list(range(400, 2900, 300)):
            d.update(t, INV, idle, True)
            t += 300
        self.assertTrue(d.fired)
        # switch (the click happened 200 ms ago), then pause
        v = d.update(t, other, 200, True)
        self.assertEqual(v.reason, "user_active")
        fires = []
        for i in range(1, 12):
            fires.append(d.update(t + i * 300, other, 200 + i * 300, True))
        self.assertEqual(sum(v.fire for v in fires), 1)

    def test_cooldown_blocks_second_window(self):
        d = MomentDetector(pause_ms=600, cooldown_ms=10000)
        d.update(0, INV, 100, True)
        self.assertTrue(d.update(700, INV, 800, True).fire)
        other = WindowState(app="Safari", title="Other")
        d.update(1000, other, 100, True)
        self.assertEqual(d.update(1900, other, 1000, True).reason, "cooldown")
        d.update(11000, other, 100, True)
        self.assertTrue(d.update(11800, other, 900, True).fire)

    def test_not_allowed_and_waved_off(self):
        d = MomentDetector(pause_ms=600)
        d.update(0, INV, 100, False)
        self.assertEqual(d.update(900, INV, 1000, False).reason, "app_not_allowed")
        d2 = MomentDetector(pause_ms=600)
        d2.update(0, INV, 100, True, "INV-204", {"INV-204"})
        self.assertEqual(d2.update(900, INV, 1000, True, "INV-204", {"INV-204"}).reason, "case_waved_off")
        self.assertEqual(d2.update(1200, INV, 1300, True, "INV-204", {"INV-204"}).reason, "already_fired")

    def test_no_window(self):
        self.assertEqual(MomentDetector().update(0, None, 5000, True).reason, "no_window")


class SmallPartsTests(unittest.TestCase):
    def test_allow_list(self):
        allow = AllowList(parse_apps(" Safari , numbers,,"))
        self.assertTrue(allow.allows("safari"))
        self.assertTrue(allow.allows("Numbers"))
        self.assertFalse(allow.allows("Safari Technology Preview"))
        self.assertFalse(allow.allows(""))
        self.assertFalse(AllowList([]))
        self.assertFalse(AllowList([]).allows("Safari"))

    def test_case_id_regex(self):
        rx = compile_case_regex(None)
        self.assertEqual(extract_case_id("Invoice INV-204 — Marble", rx), "INV-204")
        self.assertEqual(extract_case_id("Purchase P-104", rx), "P-104")
        self.assertEqual(extract_case_id("Untitled", rx), "")
        self.assertEqual(extract_case_id("", rx), "")
        custom = compile_case_regex(r"Order #(\d+)")
        self.assertEqual(extract_case_id("Order #5512 - Numbers", custom), "5512")
        self.assertEqual(extract_case_id("ticket abc", compile_case_regex(r"abc")), "abc")

    def test_fallback_case_id_is_stable_and_hides_title(self):
        a = fallback_case_id(WindowState("Numbers", "Q3 salaries.numbers"))
        self.assertEqual(a, fallback_case_id(WindowState("Numbers", "Q3 salaries.numbers")))
        self.assertNotEqual(a, fallback_case_id(WindowState("Numbers", "Budget.numbers")))
        self.assertTrue(a.startswith("desktop-"))
        self.assertNotIn("salaries", a)

    def test_base_url_guard(self):
        self.assertEqual(check_base_url("http://127.0.0.1:8000/"), "http://127.0.0.1:8000")
        self.assertEqual(check_base_url("http://localhost:8010"), "http://localhost:8010")
        self.assertEqual(check_base_url("http://[::1]:8000"), "http://[::1]:8000")
        for bad in ("http://192.168.1.5:8000", "https://api.example.com", "http://127.0.0.1.evil.com"):
            with self.assertRaises(ValueError):
                check_base_url(bad)
        self.assertEqual(check_base_url("https://api.example.com", allow_remote=True), "https://api.example.com")
        for broken in ("ftp://127.0.0.1", "127.0.0.1:8000", "file:///etc/passwd"):
            with self.assertRaises(ValueError):
                check_base_url(broken, allow_remote=True)

    def test_default_base_url_uses_port_offset(self):
        self.assertEqual(default_base_url({}), "http://127.0.0.1:8000")
        self.assertEqual(default_base_url({"API_PORT": "8000", "PORT_OFFSET": "40"}), "http://127.0.0.1:8040")

    def test_parsers(self):
        text = '"Google Chrome" ASN:0x0-0x1a01a: (in front) \n    bundleID=[ NULL ] \n    pid = 865 !cgsConnection\n'
        self.assertEqual(parse_lsappinfo(text), ("Google Chrome", 865))
        self.assertIsNone(parse_lsappinfo(""))
        self.assertIsNone(parse_lsappinfo('[ NULL ]  [ NULL ]\n pid = 3'))
        self.assertEqual(parse_ioreg_idle_ms('  |   "HIDIdleTime" = 74598458123\n'), 74598)
        self.assertIsNone(parse_ioreg_idle_ms("nothing"))

    def test_describe(self):
        ev = build_notice_event("s", INV, 2100, "INV-204", screenshot=b"x" * 30)
        line = describe_event(ev)
        self.assertNotIn(ev["screenshot_b64"], line)
        self.assertIn("<40 chars>", line)
        self.assertEqual(
            describe_decision("INV-204", {"decision": "stay_silent", "reason_silent": "unknown_workflow"}),
            "notice INV-204 -> stay_silent (unknown_workflow)",
        )


class EventTests(unittest.TestCase):
    REQUIRED = ("session_id", "surface", "workflow_hint", "case_id", "idle_ms", "user_typing")

    def test_event_matches_contract(self):
        ev = build_notice_event("s1", INV, 2345, "INV-204", {"INV-1", "INV-1"}, b"\xff\xd8jpeg")
        for k in self.REQUIRED:
            self.assertIn(k, ev)
        self.assertEqual(ev["surface"], "desktop")
        self.assertEqual(ev["workflow_hint"], "unknown")
        self.assertEqual(ev["case_id"], "INV-204")
        self.assertEqual(ev["case_title"], INV.title)
        self.assertIs(ev["user_typing"], False)
        self.assertIsInstance(ev["idle_ms"], int)
        self.assertEqual(ev["waved_off_cases"], ["INV-1"])
        self.assertEqual(base64.b64decode(ev["screenshot_b64"]), b"\xff\xd8jpeg")

    def test_no_screenshot_and_fallbacks(self):
        ev = build_notice_event("s1", WindowState("Numbers"), -5, "")
        self.assertNotIn("screenshot_b64", ev)
        self.assertEqual(ev["case_title"], "Numbers")
        self.assertTrue(ev["case_id"].startswith("desktop-"))
        self.assertEqual(ev["idle_ms"], 0)

    def test_oversized_screenshot_is_dropped(self):
        ev = build_notice_event("s1", INV, 1000, "INV-204", screenshot=b"x" * (MAX_SCREENSHOT_B64))
        self.assertNotIn("screenshot_b64", ev)

    def test_backend_accepts_watcher_event(self):
        """The real API handler validates and answers the event (MOCK_MODE, in-process)."""
        os.environ["MOCK_MODE"] = "true"
        from backend.api.server import PipApp

        app = PipApp()
        for window, case in ((INV, "INV-204"), (WindowState("Numbers", "Budget"), "")):
            status, body = app.handle("POST", "/api/v1/notice", build_notice_event("s1", window, 2100, case))
            self.assertEqual(status, 200, body)
            self.assertIn(body["decision"], ("offer", "ask_mid_run", "stay_silent"))


class WatcherTests(unittest.TestCase):
    def test_posts_one_notice_with_screenshot(self):
        sys_, clock = FakeSystem(), FakeClock()
        posted, shots = [], []

        def shot(window_id):
            shots.append(window_id)
            return b"jpegbytes"

        def poster(ev):
            posted.append(ev)
            return {"decision": "stay_silent", "reason_silent": "unknown_workflow"}

        w, logs, _ = make_watcher(sys_, clock, shot=shot, poster=poster)
        fired = drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(len(fired), 1)
        self.assertEqual(shots, [42])
        self.assertEqual(len(posted), 1)
        ev = posted[0]
        self.assertEqual((ev["surface"], ev["case_id"], ev["session_id"]), ("desktop", "INV-204", "s-test"))
        self.assertGreaterEqual(ev["idle_ms"], 2000)
        self.assertEqual(base64.b64decode(ev["screenshot_b64"]), b"jpegbytes")
        self.assertIn("notice INV-204 -> stay_silent (unknown_workflow)", logs)

    def test_dry_run_takes_no_screenshot_and_posts_nothing(self):
        sys_, clock = FakeSystem(), FakeClock()
        boom = unittest.mock.Mock(side_effect=AssertionError("must not be called"))
        w, logs, _ = make_watcher(sys_, clock, dry_run=True, shot=boom, poster=boom)
        fired = drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(len(fired), 1)
        boom.assert_not_called()
        self.assertNotIn("screenshot_b64", fired[0][1])
        self.assertTrue(any(line.startswith("[dry-run] {") for line in logs))

    def test_other_apps_are_not_read_or_noticed(self):
        sys_, clock = FakeSystem(app="Messages", title="secret chat"), FakeClock()
        poster = unittest.mock.Mock()
        w, _, sink = make_watcher(sys_, clock, poster=poster)
        fired = drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(fired, [])
        poster.assert_not_called()
        self.assertEqual(sys_.window_calls, 0)
        self.assertEqual(sys_.focus_calls, 0)
        self.assertEqual(sink.steps[0]["app"], OTHER_APP)
        self.assertEqual(sink.steps[0]["window_title"], "")
        self.assertNotIn("secret", repr(sink.steps))

    def test_missing_screenshot_is_reported_once(self):
        sys_, clock = FakeSystem(), FakeClock()
        posted = []
        w, logs, _ = make_watcher(
            sys_, clock, shot=lambda wid: None, poster=lambda ev: posted.append(ev) or {"decision": "stay_silent"},
            cooldown_ms=0,
        )
        drive(w, sys_, clock, pause_after_typing())
        sys_.title = "Invoice INV-205"
        drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(len(posted), 2)
        self.assertTrue(all("screenshot_b64" not in ev for ev in posted))
        self.assertEqual(sum("no screenshot" in line for line in logs), 1)

    def test_post_failure_does_not_stop_the_loop(self):
        sys_, clock = FakeSystem(), FakeClock()

        def poster(ev):
            raise OSError("connection refused")

        w, logs, _ = make_watcher(sys_, clock, poster=poster)
        drive(w, sys_, clock, pause_after_typing())
        self.assertTrue(any("post failed" in line for line in logs))
        self.assertEqual(w.notice_count, 1)

    def test_waved_off_case_is_not_sent_but_listed(self):
        sys_, clock = FakeSystem(), FakeClock()
        posted = []
        w, _, _ = make_watcher(
            sys_, clock, poster=lambda ev: posted.append(ev) or {"decision": "stay_silent"},
            waved_off={"INV-204"}, cooldown_ms=0,
        )
        drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(posted, [])
        sys_.title = "Invoice INV-300"
        drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(len(posted), 1)
        self.assertEqual(posted[0]["waved_off_cases"], ["INV-204"])

    def test_steps_record_switches_and_focus(self):
        sys_, clock = FakeSystem(), FakeClock()
        w, _, sink = make_watcher(sys_, clock, dry_run=True)
        drive(w, sys_, clock, [100, 100])
        sys_.focus = ("AXButton", "Send")
        drive(w, sys_, clock, [100])
        sys_.title = "Invoice INV-205"
        drive(w, sys_, clock, [100])
        sys_.app, sys_.title = "Finder", "Downloads"
        drive(w, sys_, clock, [100])
        kinds = [s["kind"] for s in sink.steps]
        self.assertEqual(kinds, ["app_switch", "focus", "focus", "window_switch", "focus", "app_switch"])
        self.assertEqual(sink.steps[2]["role"], "AXButton")
        self.assertEqual(sink.steps[-1]["app"], OTHER_APP)
        self.assertTrue(all(isinstance(s["ts_ms"], int) for s in sink.steps))
        self.assertEqual(list(w.steps.steps), sink.steps)

    def test_counting_sink_logs_counts_only(self):
        logs = []
        sink = CountingStepSink(logs.append)
        rec = StepRecorder(sink, wall_ms=lambda: 1)
        rec.observe(INV, True, ("AXTextArea", "Reply"))
        rec.observe(WindowState("Safari", "x"), True)
        sink.close()
        self.assertEqual(logs, ["steps: app_switch=1 focus=1 window_switch=1"])

    def test_step_list_is_bounded(self):
        rec = StepRecorder(ListSink(), wall_ms=lambda: 1, maxlen=5)
        for i in range(20):
            rec.observe(WindowState("Safari", f"t{i}"), True)
        self.assertEqual(len(rec.steps), 5)

    def test_run_stops_after_duration_and_prints_stats(self):
        sys_, clock = FakeSystem(), FakeClock()
        logs = []
        w = Watcher(
            WatchConfig(apps=["Safari"], dry_run=True), sys_, sys_.idle_ms, clock, lambda: 0,
            sink=CountingStepSink(logs.append), log=logs.append,
        )
        w.run(duration_s=0.05, sleep=lambda s: None)
        self.assertTrue(any(line.startswith("ticks: ") for line in logs))
        self.assertTrue(any(line.startswith("steps: ") for line in logs))


class ScreenshotTests(unittest.TestCase):
    def test_temp_file_is_deleted_and_commands_are_window_only(self):
        calls = []

        def fake_run(args, **kw):
            calls.append(args)
            out = args[-1]
            with open(out, "wb") as fh:
                fh.write(b"JPEG")
            return subprocess.CompletedProcess(args, 0)

        data = ScreencaptureShot(max_px=800, quality=50, run=fake_run)(42)
        self.assertEqual(data, b"JPEG")
        self.assertEqual(calls[0][:6], ["screencapture", "-x", "-o", "-l", "42", "-t"])
        self.assertIn("800", calls[1])
        self.assertFalse(os.path.exists(os.path.dirname(calls[0][-1])))

    def test_no_window_id_means_no_capture(self):
        run = unittest.mock.Mock()
        self.assertIsNone(ScreencaptureShot(run=run)(None))
        run.assert_not_called()

    def test_failed_capture_returns_none_and_cleans_up(self):
        calls = []

        def fake_run(args, **kw):
            calls.append(args)
            return subprocess.CompletedProcess(args, 1)

        self.assertIsNone(ScreencaptureShot(run=fake_run)(42))
        self.assertEqual(len(calls), 1)
        self.assertFalse(os.path.exists(os.path.dirname(calls[0][-1])))


class CliTests(unittest.TestCase):
    def run_cli(self, argv, env=None):
        logs = []
        code = cli.main(argv, env=env or {}, log=logs.append, system_factory=FakeSystem)
        return code, "\n".join(logs)

    def test_off_by_default(self):
        code, out = self.run_cli(["--apps", "Safari"])
        self.assertEqual(code, 0)
        self.assertIn("OFF", out)

    def test_env_turns_on_but_needs_apps(self):
        code, out = self.run_cli([], env={"PIP_WATCH": "1"})
        self.assertEqual(code, 2)
        self.assertIn("--apps", out)

    def test_refuses_remote_api(self):
        code, out = self.run_cli(["--on", "--apps", "Safari", "--api", "http://10.0.0.2:8000"])
        self.assertEqual(code, 2)
        self.assertIn("refusing", out)

    def test_dry_run_with_fake_system_explains_permissions(self):
        code, out = self.run_cli(["--on", "--dry-run", "--apps", "Safari", "--duration", "0.05", "--interval-ms", "50"])
        self.assertEqual(code, 0)
        self.assertIn("Screen Recording", out)
        self.assertIn("Privacy & Security > Accessibility", out)
        self.assertIn("Found: Screen Recording NO, Accessibility yes.", out)
        self.assertIn("dry-run", out)
        self.assertIn("ticks: ", out)


if __name__ == "__main__":
    unittest.main()


# ---------------------------------------------------------------- #51: AX text, re-fire, --check

from backend.watch.axtext import (  # noqa: E402
    AxNode,
    TextAccessor,
    TextBounds,
    TextResult,
    collect_text,
    fingerprint,
    preview,
    want_screenshot,
)
from backend.watch.macos import app_bundle_from_path, check_report  # noqa: E402


class FakeTree(TextAccessor):
    """Nodes are dicts: role, subrole, strings, kids. Counts reads of secure values."""

    def __init__(self):
        self.described = []

    def describe(self, node):
        self.described.append(node)
        return AxNode(node["role"], node.get("subrole", ""), tuple(node.get("strings", ())), node.get("secure", False))

    def children(self, node):
        return node.get("kids", [])


def n(role, *strings, kids=(), **kw):
    return {"role": role, "strings": strings, "kids": list(kids), **kw}


WINDOW = n(
    "AXWindow", "Window title is not read from containers",
    kids=[
        n("AXStaticText", "Invoice INV-204"),
        n("AXGroup", kids=[
            n("AXStaticText", "Due 12 Dec"),
            n("AXTextField", "draft reply", "Reply"),
            n("AXSecureTextField", "hunter2"),
            n("AXTextField", "s3cret", subrole="AXSecureTextField"),
            n("AXButton", "", "Send"),
            n("AXStaticText", "Invoice INV-204"),  # duplicate
        ]),
        n("AXCell", "  Amount   1,200 EUR  "),
    ],
)


class AxTextTests(unittest.TestCase):
    def test_reading_order_dedupe_and_roles(self):
        r = collect_text(WINDOW, FakeTree())
        self.assertEqual(
            r.text.split("\n"),
            ["Invoice INV-204", "Due 12 Dec", "draft reply", "Reply", "Send", "Amount 1,200 EUR"],
        )
        self.assertEqual(r.stopped, "")
        self.assertNotIn("Window title", r.text)

    def test_secure_fields_skipped(self):
        r = collect_text(WINDOW, FakeTree())
        self.assertNotIn("hunter2", r.text)
        self.assertNotIn("s3cret", r.text)
        self.assertEqual(r.skipped_secure, 2)
        hidden = n("AXGroup", kids=[n("AXStaticText", "x", secure=True, kids=[n("AXStaticText", "inside")])])
        self.assertEqual(collect_text(hidden, FakeTree()).text, "")

    def test_char_bound(self):
        root = n("AXGroup", kids=[n("AXStaticText", "a" * 30), n("AXStaticText", "b" * 30)])
        r = collect_text(root, FakeTree(), TextBounds(max_chars=40))
        self.assertEqual(len(r.text), 40)
        self.assertEqual(r.stopped, "chars")
        self.assertTrue(r.text.startswith("a" * 30 + "\n" + "b"))

    def test_node_bound(self):
        root = n("AXGroup", kids=[n("AXStaticText", f"t{i}") for i in range(100)])
        tree = FakeTree()
        r = collect_text(root, tree, TextBounds(max_nodes=10))
        self.assertEqual(r.nodes, 10)
        self.assertEqual(len(tree.described), 10)
        self.assertEqual(r.stopped, "nodes")

    def test_depth_bound_keeps_siblings(self):
        deep = n("AXStaticText", "too deep")
        for _ in range(5):
            deep = n("AXGroup", kids=[deep])
        root = n("AXGroup", kids=[deep, n("AXStaticText", "shallow")])
        r = collect_text(root, FakeTree(), TextBounds(max_depth=3))
        self.assertEqual(r.text, "shallow")
        self.assertEqual(r.stopped, "depth")

    def test_time_budget(self):
        t = [0.0]

        def clock():
            t[0] += 40  # every node read costs 40 ms on this fake clock
            return t[0]

        root = n("AXGroup", kids=[n("AXStaticText", f"t{i}") for i in range(50)])
        r = collect_text(root, FakeTree(), TextBounds(budget_ms=150), clock_ms=clock)
        self.assertEqual(r.stopped, "time")
        self.assertLess(r.nodes, 5)

    def test_no_window(self):
        self.assertEqual(collect_text(None, FakeTree()).stopped, "no_window")

    def test_fingerprint(self):
        a = fingerprint("hello", ("AXTextArea", "Reply"))
        self.assertEqual(a, fingerprint("hello", ("AXTextArea", "Reply")))
        self.assertNotEqual(a, fingerprint("hello!", ("AXTextArea", "Reply")))
        self.assertNotEqual(a, fingerprint("hello", ("AXButton", "Send")))
        self.assertEqual(fingerprint("x", None), fingerprint("x", ("", "")))

    def test_want_screenshot(self):
        self.assertTrue(want_screenshot("short", 80, screen_ok=True))
        self.assertFalse(want_screenshot("x" * 80, 80, screen_ok=True))
        self.assertFalse(want_screenshot("", 80, screen_ok=False))
        self.assertFalse(want_screenshot("", 80, screen_ok=True, no_screenshots=True))
        self.assertFalse(want_screenshot("", 80, screen_ok=True, dry_run=True))
        self.assertTrue(want_screenshot("   " + "x" * 10 + "   ", 20, screen_ok=True))

    def test_preview_never_shows_full_text(self):
        self.assertEqual(preview("secret plan " * 20), "<240 chars>")
        self.assertEqual(preview("short"), "<5 chars>")


class TextSystem(FakeSystem):
    def __init__(self, **kw):
        super().__init__(**kw)
        self.text = "Invoice INV-204\nDue 12 Dec\n" + "line of the invoice " * 5
        self.text_reads = 0

    def window_text(self, pid, bounds):
        self.text_reads += 1
        return TextResult(text=self.text, nodes=12, elapsed_ms=3.0)


class TextWatcherTests(unittest.TestCase):
    def test_secure_field_prevents_screenshot_fallback(self):
        sys_, clock = TextSystem(), FakeClock()
        sys_.window_text = unittest.mock.Mock(return_value=TextResult(text="Login", skipped_secure=1))
        shot = unittest.mock.Mock(return_value=b"jpeg")
        w, _, _ = make_watcher(sys_, clock, shot=shot, poster=lambda ev: {"decision": "stay_silent"})
        fired = drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(fired[0][1]["visible_text"], "Login")
        shot.assert_not_called()
        self.assertNotIn("screenshot_b64", fired[0][1])

    def test_watcher_does_not_keep_payloads_or_log_window_text(self):
        sys_, clock = TextSystem(), FakeClock()
        sys_.text = "synthetic short note"
        w, logs, _ = make_watcher(
            sys_, clock, shot=lambda wid: b"jpeg", verbose=True,
            poster=lambda ev: {"decision": "stay_silent", "evidence_quote": sys_.text},
        )
        fired = drive(w, sys_, clock, pause_after_typing())
        event = fired[0][1]
        self.assertIn("screenshot_b64", event)
        self.assertEqual(event["visible_text"], sys_.text)
        self.assertNotIn(sys_.text, "\n".join(logs))
        self.assertNotIn(sys_.text, repr(vars(w)))
        self.assertNotIn(event["screenshot_b64"], repr(vars(w)))
        self.assertIn("notices: 1", w.stats())

    def test_text_is_sent_and_no_screenshot_when_long_enough(self):
        sys_, clock = TextSystem(), FakeClock()
        shot = unittest.mock.Mock(return_value=b"jpeg")
        posted = []
        w, _, _ = make_watcher(sys_, clock, shot=shot, poster=lambda ev: posted.append(ev) or {"decision": "stay_silent"})
        drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(len(posted), 1)
        self.assertEqual(posted[0]["visible_text"], sys_.text)
        self.assertNotIn("screenshot_b64", posted[0])
        shot.assert_not_called()
        self.assertEqual(sys_.text_reads, 1)  # read once, at the moment only

    def test_short_text_falls_back_to_screenshot(self):
        sys_, clock = TextSystem(), FakeClock()
        sys_.text = "OK"
        posted = []
        w, _, _ = make_watcher(
            sys_, clock, shot=lambda wid: b"jpeg", poster=lambda ev: posted.append(ev) or {"decision": "stay_silent"}
        )
        drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(posted[0]["visible_text"], "OK")
        self.assertEqual(base64.b64decode(posted[0]["screenshot_b64"]), b"jpeg")

    def test_no_screenshots_flag_forces_text_only(self):
        sys_, clock = TextSystem(), FakeClock()
        sys_.text = ""
        shot = unittest.mock.Mock(return_value=b"jpeg")
        posted = []
        w, _, _ = make_watcher(
            sys_, clock, shot=shot, poster=lambda ev: posted.append(ev) or {"decision": "stay_silent"},
            no_screenshots=True,
        )
        drive(w, sys_, clock, pause_after_typing())
        shot.assert_not_called()
        self.assertNotIn("screenshot_b64", posted[0])
        self.assertNotIn("visible_text", posted[0])

    def test_reader_error_does_not_break_notice(self):
        sys_, clock = TextSystem(), FakeClock()
        sys_.window_text = unittest.mock.Mock(side_effect=OSError("AX timeout"))
        w, _, _ = make_watcher(sys_, clock, dry_run=True)
        fired = drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(len(fired), 1)
        self.assertNotIn("visible_text", fired[0][1])

    def test_dry_run_log_shows_only_preview(self):
        sys_, clock = TextSystem(), FakeClock()
        w, logs, _ = make_watcher(sys_, clock, dry_run=True)
        drive(w, sys_, clock, pause_after_typing())
        line = next(l for l in logs if l.startswith("[dry-run]"))
        self.assertIn(f"<{len(sys_.text)} chars>", line)
        self.assertNotIn("Due 12 Dec", line)

    def run_refire(self, change):
        sys_, clock = TextSystem(), FakeClock()
        w, logs, _ = make_watcher(sys_, clock, dry_run=True, cooldown_ms=0, verbose=True)
        first = drive(w, sys_, clock, pause_after_typing())
        change(sys_)
        second = drive(w, sys_, clock, pause_after_typing())
        return first, second, logs, sys_

    def test_refires_when_text_changed(self):
        first, second, _, _ = self.run_refire(lambda s: setattr(s, "text", s.text + "\nPaid on 10 Dec"))
        self.assertEqual((len(first), len(second)), (1, 1))
        self.assertIn("Paid on 10 Dec", second[0][1]["visible_text"])

    def test_refires_when_focus_changed(self):
        first, second, _, _ = self.run_refire(lambda s: setattr(s, "focus", ("AXButton", "Send")))
        self.assertEqual((len(first), len(second)), (1, 1))

    def test_no_refire_when_unchanged(self):
        first, second, logs, sys_ = self.run_refire(lambda s: None)
        self.assertEqual((len(first), len(second)), (1, 0))
        self.assertIn("already_fired", logs[-1] + " ".join(logs))
        self.assertEqual(sys_.text_reads, 2)  # one at the notice, one check for the second pause

    def test_no_recheck_without_new_activity(self):
        sys_, clock = TextSystem(), FakeClock()
        w, _, _ = make_watcher(sys_, clock, dry_run=True, cooldown_ms=0)
        drive(w, sys_, clock, pause_after_typing(ticks_idle=40))
        self.assertEqual(sys_.text_reads, 1)  # sitting idle never re-reads the tree

    def test_detector_asks_changed_once_per_pause(self):
        d = MomentDetector(pause_ms=600, cooldown_ms=0)
        calls = []

        def changed():
            calls.append(1)
            return False

        d.update(0, INV, 100, True)
        self.assertTrue(d.update(700, INV, 800, True, changed=changed).fire)
        d.update(1000, INV, 100, True, changed=changed)  # activity after the notice
        for t in range(1700, 5000, 300):
            self.assertEqual(d.update(t, INV, t - 900, True, changed=changed).reason, "already_fired")
        self.assertEqual(len(calls), 1)


    def test_clock_jitter_is_not_new_activity(self):
        d = MomentDetector(pause_ms=600, cooldown_ms=0)
        changed = unittest.mock.Mock(return_value=True)
        d.update(0, INV, 100, True)
        self.assertTrue(d.update(700, INV, 800, True).fire)
        for i, t in enumerate(range(1000, 9000, 300)):
            idle = t + 100 + (17 if i % 2 else -23)  # same last input, noisy reading
            self.assertEqual(d.update(t, INV, idle, True, changed=changed).reason, "already_fired")
        changed.assert_not_called()


class CheckTests(unittest.TestCase):
    def test_app_bundle_from_path(self):
        self.assertEqual(
            app_bundle_from_path("/Applications/Claude.app/Contents/Helpers/claude.app/Contents/MacOS/claude"),
            "/Applications/Claude.app/Contents/Helpers/claude.app",
        )
        self.assertEqual(
            app_bundle_from_path("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            "/System/Applications/Utilities/Terminal.app",
        )
        self.assertEqual(app_bundle_from_path("/bin/zsh"), "")
        self.assertEqual(app_bundle_from_path(""), "")

    def test_report_names_app_and_missing_permission(self):
        class NoAx(FakeSystem):
            def accessibility_ok(self):
                return False

        path = "/Applications/Claude.app/Contents/Helpers/claude.app/Contents/MacOS/claude"
        out = "\n".join(check_report(NoAx(), 42, path))
        self.assertIn("pid 42", out)
        self.assertIn("Accessibility:    NOT usable", out)
        self.assertIn("Enable /Applications/Claude.app/Contents/Helpers/claude.app in System Settings", out)
        self.assertIn("Screen & System Audio Recording", out)
        self.assertIn("helper", out)

    def test_cli_check_exits_without_on(self):
        logs = []
        code = cli.main(
            ["--check"], env={}, log=logs.append, system_factory=FakeSystem,
            responsible=lambda: (7, "/Applications/iTerm.app/Contents/MacOS/iTerm2"),
        )
        self.assertEqual(code, 0)
        out = "\n".join(logs)
        self.assertIn("/Applications/iTerm.app", out)
        self.assertIn("Accessibility:    usable", out)
        self.assertIn("Screen Recording: NOT usable", out)
        self.assertNotIn("OFF", out)
