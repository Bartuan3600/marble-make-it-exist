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
    extra = {k: kw.pop(k) for k in ("board", "notifier", "outcome") if k in kw}
    if "hint" in kw:
        from backend.watch.core import parse_hints

        kw["hints"] = parse_hints(kw.pop("hint"))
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
        **extra,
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


# ---------------------------------------------------------------- #63: matchable notices, notify, offer feed

import http.client  # noqa: E402
import json  # noqa: E402
import threading  # noqa: E402
import time  # noqa: E402
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer  # noqa: E402

from backend.watch.core import case_id_from_text, hint_for, parse_hints, pick_case_id  # noqa: E402
from backend.watch.offers import (  # noqa: E402
    FeedServer,
    Notifier,
    OfferBoard,
    OutcomePoster,
    content_fingerprint,
    notification_text,
    short_reason,
    strip_key_hint,
)

REPLY = "INV-204 Fern Workshop. Thanks for checking. We will pay this Friday, 11 December."
OFFER = {
    "decision": "offer", "kind": "offer", "case_id": "INV-204", "proposal_id": "prop-1",
    "workflow_id": "invoice-follow-up", "routine_name": "Invoice follow-up",
    "pill_text": "Follow up Mon 14 Dec? ⌥↑", "what": "Schedule follow-up: Mon 14 Dec",
    "why": "Reply names a payment date (Fri 11 Dec) → follow up next workday. More detail here.",
    "source_summary": "From 2 past runs", "evidence_quote": "We will pay this Friday, 11 December.",
    "ghost_fields": [{"field_id": "followup-date", "label": "Follow-up", "value": "2026-12-14"}],
}
SILENT = {"decision": "stay_silent", "reason_silent": "reply_not_visible", "case_id": "INV-204", "pill_text": ""}


class MatchableNoticeTests(unittest.TestCase):
    def test_case_id_from_text_picks_the_case_shown_most(self):
        rx = compile_case_regex(None)
        self.assertEqual(case_id_from_text("INV-118 Alder\nINV-204 Fern\nFern Workshop / INV-204", rx), "INV-204")
        self.assertEqual(case_id_from_text("INV-118 Alder\nINV-204 Fern", rx), "")  # cannot tell
        self.assertEqual(case_id_from_text("nothing here", rx), "")

    def test_yearly_invoice_numbers_stay_apart(self):
        rx = compile_case_regex(None)
        for number in ("INV-2026-0113", "INV-2026-0114", "RE-2026/7", "INV-10004711"):
            self.assertEqual(pick_case_id(f"Re: {number} overdue", None, "", rx), number)
        # Both numbers are named once, so the text alone cannot say which one it is about.
        self.assertEqual(case_id_from_text("INV-2026-0113 and INV-2026-0114", rx), "")

    def test_pick_case_id_order_title_focus_text(self):
        rx = compile_case_regex(None)
        self.assertEqual(pick_case_id("Invoice INV-99", ("AXButton", "INV-204 Fern"), REPLY, rx), "INV-99")
        self.assertEqual(pick_case_id("note.txt", ("AXButton", "INV-118 Alder"), REPLY, rx), "INV-118")
        self.assertEqual(pick_case_id("note.txt", None, REPLY, rx), "INV-204")
        self.assertEqual(pick_case_id("note.txt", None, "", rx), "")

    def test_hints(self):
        hints = parse_hints("invoice-follow-up, Numbers=log-new-orders ,")
        self.assertEqual(hint_for(hints, "TextEdit"), "invoice-follow-up")
        self.assertEqual(hint_for(hints, "numbers"), "log-new-orders")
        self.assertEqual(hint_for(parse_hints(""), "TextEdit"), "")

    def test_event_carries_app_title_and_routine_hint(self):
        ev = build_notice_event("s", WindowState("TextEdit", "note.txt"), 2100, "INV-204",
                                visible_text=REPLY, routine_hint="invoice-follow-up")
        self.assertEqual((ev["app"], ev["window_title"], ev["routine_hint"]), ("TextEdit", "note.txt", "invoice-follow-up"))
        self.assertEqual(ev["workflow_hint"], "unknown")  # closed enum; the hint rides in routine_hint
        self.assertNotIn("routine_hint", build_notice_event("s", INV, 2100, "INV-204"))

    def test_watcher_takes_case_id_from_text_when_title_has_none(self):
        sys_, clock = TextSystem(app="TextEdit", title="note.txt"), FakeClock()
        sys_.text = REPLY
        posted = []
        w, _, _ = make_watcher(sys_, clock, apps=("TextEdit",), hint="TextEdit=invoice-follow-up",
                               poster=lambda ev: posted.append(ev) or SILENT)
        drive(w, sys_, clock, pause_after_typing())
        self.assertEqual(posted[0]["case_id"], "INV-204")
        self.assertEqual(posted[0]["routine_hint"], "invoice-follow-up")

    def test_real_brain_offers_for_desktop_text_and_stays_silent_without_it(self):
        """In-process API (MOCK_MODE): the same text that was unknown_workflow without app/text now matches."""
        os.environ["MOCK_MODE"] = "true"
        from backend.api.server import PipApp

        app = PipApp()
        window = WindowState("TextEdit", "note.txt")
        status, body = app.handle("POST", "/api/v1/notice", build_notice_event("s63", window, 2500, "INV-204", visible_text=REPLY))
        self.assertEqual((status, body["decision"], body["workflow_id"]), (200, "offer", "invoice-follow-up"))
        status, body = app.handle("POST", "/api/v1/notice", build_notice_event("s63b", window, 2500, ""))
        self.assertEqual((body["decision"], body["reason_silent"]), ("stay_silent", "unknown_workflow"))

    def test_dry_run_line_hides_title_and_text(self):
        ev = build_notice_event("s", WindowState("Numbers", "Q3 salaries.numbers"), 2100, "", visible_text=REPLY)
        line = describe_event(ev)
        self.assertNotIn("salaries", line)
        self.assertNotIn("Fern", line)
        self.assertIn('"app": "Numbers"', line)

    def test_decision_log_has_ids_and_lengths_only(self):
        line = describe_decision("INV-204", OFFER)
        self.assertEqual(line, "notice INV-204 -> offer (pill <24 chars>) routine=invoice-follow-up")
        self.assertNotIn("14 Dec", line)


