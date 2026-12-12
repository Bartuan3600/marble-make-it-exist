"""Loopback API and watcher with fictional Mail input and simulated EventKit attestations."""

import http.client
import json
import os
import secrets
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch

from backend.api.server import PipApp, create_server
from backend.recall.diary import SessionDiary
from backend.tests.test_watch import DEFINITE, PAID, Desk, FakeClock, drive, make_watcher, pause_after_typing
from backend.watch import cli
from backend.watch.axtext import TextResult
from backend.watch.core import HttpPoster
from backend.watch.offers import FeedServer, OfferBoard, reminder_approval


class ReminderTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.path = os.path.join(root.name, "private.sqlite")
        self.key = secrets.token_hex(32)
        self.env = dict(MOCK_MODE="true", PIP_DB_PATH=":memory:", PIP_LEARNED_PATH=":memory:",
                        PIP_DIARY_PATH=":memory:", PIP_TODAY="2026-12-12", PIP_REMINDER_TOKEN=self.key)
        env = patch.dict(os.environ, self.env)
        env.start()
        self.addCleanup(env.stop)
        self.diary = SessionDiary(self.path)
        self.addCleanup(self.diary._conn.close)
        with patch("backend.recall.engine.shared_diary", return_value=self.diary):
            self.app = PipApp()
        self.addCleanup(self.app.store._conn.close)
        self.addCleanup(self.app.executor.close)
        api = create_server(port=0, app=self.app)
        threading.Thread(target=api.serve_forever, kwargs={"poll_interval": .01}, daemon=True).start()
        self.addCleanup(api.server_close)
        self.addCleanup(api.shutdown)
        self.port = api.server_port
        self.base = f"http://127.0.0.1:{self.port}"
        self.event = dict(session_id="test-mail", surface="desktop", case_id="INV-204", app="Mail",
                          workflow_hint="unknown", routine_hint="invoice-follow-up", idle_ms=2000,
                          user_typing=False, reply_visible=True, window_title="Invoice INV-204",
                          visible_text="Private sender re INV-204. We will pay on Friday, 11 December.")

    def post(self, payload, path="/_native/reminder", *, port=None, key=None, origin=None):
        httpc = http.client.HTTPConnection("127.0.0.1", port or self.port, timeout=5)
        headers = {"Content-Type": "application/json"}
        headers["Authorization"] = "Bearer " + (self.key if key is None else key)
        if origin:
            headers["Origin"] = origin
        try:
            httpc.request("POST", path, json.dumps(payload), headers)
            response = httpc.getresponse()
            return response.status, json.loads(response.read())
        finally:
            httpc.close()

    def offer(self, **overrides):
        event = dict(self.event, **overrides)
        proposal = HttpPoster(self.base, token=self.key)(event)
        return dict(kind="approved", session_id=event["session_id"], case_id=event["case_id"],
                    offer_id="offer-" + secrets.token_hex(6), revision=4, proposal_id=proposal["proposal_id"])

    def saved(self, approval):
        return {k: v for k, v in dict(approval, kind="finished", item_id="private-event-1",
                                      due_date="2026-12-14", verified=True, elapsed_ms=418).items()
                if k != "session_id"}

    def counts(self):
        stats = self.app.recall.stats("test-mail")
        return stats["tasks_done"], stats["undone"]

    def test_correct_save_switch_retry_and_undo(self):
        original = self.offer()
        corrected = self.offer(in_reply_to=original["proposal_id"], user_note="Make it Wednesday")
        self.assertEqual(self.post(original)[0], 409)
        self.assertEqual(self.post(corrected)[0], 200)
        self.assertEqual(self.counts(), (0, 0))
        stale = self.saved(corrected)
        self.assertEqual(self.post(stale)[0], 409)
        receipt = dict(stale, due_date="2026-12-16")
        self.offer(case_id="INV-317", visible_text="Payment scheduled for 18 December for invoice INV-317.")
        with ThreadPoolExecutor(max_workers=4) as pool:
            replies = list(pool.map(self.post, [receipt] * 4))
        self.assertEqual(replies, [(200, {"ok": True, "kind": "finished", "verified_count": 1,
                                         "elapsed_ms": 418})] * 4)
        self.assertEqual(self.counts(), (1, 0))
        # Fresh SQLite connection, no active offer needed.
        self.diary = self.app.recall.diary = SessionDiary(self.path)
        self.addCleanup(self.diary._conn.close)
        undo = dict(receipt, kind="undone")
        del undo["elapsed_ms"]
        self.assertEqual(self.post(dict(undo, verified=False))[0], 400)  # Manually changed item.
        self.assertEqual(self.post(dict(undo, item_id="other"))[0], 409)
        self.assertEqual(self.counts(), (1, 0))
        for _ in range(2):
            self.assertEqual(self.post(undo), (200, {"ok": True, "kind": "undone", "verified_count": 0}))
        self.assertEqual(self.post(receipt)[0], 409)
        self.assertEqual(self.counts(), (1, 1))
        self.assertEqual(self.app.executor.runs, {})
        data = json.dumps(self.diary.all_entries())
        for text in ("Private sender", "Make it Wednesday", self.key, receipt["item_id"]):
            self.assertNotIn(text, data)

    def test_only_exact_verified_result_after_native_approval(self):
        approval = self.offer()
        save = self.saved(approval)
        self.assertEqual(self.post(save)[0], 409)
        for change in (dict(session_id="new"), dict(proposal_id="wrong"), dict(case_id="other")):
            self.assertEqual(self.post(dict(approval, **change))[0], 409)
        self.assertEqual(self.post(approval)[0], 200)
        self.assertEqual(self.post(approval)[0], 409)
        for change in (dict(case_id="INV-999"), dict(revision=5), dict(offer_id="offer-123456abcdef")):
            self.assertEqual(self.post(dict(save, **change))[0], 409)
        for change in (dict(verified=1), dict(verified=False), dict(item_id=" "), dict(revision=True),
                       dict(elapsed_ms=-1), dict(elapsed_ms=False), dict(text="do not store")):
            self.assertEqual(self.post(dict(save, **change))[0], 400)
        del save["elapsed_ms"]
        self.assertEqual(self.post(dict(save, kind="undone"))[0], 409)
        self.assertEqual(self.counts(), (0, 0))
        self.assertEqual(self.post(save), (200, {"ok": True, "kind": "finished", "verified_count": 1}))
        self.assertEqual(self.post(dict(save, item_id="different"))[0], 409)

    def test_untrusted_or_non_reminder_requests_cannot_count(self):
        approval = self.offer()
        for key in ("", "b" * 64):
            self.assertEqual(self.post(approval, key=key)[0], 403)
        self.assertEqual(self.post(approval, origin=self.base)[0], 403)
        public = {k: approval[k] for k in ("session_id", "case_id", "proposal_id")}
        self.assertEqual(self.post(dict(public, kind="finished"), "/api/v1/outcome")[0], 400)
        self.assertEqual(self.post(dict(public, kind="accepted"), "/api/v1/outcome")[0], 409)
        execution = dict(public, action_type="schedule_followup", workflow_id="invoice-follow-up")
        self.assertEqual(self.post(execution, "/api/v1/execute")[1]["status"], "failed")
        self.assertFalse(self.app.executor.runs)
        draft = self.offer(visible_text="We expect to pay soon. Best, Fern Workshop. INV-204")
        self.assertEqual(self.post(draft)[0], 409)
        self.assertEqual(self.post(self.offer(surface="browser"))[0], 409)
        self.assertEqual(self.counts(), (0, 0))

    def test_pending_blocks_reoffer_and_definite_failure_allows_a_fresh_attempt(self):
        approval = self.offer()
        self.assertEqual(self.post(approval)[0], 200)
        again = HttpPoster(self.base, token=self.key)(self.event)
        self.assertEqual(again["decision"], "stay_silent")
        cancelled = dict(approval, kind="not_saved")
        del cancelled["session_id"]
        self.assertEqual(self.post(dict(cancelled, revision=3))[0], 409)
        self.assertEqual(self.post(cancelled)[0], 200)
        self.assertEqual(self.post(cancelled)[0], 200)
        self.assertEqual(self.post(self.saved(approval))[0], 409)
        self.assertEqual(self.counts(), (0, 0))
        fresh = HttpPoster(self.base, token=self.key)(self.event)
        self.assertEqual(fresh["decision"], "offer")
        self.assertNotEqual(fresh["proposal_id"], approval["proposal_id"])
        self.assertNotIn("past runs", fresh["source_summary"])

    def test_count_only_distinct_verified_items_and_zero_trust_from_clicks(self):
        for i in range(3):
            approval = self.offer(session_id=f"session-{i}")
            self.assertEqual(self.post(approval)[0], 200)
            self.assertEqual(self.app.recall.stats()["tasks_done"], 0)
        first = self.saved(approval)
        self.assertEqual(self.post(first)[1]["verified_count"], 1)
        self.assertEqual(self.post(dict(first, elapsed_ms=982))[1]["elapsed_ms"], 418)
        self.assertEqual(HttpPoster(self.base, token=self.key)(dict(self.event, session_id="session-2"))["decision"], "stay_silent")
        suggestion = HttpPoster(self.base, token=self.key)(self.event)
        self.assertIn("1 verified", suggestion["source_summary"])
        next_offer = self.offer(session_id="new-session")
        self.assertEqual(self.post(next_offer)[0], 200)
        second = self.saved(next_offer)
        self.assertEqual(self.post(second)[0], 409)
        self.assertEqual(self.post(dict(second, item_id="second"))[1]["verified_count"], 2)
        self.assertEqual(self.app.recall.stats()["done_without_asking"], 0)
        self.assertFalse(self.app.executor.runs)

    def test_default_off_and_nonlocal_or_invalid_configuration_fails_closed(self):
        for url in ("http://example.invalid", "http://bad@localhost:8000", self.base + "/redirect"):
            with self.assertRaises(ValueError):
                reminder_approval(url, self.key, "s")
        with self.assertRaises(ValueError):
            reminder_approval(self.base, "invalid", "s")
        self.app.executor.reminder_token = ""
        event = self.offer()
        self.assertEqual(self.post(event)[0], 404)
        public = {k: event[k] for k in ("session_id", "case_id", "proposal_id")}
        self.assertEqual(self.post(dict(public, kind="accepted"), "/api/v1/outcome")[0], 200)

    def test_api_unavailable_to_watcher_means_no_forwarded_approval(self):
        approval = self.offer()
        post_approval = reminder_approval(self.base, secrets.token_hex(32), approval["session_id"])
        status, reply = post_approval(approval, approval["revision"])
        self.assertEqual((status, reply["api_status"]), (502, 403))
        self.assertFalse(reply.get("forwarded"))
        self.assertEqual(self.post(self.saved(approval))[0], 409)
        self.assertFalse(self.diary.reminder_pending("test-mail", "INV-204"))

    def mail_offer(self):
        desk, clock = Desk({"Inbox": DEFINITE}), FakeClock(1_000)
        desk.show("Inbox", app="Mail")
        api = HttpPoster(self.base, token=self.key)
        board = OfferBoard(clock_s=lambda: clock.t / 1000, cancel=api.cancel, log=lambda _: None)
        watcher, _, _ = make_watcher(desk, clock, apps=("Mail",), board=board, poster=api,
                                     hint="Mail=invoice-follow-up", no_screenshots=True, cooldown_ms=20_000)
        board.approve_reminder = reminder_approval(self.base, self.key, watcher.config.session_id)
        feed = FeedServer(board, 0, on_act=watcher.on_feed_action, log=lambda _: None).start()
        self.addCleanup(feed.stop)
        drive(watcher, desk, clock, pause_after_typing() + [5000])
        current = board.snapshot()["current"]
        self.assertEqual(current["state"]["proposal"]["case_id"], "INV-204")
        act = dict(action="accept", offer_id=current["offer_id"], revision=current["revision"])
        return desk, clock, watcher, lambda: self.post(act, "/v1/act", port=feed.port)

    def assert_no_approval(self, watcher, accept):
        status, reply = accept()
        self.assertEqual((status, reply.get("error")), (409, "stale"))
        self.assertEqual(accept()[0], 409)
        self.assertFalse(watcher.board.outcomes)
        self.assertFalse(self.diary.reminder_pending(watcher.config.session_id, "INV-204"))
        self.assertFalse(any(row["kind"] == "reminder_approved" for row in self.diary.all_entries()))

    def test_slow_mail_switch_retires_offer_even_during_cooldown(self):
        for paid in (PAID, PAID.replace("INV-118", "INV-204")):
            with self.subTest(paid=paid):
                desk, clock, watcher, accept = self.mail_offer()
                drive(watcher, desk, clock, [0, 300, 600, 900])
                self.assertIsNotNone(watcher.board.snapshot()["current"])
                desk.text = paid
                drive(watcher, desk, clock, range(1_200, 15_001, 300))
                self.assertEqual(watcher.notice_count, 1)
                self.assertIsNone(watcher.board.snapshot()["current"])
                self.assertNotIn(watcher.config.session_id, self.app.executor.current)
                self.assert_no_approval(watcher, accept)

    def test_change_between_ticks_is_rechecked_before_approval(self):
        desk, _, watcher, accept = self.mail_offer()
        desk.text = PAID.replace("INV-118", "INV-204")
        self.assert_no_approval(watcher, accept)
        self.assertNotIn(watcher.config.session_id, self.app.executor.current)

    def test_incomplete_read_of_identical_text_cannot_authorize(self):
        _, _, watcher, accept = self.mail_offer()
        watcher.read_text = lambda *_: TextResult(text=DEFINITE, stopped="time")
        self.assert_no_approval(watcher, accept)

    def test_switch_during_read_cannot_authorize(self):
        desk, _, watcher, accept = self.mail_offer()

        def switch(*args):
            desk.app = "Other"
            return TextResult(text=DEFINITE)

        watcher.read_text = switch
        self.assert_no_approval(watcher, accept)

    def test_offer_expiring_during_read_cannot_authorize(self):
        _, clock, watcher, accept = self.mail_offer()

        def delayed(*args):
            clock.t += 1_801_000
            return TextResult(text=DEFINITE)

        watcher.read_text = delayed
        self.assert_no_approval(watcher, accept)

    def test_offer_can_be_retired_while_approval_reads_mail(self):
        _, _, watcher, accept = self.mail_offer()
        reading, resume = threading.Event(), threading.Event()

        def blocked(*args):
            reading.set()
            resume.wait(3)
            return TextResult(text=DEFINITE)

        watcher.read_text = blocked
        with ThreadPoolExecutor(max_workers=1) as pool:
            result = pool.submit(accept)
            try:
                self.assertTrue(reading.wait(2))
                self.assertEqual(watcher.board.retire_all("superseded"), 1)
            finally:
                resume.set()
            self.assertEqual(result.result(timeout=3)[0], 409)
        self.assert_no_approval(watcher, accept)

    def test_different_window_with_same_title_and_text_cannot_authorize(self):
        desk, _, watcher, accept = self.mail_offer()
        desk.window_id += 1
        self.assert_no_approval(watcher, accept)

    def test_parked_offer_cannot_authorize_a_native_write(self):
        desk, clock, watcher, accept = self.mail_offer()
        desk.app = "Other"
        drive(watcher, desk, clock, [100])
        self.assertEqual(len(watcher.board.snapshot()["parked"]), 1)
        self.assert_no_approval(watcher, accept)

    def test_watcher_forwarding_binds_the_original_revision(self):
        desk, clock = Desk({"Inbox": DEFINITE}), FakeClock(1_000)
        desk.show("Inbox", app="Mail")

        logs = []

        def verify(watcher):
            feed = feeds[0]
            board = feed.board
            watcher.async_post = False
            watcher.clock_ms = clock
            drive(watcher, desk, clock, pause_after_typing() + [5000])
            current = board.snapshot()["current"]
            act = dict(action="accept", offer_id=current["offer_id"], revision=current["revision"])

            def submit(payload):
                return self.post(payload, "/v1/act", port=feed.port)

            self.assertEqual(submit(dict(act, revision=99))[0], 409)
            status, reply = submit(act)
            self.assertEqual((status, reply.get("forwarded")), (200, True))
            self.assertEqual(submit(act)[0], 409)
            receipt = self.saved(dict(offer_id=act["offer_id"], revision=act["revision"],
                                      proposal_id=reply["proposal_id"], case_id=reply["case_id"]))
            self.assertEqual(self.post(receipt)[0], 200)
            self.assertNotIn(self.key, str(reply))
            self.assertNotIn(self.key, str(logs))

        feeds = []
        with patch("backend.watch.cli.Watcher.run", autospec=True, side_effect=lambda w, **kw: verify(w)):
            self.assertEqual(cli.main(["--on", "--apps", "Mail", "--api", self.base, "--feed-port", "0",
                                       "--hint", "Mail=invoice-follow-up", "--no-screenshots"],
                                      env=self.env, system_factory=lambda: desk, on_feed=feeds.append,
                                      log=logs.append), 0)
