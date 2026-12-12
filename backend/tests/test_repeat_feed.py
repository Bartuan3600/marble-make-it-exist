"""Repeat suggestions are advisory. A checked example is not a verified user write."""
import unittest

from backend.tests import test_native_reminders as native
from backend.tests.test_watch import Desk, FakeClock, make_watcher
from backend.watch.core import HttpPoster
from backend.watch.offers import OfferBoard, FeedServer, OutcomePoster, content_fingerprint


class RepeatFeedTests(unittest.TestCase):
    def setUp(self):
        self.board = OfferBoard(log=lambda _: None)
        self.offer = dict(case_id="O-2001", workflow_id="log-new-orders", proposal_id="proposal-1",
                          decision="offer", kind="repeat_offer", action_type="none",
                          pill_text="Same for the other 2?", repeat_targets=[
                              dict(case_id="O-2002", label="O-2002", raw="private"),
                              dict(case_id="O-2003", label="O-2003")])

    def publish(self, p):
        return self.board.publish(p, "Numbers", "Orders", "fingerprint", front=True)

    def test_selective_repeat_payload_and_trace_sources(self):
        self.assertTrue(self.publish(dict(self.offer, learned_from=["forged"], evidence_quote="private")))
        p = self.board.snapshot()["current"]["state"]["proposal"]
        self.assertEqual(p["remaining_count"], 2)
        self.assertEqual(p["action_type"], "none")
        self.assertEqual(p["learned_from"], [])
        self.assertNotIn("verified_run_count", p)
        self.assertNotIn("private", str(p))
        p["repeat_targets"].clear()
        self.assertEqual(len(self.board.snapshot()["current"]["state"]["proposal"]["repeat_targets"]), 2)
        for workflow, ids in (("invoice-follow-up", ["demo-01", "demo-02"]),
                              ("purchase-routing", ["P-101", "P-102", "P-103", "P-104"])):
            self.publish(dict(self.offer, workflow_id=workflow, kind="offer", action_type="schedule_followup",
                              repeat_targets=[]))
            p = self.board.snapshot()["current"]["state"]["proposal"]
            self.assertEqual(p["learned_from"], ids)
            self.assertNotIn("verified_run_count", p)
            self.assertNotIn("repeat_targets", p)

    def test_unsafe_or_mismatched_repeats_are_not_published(self):
        for changes in (dict(action_type="route_purchase"), dict(ghost_fields=[{"value": "write"}]),
                        dict(repeat_targets=[]), dict(repeat_targets=[None]),
                        dict(repeat_targets=[{"case_id":"O-2001","label":"O-2001"}]),
                        dict(repeat_targets=self.offer["repeat_targets"] * 2)):
            with self.subTest(changes=changes):
                self.assertFalse(self.publish(dict(self.offer, **changes)))
        initial = self.publish(dict(self.offer, kind="offer", repeat_targets=[], action_type="route_purchase"))
        _, claim = self.board.act("accept", initial, self.board.revision)
        self.publish(dict(self.offer, proposal_id="newer"))
        self.assertFalse(self.board.follow_up(claim, dict(self.offer, proposal_id="late")))
        self.assertEqual(self.board.snapshot()["current"]["state"]["proposal"]["proposal_id"], "newer")

    def test_real_order_outcome_reaches_the_feed_but_cannot_write(self):
        api = native.ReminderTests()
        self.addCleanup(api.doCleanups)
        api.setUp()
        api.app.recall.popup_budget = 10
        desk = Desk({"Orders": ""})
        self.board.approve_reminder = lambda *_: (500, {"error": "wrong path"})
        watcher, _, _ = make_watcher(desk, FakeClock(), apps=("Numbers",), board=self.board,
                                     outcome=OutcomePoster(api.base, log=lambda _: None, token=api.key))
        feed = FeedServer(self.board, 0, on_act=watcher.on_feed_action, log=lambda _: None).start()
        self.addCleanup(feed.stop)
        def accept(current):
            payload = dict(action="accept", offer_id=current["offer_id"], revision=current["revision"])
            return api.post(payload, "/v1/act", port=feed.port)
        # Three pending, then two confirmed individual orders. All five are synthetic.
        for n in (3, 4, 5, 1, 2):
            case = "O-200" + str(n)
            visible = f"Order {case} | Customer: Fern Workshop | Item: Oak shelf | Qty: 2 | Amount: €240 | Status: new"
            event = dict(session_id=watcher.config.session_id, surface="desktop", workflow_hint="unknown",
                         app="Numbers", window_title="Orders", idle_ms=900, user_typing=False,
                         case_id=case, visible_text=visible)
            p = HttpPoster(api.base, token=api.key)(event)
            self.assertEqual(p["action_type"], "route_purchase")
            if n <= 2:
                self.assertTrue(self.board.publish(p, "Numbers", "Orders", content_fingerprint(visible), front=True))
                status, result = accept(self.board.snapshot()["current"])
                self.assertEqual((status, result["forwarded"]), (200, True))
        self.assertIsNone(self.board.snapshot()["current"])
        desk.show("Orders", app="Numbers")
        desk.text = visible
        desk.idle = 2000
        watcher.tick()
        cur = self.board.snapshot()["current"]
        self.assertIsNotNone(cur)
        repeat = cur["state"]["proposal"]
        self.assertEqual((repeat["kind"], repeat["workflow_id"], repeat["remaining_count"]),
                         ("repeat_offer", "log-new-orders", 3))
        self.assertEqual([x["case_id"] for x in repeat["repeat_targets"]], ["O-2003", "O-2004", "O-2005"])
        self.assertFalse(cur["state"]["executes"])
        self.assertEqual(accept(cur)[0], 200)
        self.assertEqual(accept(cur)[0], 409)
        self.assertEqual(api.diary.verified_reminders(), 0)
        self.assertFalse(api.app.executor.records)