class FakeRun:
    def __init__(self, code=0, exc=None):
        self.calls, self.code, self.exc = [], code, exc

    def __call__(self, args, **kw):
        self.calls.append(args)
        if self.exc:
            raise self.exc
        return subprocess.CompletedProcess(args, self.code)


class NotifyTests(unittest.TestCase):
    def test_text_parts(self):
        self.assertEqual(strip_key_hint("Follow up Mon 14 Dec? ⌥↑"), "Follow up Mon 14 Dec?")
        self.assertEqual(strip_key_hint("Route to Fern? [Tab]"), "Route to Fern?")
        self.assertEqual(strip_key_hint("No hint here"), "No hint here")
        self.assertEqual(short_reason("One. Two."), "One.")
        self.assertTrue(len(short_reason("x" * 300)) <= 90)
        title, subtitle, body = notification_text(OFFER)
        self.assertEqual((title, subtitle), ("Pip", "Invoice follow-up"))
        self.assertEqual(body, "Follow up Mon 14 Dec?\nReply names a payment date (Fri 11 Dec) → follow up next workday.")

    def test_text_goes_in_as_arguments_never_into_the_script(self):
        run = FakeRun()
        evil = dict(OFFER, pill_text='"; do shell script "rm -rf ~" --', routine_name="-e x")
        self.assertEqual(Notifier(run=run, log=lambda s: None)(evil), 0)
        args = run.calls[0]
        self.assertEqual(args[0], "osascript")
        sep = args.index("--")
        script = " ".join(args[1:sep])
        self.assertNotIn("rm -rf", script)
        self.assertNotIn("-e x", script)
        self.assertEqual(args[sep + 2:], ["Pip", "-e x"])
        self.assertIn("rm -rf", args[sep + 1])

    def test_silent_shows_nothing_and_duplicates_are_rate_limited(self):
        run, t = FakeRun(), [0.0]
        notify = Notifier(run=run, clock_s=lambda: t[0], gap_s=60, log=lambda s: None)
        self.assertIsNone(notify(SILENT))
        self.assertIsNone(notify(dict(OFFER, decision="stay_silent")))
        self.assertEqual(notify(OFFER), 0)
        t[0] = 30
        self.assertIsNone(notify(OFFER))
        self.assertEqual(notify(dict(OFFER, case_id="INV-118")), 0)
        t[0] = 61
        self.assertEqual(notify(OFFER), 0)
        self.assertEqual(len(run.calls), 3)

    def test_osascript_failure_is_tolerated_and_logs_no_text(self):
        logs = []
        self.assertIsNone(Notifier(run=FakeRun(exc=OSError("no osascript")), log=logs.append)(OFFER))
        self.assertEqual(Notifier(run=FakeRun(code=1), log=logs.append)(OFFER), 1)
        joined = "\n".join(logs)
        self.assertNotIn("14 Dec", joined)
        self.assertIn("osascript exit=1", joined)


class Clock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        return self.t


def board(**kw):
    logs = []
    clock = Clock()
    b = OfferBoard(session="11111111-2222-3333-4444-555555555555", clock_s=clock, log=logs.append, **kw)
    return b, clock, logs


W = ("TextEdit", "note.txt")
FP = content_fingerprint(REPLY)


class BoardTests(unittest.TestCase):
    def test_publish_park_unpark(self):
        b, _, _ = board()
        oid = b.publish(OFFER, *W, FP, front=True)
        snap = b.snapshot()
        self.assertEqual(snap["current"]["offer_id"], oid)
        self.assertEqual(snap["current"]["binding"], b.session + "/INV-204")
        self.assertNotIn("evidence_quote", json.dumps(snap))  # screen quotes stay in the window
        self.assertEqual(b.park_unless(("Safari", "x"), False), "left_window")
        snap = b.snapshot()
        self.assertIsNone(snap["current"])
        self.assertEqual([p["offer_id"] for p in snap["parked"]], [oid])
        self.assertEqual(set(snap["parked"][0]), {"offer_id", "revision", "case_id", "routine_name", "pill_text", "age_s"})
        self.assertTrue(b.unpark(oid))
        self.assertEqual(b.park_unless(W, True), "typing")
        self.assertTrue(b.unpark(oid))
        self.assertIsNone(b.park_unless(W, False))

    def test_silent_results_are_not_offers(self):
        b, _, _ = board()
        self.assertEqual(b.publish(SILENT, *W, FP, front=True), "")
        self.assertEqual(b.revision, 0)

    def test_parked_result_needs_first_source_check_before_approval(self):
        b, _, _ = board()
        oid = b.publish(OFFER, *W, FP, front=False)
        rev = b.snapshot()["parked"][0]["revision"]
        self.assertEqual(b.act("accept", oid, rev)[0], 409)
        self.assertTrue(b.unpark(oid))
        self.assertEqual(b.act("accept", oid, rev)[0], 200)

    def test_max_age_and_bounded_parked_list(self):
        b, clock, _ = board(max_age_s=1800, max_parked=2)
        first = b.publish(OFFER, *W, FP, front=False)
        clock.t = 1000
        for i in range(3):
            b.publish(dict(OFFER, case_id=f"INV-{300 + i}"), "TextEdit", f"n{i}.txt", FP, front=False)
        self.assertEqual(len(b.snapshot()["parked"]), 2)  # the oldest went first
        self.assertIsNone(b.find(W))
        clock.t = 2000
        b.publish(OFFER, *W, FP, front=True)
        clock.t = 2900
        self.assertEqual(b.expire(), 2)  # the two parked from t=1000 are older than 30 min
        self.assertIsNotNone(b.snapshot()["current"])
        clock.t = 4000
        b.expire()
        self.assertIsNone(b.snapshot()["current"])
        self.assertNotEqual(first, None)

    def test_one_offer_per_window_and_invalidate(self):
        b, _, _ = board()
        a = b.publish(OFFER, *W, FP, front=True)
        c = b.publish(OFFER, *W, "other", front=True)
        self.assertNotEqual(a, c)
        self.assertEqual(len(b.offers), 1)
        self.assertTrue(b.invalidate(c, "content_changed"))
        self.assertFalse(b.invalidate(c, "again"))

    def test_actions_need_exact_offer_and_revision(self):
        b, _, _ = board()
        oid = b.publish(OFFER, *W, FP, front=True)
        rev = b.snapshot()["current"]["revision"]
        self.assertEqual(b.act("accept", oid, rev + 1)[0], 409)
        self.assertEqual(b.act("accept", "offer-nope", rev)[0], 409)
        self.assertEqual(b.act("launch", oid, rev)[0], 400)
        self.assertEqual(b.act("accept", oid, "1")[0], 400)
        b.park_unless(None, False)  # parked offers can still be answered from the list
        status, body = b.act("accept", oid, rev)
        self.assertEqual((status, body["mode"], body["case_id"]), (200, "accepted", "INV-204"))
        self.assertEqual(b.act("accept", oid, rev)[0], 409)  # duplicate click
        self.assertEqual(b.outcomes, [])  # recorded by the feed only after the API's verdict
        oid2 = b.publish(OFFER, *W, FP, front=True)
        self.assertEqual(b.act("waveOff", oid2, b.offers[oid2]["revision"])[1]["mode"], "dismissed")

    def test_close_clears_and_wakes_waiters(self):
        b, _, _ = board()
        b.publish(OFFER, *W, FP, front=True)
        rev = b.revision
        out = []
        t = threading.Thread(target=lambda: out.append(b.wait(rev, 5)))
        t.start()
        b.close("quit")
        t.join(2)
        self.assertTrue(out[0]["closed"])
        self.assertIsNone(out[0]["current"])
        self.assertEqual(b.publish(OFFER, *W, FP, front=True), "")

    def test_board_logs_no_text(self):
        b, _, logs = board()
        oid = b.publish(OFFER, *W, FP, front=True)
        b.park_unless(None, False)
        b.act("dismiss", oid, b.offers[oid]["revision"])
        joined = "\n".join(logs)
        for secret in ("14 Dec", "Fern", "note.txt", "11 December"):
            self.assertNotIn(secret, joined)


class KeySystem(TextSystem):
    """TextSystem with a keyboard idle reader (typing detection)."""

    def __init__(self, **kw):
        super().__init__(app="TextEdit", title="note.txt", **kw)
        self.text = REPLY
        self.key_idle = 60_000

    def key_idle_ms(self):
        return self.key_idle


class OfferLoopTests(unittest.TestCase):
    def setUp(self):
        self.sys, self.clock = KeySystem(), FakeClock()
        self.posted, self.answer = [], OFFER
        self.run = FakeRun()
        self.board = OfferBoard(session="11111111-2222-3333-4444-555555555555", clock_s=lambda: self.clock.t / 1000,
                                log=lambda s: None)
        self.w, self.logs, _ = make_watcher(
            self.sys, self.clock, apps=("TextEdit",), cooldown_ms=0, board=self.board,
            notifier=Notifier(run=self.run, log=lambda s: None),
            poster=lambda ev: self.posted.append(ev) or dict(self.answer),
        )

    def pause(self):
        return drive(self.w, self.sys, self.clock, pause_after_typing())

    def tick(self, n=1, idle=5000):
        drive(self.w, self.sys, self.clock, [idle] * n)

    def current(self):
        return self.board.snapshot()["current"]

    def test_offer_becomes_current_and_notifies_once(self):
        self.pause()
        self.tick()
        self.assertEqual(self.current()["state"]["proposal"]["case_id"], "INV-204")
        self.assertEqual(len(self.run.calls), 1)

    def test_silent_answer_shows_nothing(self):
        self.answer = SILENT
        self.pause()
        self.tick()
        self.assertIsNone(self.current())
        self.assertEqual(self.board.snapshot()["parked"], [])
        self.assertEqual(self.run.calls, [])

    def test_leaving_parks_and_coming_back_unchanged_unparks_without_a_new_call(self):
        self.pause()
        self.tick()
        oid = self.current()["offer_id"]
        self.sys.app, self.sys.title = "Messages", "chat"
        self.tick(3, idle=100)
        self.assertIsNone(self.current())
        self.assertEqual(self.board.snapshot()["parked"][0]["offer_id"], oid)
        self.sys.app, self.sys.title = "TextEdit", "note.txt"
        self.pause()  # activity + pause in the window again
        self.assertEqual(self.current()["offer_id"], oid)
        self.assertEqual(len(self.posted), 1)  # no new model call
        self.assertEqual(len(self.run.calls), 1)  # no second notification

    def test_coming_back_to_changed_content_ends_the_offer(self):
        self.pause()
        self.tick()
        oid = self.current()["offer_id"]
        self.sys.app, self.sys.title = "Messages", "chat"
        self.tick(2, idle=100)
        self.sys.app, self.sys.title = "TextEdit", "note.txt"
        self.sys.text = REPLY.replace("this Friday, 11 December", "next week")
        self.answer = SILENT
        self.tick(1, idle=100)
        self.assertNotIn(oid, self.board.offers)
        self.pause()
        self.assertEqual(len(self.posted), 2)  # the changed window is asked about again
        self.assertIsNone(self.current())

    def test_typing_in_the_window_hides_then_unchanged_shows_again(self):
        self.pause()
        self.tick()
        oid = self.current()["offer_id"]
        self.sys.key_idle = 100
        self.tick(1, idle=100)
        self.assertIsNone(self.current())  # quiet while typing
        self.sys.key_idle = 5000
        self.tick(1)
        self.assertEqual(self.current()["offer_id"], oid)

    def test_typing_that_changes_the_text_ends_the_offer(self):
        self.pause()
        self.tick()
        oid = self.current()["offer_id"]
        self.sys.key_idle = 100
        self.tick(1, idle=100)
        self.sys.text = REPLY + " Edited."
        self.sys.key_idle = 5000
        self.tick(1)
        self.assertNotIn(oid, self.board.offers)

    def test_answer_for_an_older_notice_is_dropped(self):
        self.pause()
        self.w._latest[("TextEdit", "note.txt")] = 99  # a newer notice for this window is out
        self.w._on_result(self.posted[0], dict(OFFER, proposal_id="late"), 1, FP)
        self.assertIn("dropped", self.logs[-1])

    def test_answer_after_leaving_is_parked_not_dropped(self):
        self.pause()  # fired + answered synchronously, published parked
        self.sys.app, self.sys.title = "Messages", "chat"
        self.tick(2, idle=100)
        snap = self.board.snapshot()
        self.assertIsNone(snap["current"])
        self.assertEqual(len(snap["parked"]), 1)

    def test_max_age_ends_a_parked_offer(self):
        self.pause()
        self.tick()
        self.sys.app, self.sys.title = "Messages", "chat"
        self.tick(1, idle=100)
        self.clock.t += 31 * 60 * 1000
        self.tick(1)
        self.assertEqual(self.board.offers, {})

    def test_dismiss_waves_off_and_forwards_outcome(self):
        sent = []
        self.w.outcome = lambda *a: sent.append(a) or 200
        self.pause()
        self.tick()
        cur = self.current()
        status, body = self.board.act("dismiss", cur["offer_id"], cur["revision"])
        status, body = self.w.on_feed_action(status, body)
        self.assertEqual((status, body["forwarded"], body["api_status"]), (200, True, 200))
        self.assertIn("INV-204", self.w.waved_off)
        self.assertEqual(sent, [("s-test", "INV-204", "prop-1", "dismissed")])

    def test_api_verdict_reaches_the_feed_caller(self):
        for api, want in ((200, 200), (None, 200), (404, 200), (409, 409), (400, 502), (500, 502)):
            with self.subTest(api=api):
                self.w.waved_off = set()
                self.w.outcome = lambda *a: api
                status, body = self.w.on_feed_action(200, {"ok": True, "mode": "dismissed", "offer_id": "offer-x",
                                                           "case_id": "INV-204", "proposal_id": "prop-1"})
                self.assertEqual((status, body["api_status"]), (want, api))
                if want == 200:
                    self.assertEqual(body["forwarded"], api == 200)
                    self.assertIn("INV-204", self.w.waved_off)
                else:
                    self.assertEqual(body["error"], "stale" if api == 409 else "api_rejected")
                    self.assertNotIn("INV-204", self.w.waved_off)  # a refused answer changes nothing
        self.w.outcome = None  # no API configured: recorded locally only
        self.assertEqual(self.w.on_feed_action(200, {"mode": "accepted", "case_id": "C"})[1]["forwarded"], False)

    def test_run_end_clears_the_feed(self):
        self.pause()
        self.w.run(duration_s=0.01, sleep=lambda s: None)
        self.assertTrue(self.board.closed)
        self.assertEqual(self.board.offers, {})

    def test_logs_hold_no_window_or_offer_text(self):
        logs = []
        self.board.log = logs.append
        self.w.log = logs.append
        self.w.config.verbose = True
        self.pause()
        self.tick()
        joined = "\n".join(logs + self.logs)
        for secret in ("14 Dec", "11 December", "Fern", "note.txt"):
            self.assertNotIn(secret, joined)


class FeedHttpTests(unittest.TestCase):
    def setUp(self):
        self.acts = []
        self.board = OfferBoard(session="11111111-2222-3333-4444-555555555555", log=lambda s: None)
        self.feed = FeedServer(self.board, 0, on_act=lambda s, b: self.acts.append(b), log=lambda s: None).start()
        self.host = f"127.0.0.1:{self.feed.port}"

    def tearDown(self):
        self.feed.stop()

    def req(self, method, path, body=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.feed.port, timeout=5)
        h = {"Host": self.host}
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            h["Content-Type"] = "application/json"
        h.update(headers or {})
        conn.request(method, path, body=data, headers=h)
        resp = conn.getresponse()
        out = (resp.status, json.loads(resp.read() or b"{}"), dict(resp.getheaders()))
        conn.close()
        return out

    def test_get_long_poll_and_act(self):
        status, snap, headers = self.req("GET", "/v1/offer")
        self.assertEqual((status, snap["current"], snap["parked"]), (200, None, []))
        self.assertNotIn("Access-Control-Allow-Origin", headers)
        rev = snap["revision"]
        threading.Timer(0.1, lambda: self.board.publish(OFFER, *W, FP, front=True)).start()
        status, snap, _ = self.req("GET", f"/v1/offer?after={rev}&wait=5")
        cur = snap["current"]
        self.assertEqual(cur["state"]["proposal"]["pill_text"], OFFER["pill_text"])
        bad = {"action": "accept", "offer_id": cur["offer_id"], "revision": cur["revision"] + 5}
        self.assertEqual(self.req("POST", "/v1/act", bad)[0], 409)
        ok = {"action": "accept", "offer_id": cur["offer_id"], "revision": cur["revision"]}
        status, body, _ = self.req("POST", "/v1/act", ok)
        self.assertEqual((status, body["mode"]), (200, "accepted"))
        self.assertEqual(self.req("POST", "/v1/act", ok)[0], 409)
        self.assertEqual(len(self.acts), 1)
        self.assertIsNone(self.req("GET", "/v1/offer")[1]["current"])
        t0 = time.monotonic()
        snap = self.req("GET", "/v1/offer?after=999&wait=5&session=old-run")[1]  # watcher restarted
        self.assertLess(time.monotonic() - t0, 2)
        self.assertEqual(snap["session"], self.board.session)

    def test_rejects_foreign_host_origin_and_simple_posts(self):
        self.board.publish(OFFER, *W, FP, front=True)
        self.assertEqual(self.req("GET", "/v1/offer", headers={"Host": "evil.example:80"})[0], 403)
        self.assertEqual(self.req("GET", "/v1/offer", headers={"Origin": "https://evil.example"})[0], 403)
        self.assertEqual(self.req("GET", "/v1/offer", headers={"Origin": "null"})[0], 403)
        self.assertEqual(self.req("GET", "/v1/offer", headers={"Origin": f"http://{self.host}"})[0], 200)
        self.assertEqual(self.req("GET", "/v1/offer", headers={"Host": f"localhost:{self.feed.port}"})[0], 200)
        conn = http.client.HTTPConnection("127.0.0.1", self.feed.port, timeout=5)
        conn.request("POST", "/v1/act", body=b"action=accept", headers={"Host": self.host, "Content-Type": "text/plain"})
        self.assertEqual(conn.getresponse().status, 415)
        conn.close()
        self.assertEqual(self.req("OPTIONS", "/v1/act")[0], 405)
        self.assertEqual(self.req("POST", "/v1/act", {"action": "accept"})[0], 400)
        self.assertEqual(self.req("GET", "/v1/other")[0], 404)
        self.assertEqual(self.acts, [])

    def test_binds_loopback_only(self):
        self.assertEqual(self.feed.httpd.server_address[0], "127.0.0.1")


class OutcomeTests(unittest.TestCase):
    def test_missing_route_404_is_tolerated(self):
        seen = []

        class H(BaseHTTPRequestHandler):
            def do_POST(self):  # noqa: N802
                seen.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(404)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *a):
                pass

        srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        try:
            logs = []
            code = OutcomePoster(f"http://127.0.0.1:{srv.server_address[1]}", log=logs.append)("s", "INV-204", "prop-1", "dismissed")
        finally:
            srv.shutdown()
            srv.server_close()
        self.assertEqual(code, 404)
        self.assertEqual(seen, [{"session_id": "s", "case_id": "INV-204", "kind": "waved_off", "proposal_id": "prop-1"}])
        self.assertIn("route missing", logs[0])

    def test_unreachable_api_is_tolerated(self):
        logs = []
        self.assertIsNone(OutcomePoster("http://127.0.0.1:9", timeout_s=0.5, log=logs.append)("s", "C-1", "", "accepted"))


class CliFeedTests(unittest.TestCase):
    def test_bad_feed_port(self):
        logs = []
        code = cli.main(["--on", "--apps", "Safari", "--feed-port", "70000"], env={}, log=logs.append, system_factory=FakeSystem)
        self.assertEqual(code, 2)

    def test_feed_serves_while_running_and_closes_on_quit(self):
        seen = []

        def probe(feed):
            conn = http.client.HTTPConnection("127.0.0.1", feed.port, timeout=5)
            conn.request("GET", "/v1/offer", headers={"Host": f"127.0.0.1:{feed.port}"})
            seen.append(json.loads(conn.getresponse().read()))
            conn.close()
            seen.append(feed)

        logs = []
        code = cli.main(
            ["--on", "--apps", "Safari", "--dry-run", "--feed-port", "0", "--notify", "--duration", "0.05",
             "--interval-ms", "50", "--hint", "invoice-follow-up"],
            env={}, log=logs.append, system_factory=FakeSystem, notify_run=FakeRun(), on_feed=probe,
        )
        self.assertEqual(code, 0)
        self.assertEqual(seen[0]["current"], None)
        self.assertTrue(seen[1].board.closed)
        self.assertTrue(any("Offer feed: http://127.0.0.1:" in line for line in logs))
        self.assertTrue(any("notifications on, feed on" in line for line in logs))


# ---------------------------------------------------------------- #89: parked offers vs the real API

from unittest.mock import patch  # noqa: E402

from backend.watch.core import HttpPoster  # noqa: E402

DEFINITE = "Thanks for checking on INV-204. We will pay this Friday, 11 December. Best, Fern Workshop"
VAGUE = "Hi, we are looking into this and expect to pay soon. Regards, Alder Studio, about INV-118"
PAID = "About INV-118: we have already paid this invoice last week. Regards, Alder Studio"
PRIVATE = ("pay this Friday", "Fern Workshop", "looking into this", "Alder Studio", "already paid",
           "Fern letter.rtf", "Alder letter.rtf", "Mail.rtf")


class Desk(TextSystem):
    """Fake window reader: TextEdit windows by title, each with its own text; key idle for typing."""

    def __init__(self, windows):
        super().__init__(app="TextEdit", title=next(iter(windows)))
        self.windows = dict(windows)
        self.key_idle = 60_000

    @property
    def text(self):
        return self.windows.get(self.title, "")

    @text.setter
    def text(self, value):
        if hasattr(self, "windows"):
            self.windows[self.title] = value

    def key_idle_ms(self):
        return self.key_idle

    def show(self, title, app="TextEdit"):
        self.app, self.title = app, title


class WatchFeedFixture(unittest.TestCase):
    """Watcher + feed + real in-process PipApp (mock mode, in-memory diary) on loopback HTTP.

    Fake window reader only: no screen is read, nothing is opened, nothing executes."""

    def setUp(self):
        env = patch.dict(os.environ, {"MOCK_MODE": "true", "PIP_DB_PATH": ":memory:",
                                      "PIP_DIARY_PATH": ":memory:", "PIP_LEARNED_PATH": ":memory:"})
        env.start()
        self.addCleanup(env.stop)
        from backend.api.server import PipApp, create_server
        from backend.recall.diary import SessionDiary
        from backend.recall.learning import LearningOverlay

        self.app = PipApp()
        self.app.recall.diary = SessionDiary(":memory:")
        self.app.recall.learning = LearningOverlay(":memory:")
        self.addCleanup(self.app.store._conn.close)
        self.addCleanup(self.app.recall.diary._conn.close)
        self.api = create_server(port=0, app=self.app)
        threading.Thread(target=self.api.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        self.addCleanup(self.api.server_close)
        self.addCleanup(self.api.shutdown)
        base = f"http://127.0.0.1:{self.api.server_port}"
        self.notices, self.forwards, self.logs = [], [], []
        notice, forward = HttpPoster(base), OutcomePoster(base, log=self.logs.append)
        self.cancel = notice.cancel
        self.poster = lambda ev: self.notices.append(ev["case_id"]) or notice(ev)
        self.outcome = lambda *a: self.forwards.append(a) or forward(*a)

    def start(self, windows, cooldown_ms=0, max_age_s=1800.0):
        self.desk, self.clock = Desk(windows), FakeClock(1_000)
        self.board = OfferBoard(clock_s=lambda: self.clock.t / 1000, max_age_s=max_age_s, log=self.logs.append,
                                cancel=self.cancel)
        self.w, wlogs, _ = make_watcher(self.desk, self.clock, apps=("TextEdit",), cooldown_ms=cooldown_ms,
                                        hint="TextEdit=invoice-follow-up", board=self.board,
                                        poster=self.poster, outcome=self.outcome)
        self.wlogs = wlogs
        self.feed = FeedServer(self.board, 0, on_act=self.w.on_feed_action, log=self.logs.append,
                               on_note=self.w.on_feed_note, verify=self.w.verify_source).start()
        self.addCleanup(self.feed.stop)

    # -- helpers
    def pause(self):
        drive(self.w, self.desk, self.clock, pause_after_typing())

    def tick(self, n=1, idle=5000):
        drive(self.w, self.desk, self.clock, [idle] * n)

    def current(self):
        return self.board.snapshot()["current"]

    def act(self, action, offer, **extra):
        conn = http.client.HTTPConnection("127.0.0.1", self.feed.port, timeout=10)
        body = json.dumps({"action": action, "offer_id": offer["offer_id"], "revision": offer["revision"], **extra})
        conn.request("POST", "/v1/act", body=body, headers={"Host": f"127.0.0.1:{self.feed.port}",
                                                            "Content-Type": "application/json"})
        resp = conn.getresponse()
        out = resp.status, json.loads(resp.read())
        conn.close()
        return out

    def api_has(self, proposal_id):
        """The API still takes feedback for this proposal (it is the session's live one)."""
        return self.app.executor.current.get(self.w.config.session_id) == proposal_id

    def offer_in(self, title):
        self.desk.show(title)
        self.pause()
        self.tick()
        cur = self.current()
        self.assertIsNotNone(cur, title)
        return cur

    def assert_feedback_only(self):
        ex = self.app.executor
        self.assertEqual((ex.records, ex.outbox, ex.runs), ({}, {}, {}))  # no save, no outbox, no run
        self.assertFalse(any(o["busy"] for o in ex.offers.values()))
        self.assertIsNone(self.w._content)  # window text is not kept between ticks
        kept = repr(vars(self.w)) + json.dumps(self.board.snapshot(), ensure_ascii=False) + repr(self.board.offers)
        logged = "\n".join(self.logs + self.wlogs)
        for private in PRIVATE:
            self.assertNotIn(private, logged)
            if private.endswith(".rtf"):
                continue  # titles live in the in-memory step list by design; window text never does
            self.assertNotIn(private, kept)


class ParkedOfferApiTests(WatchFeedFixture):
    # -- the reported sequence
    def test_two_windows_parked_offer_is_retired_and_feed_reports_stale(self):
        self.start({"Fern letter.rtf": DEFINITE, "Alder letter.rtf": VAGUE})
        a = self.offer_in("Fern letter.rtf")
        a_pid = a["state"]["proposal"]["proposal_id"]
        self.assertTrue(self.api_has(a_pid))
        b = self.offer_in("Alder letter.rtf")
        b_pid = b["state"]["proposal"]["proposal_id"]
        self.assertEqual((b["state"]["proposal"]["case_id"], self.notices), ("INV-118", ["INV-204", "INV-118"]))
        # The API replaced A with B for this session, so the feed must not list or accept A any more.
        self.assertFalse(self.api_has(a_pid))
        self.assertEqual(self.board.snapshot()["parked"], [])
        status, body = self.act("dismiss", a)
        self.assertEqual((status, body["error"]), (409, "stale"))
        self.assertEqual(self.forwards, [])  # never forwarded, so never a 409 behind a 200
        self.assertNotIn("INV-204", self.w.waved_off)
        status, body = self.act("dismiss", b)
        self.assertEqual((status, body["forwarded"], body["api_status"], body["proposal_id"]), (200, True, 200, b_pid))
        self.assertEqual(self.forwards, [(self.w.config.session_id, "INV-118", b_pid, "dismissed")])
        self.assertEqual(self.act("dismiss", b)[0], 409)  # duplicate action: refused, not forwarded again
        self.assertEqual(len(self.forwards), 1)
        self.assertEqual(self.board.outcomes, [("INV-118", b_pid, "dismissed")])
        self.assertIn("INV-118", self.w.waved_off)
        self.assert_feedback_only()

    def test_feed_surfaces_an_api_409_even_if_the_board_still_had_the_offer(self):
        self.start({"Fern letter.rtf": DEFINITE})
        a = self.offer_in("Fern letter.rtf")
        a_pid = a["state"]["proposal"]["proposal_id"]
        self.app.executor.cancel(a_pid)  # the API dropped it behind the watcher's back
        status, body = self.act("accept", a)
        self.assertEqual((status, body["error"], body["api_status"]), (409, "stale", 409))
        self.assertEqual(self.board.outcomes, [])
        self.assertEqual(len(self.forwards), 1)
        self.assertIsNone(self.current())
        self.assert_feedback_only()

    def test_unchanged_return_keeps_the_parked_offer_bound_to_its_proposal(self):
        self.start({"Fern letter.rtf": DEFINITE, "Alder letter.rtf": VAGUE}, cooldown_ms=20_000)
        a = self.offer_in("Fern letter.rtf")
        a_pid = a["state"]["proposal"]["proposal_id"]
        self.desk.show("Alder letter.rtf")  # inside the cooldown: no notice, A stays parked
        self.pause()
        self.desk.show("Messages", app="Messages")  # not allowed: nothing read
        self.tick(3, idle=100)
        self.assertEqual(self.notices, ["INV-204"])
        self.assertEqual([p["offer_id"] for p in self.board.snapshot()["parked"]], [a["offer_id"]])
        self.desk.show("Fern letter.rtf")
        self.pause()
        self.assertEqual(self.current()["offer_id"], a["offer_id"])  # same offer, same revision
        self.assertEqual(self.current()["revision"], a["revision"])
        self.assertEqual(self.notices, ["INV-204"])  # no new model call
        self.desk.show("Messages", app="Messages")
        self.tick(2, idle=100)
        self.assertIsNone(self.current())
        status, body = self.act("accept", a)  # answered from the parked list
        self.assertEqual((status, body["forwarded"], body["api_status"]), (200, True, 200))
        self.assertEqual(self.forwards, [(self.w.config.session_id, "INV-204", a_pid, "accepted")])
        self.assert_feedback_only()

    def test_an_edit_ends_the_offer_without_forwarding(self):
        self.start({"Fern letter.rtf": DEFINITE})
        a = self.offer_in("Fern letter.rtf")
        self.desk.key_idle = 100
        self.tick(1, idle=100)
        self.desk.text = DEFINITE.replace("this Friday, 11 December", "next month")
        self.desk.key_idle = 5000
        self.tick(1)
        self.assertNotIn(a["offer_id"], self.board.offers)
        self.assertEqual(self.act("accept", a)[0], 409)
        self.assertFalse(self.api_has(a["state"]["proposal"]["proposal_id"]))
        self.assertEqual(self.forwards, [])
        self.assert_feedback_only()

    def test_expired_click_between_ticks_revokes_only_the_old_proposal(self):
        self.start({"Fern letter.rtf": DEFINITE}, max_age_s=60)
        a = self.offer_in("Fern letter.rtf")
        pid = a["state"]["proposal"]["proposal_id"]
        self.assertTrue(self.api_has(pid))
        self.clock.t += 61_000
        self.assertEqual(self.act("accept", a)[0], 409)
        self.assertFalse(self.api_has(pid))
        self.assertNotIn(pid, self.app.executor.offers)
        self.assert_feedback_only()

    def test_feed_close_retires_unanswered_proposal_even_if_api_is_unavailable(self):
        self.start({"Fern letter.rtf": DEFINITE})
        a = self.offer_in("Fern letter.rtf")
        self.board.cancel = unittest.mock.Mock(side_effect=TimeoutError("private message"))
        self.board.close()
        self.board.cancel.assert_called_once_with(a["state"]["proposal"]["proposal_id"])
        self.assertEqual(self.act("accept", a)[0], 409)
        self.assertNotIn("private message", " ".join(self.logs))
        self.assert_feedback_only()

    def test_expiry_ends_the_offer_without_forwarding(self):
        self.start({"Fern letter.rtf": DEFINITE}, max_age_s=60)
        a = self.offer_in("Fern letter.rtf")
        self.clock.t += 61_000
        self.tick(1)
        self.assertEqual(self.board.offers, {})
        self.assertEqual(self.act("dismiss", a)[0], 409)
        self.assertEqual(self.forwards, [])
        self.assertNotIn("INV-204", self.w.waved_off)
        self.assert_feedback_only()

    def test_an_unrelated_session_does_not_touch_the_watchers_offer(self):
        self.start({"Fern letter.rtf": DEFINITE})
        a = self.offer_in("Fern letter.rtf")
        tab = build_notice_event("browser-tab-7", WindowState("Chrome", "INV-118"), 2500, "INV-118",
                                 visible_text=VAGUE, routine_hint="invoice-follow-up")
        status, other = self.app.handle("POST", "/api/v1/notice", tab)
        self.assertEqual((status, other["decision"]), (200, "offer"))
        status, body = self.act("dismiss", a)
        self.assertEqual((status, body["forwarded"], body["api_status"]), (200, True, 200))
        self.assertEqual(self.app.executor.current.get("browser-tab-7"), other["proposal_id"])  # untouched
        self.assert_feedback_only()

    def test_same_window_new_case_ends_the_offer_inside_the_cooldown(self):
        self.start({"Mail.rtf": DEFINITE}, cooldown_ms=20_000)
        a = self.offer_in("Mail.rtf")
        fired_at = self.w.detector.last_fire_ms
        self.desk.key_idle = 60_000
        self.tick(1, idle=100)  # a click that changes nothing
        self.tick(2)
        self.assertEqual(self.current()["offer_id"], a["offer_id"])  # unchanged content: still offered
        self.tick(1, idle=100)  # a click shows an already-paid INV-118 in the same window and title
        self.desk.text = PAID
        self.tick(1, idle=700)  # input settled: re-read once
        self.assertLess(self.clock.t - fired_at, 20_000)
        self.assertNotIn(a["offer_id"], self.board.offers)
        self.assertGreater(self.board.revision, a["revision"])
        status, body = self.act("accept", a)  # the old revision, still inside the cooldown
        self.assertEqual((status, body["error"]), (409, "stale"))
        self.assertEqual(self.forwards, [])
        self.assertEqual(self.notices, ["INV-204"])  # no extra notice during the cooldown
        pid = a["state"]["proposal"]["proposal_id"]
        self.assertFalse(self.api_has(pid))
        status, receipt = self.app.handle("POST", "/api/v1/execute", {
            "proposal_id": pid, "case_id": "INV-204", "workflow_id": "invoice-follow-up",
            "action_type": "schedule_followup",
        })
        self.assertEqual((status, receipt["status"]), (200, "failed"))
        self.assertNotIn(pid, self.app.executor.offers)
        while self.clock.t - fired_at < 20_000:
            self.tick(1)
            self.assertEqual(self.notices, ["INV-204"])
        self.tick(1)
        self.assertEqual(self.notices, ["INV-204", "INV-118"])  # after the cooldown: one fresh notice
        self.assertIsNone(self.current())  # paid: the brain stays silent
        self.assert_feedback_only()
