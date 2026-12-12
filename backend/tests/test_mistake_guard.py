"""Real loopback approval with fictional Mail. No native device or model calls."""
import unittest
from unittest.mock import patch

from backend.tests import test_native_reminders as native
from backend.watch.axtext import TextResult
from backend.watch.offers import FeedServer


class ReminderGuardTests(unittest.TestCase):
    def setUp(self):
        # Reuse the same Mail, watcher, HTTP and SQLite fixture as the receipt tests.
        self.bridge = native.ReminderTests()
        self.addCleanup(self.bridge.doCleanups)
        self.bridge.setUp()
        self.desk, self.clock, self.watcher, self.accept = self.bridge.mail_offer()

    def refused(self, warning=None):
        status, body = self.accept()
        self.assertEqual((status, body.get("error")), (409, "stale"))
        self.assertEqual(body.get("warning"), warning)
        self.assertFalse(body.get("forwarded"))
        self.assertNotIn("Fern", str(body))
        self.assertNotIn("INV-", str(body))
        self.assertNotIn("CONFIDENTIAL", str(body))
        self.assertIsNone(self.watcher.board.snapshot()["current"])
        self.assertFalse(self.watcher.board.outcomes)
        self.assertNotIn(self.watcher.config.session_id, self.bridge.app.executor.current)
        self.assertFalse(any(row["kind"] == "reminder_approved"
                             for row in self.bridge.diary.all_entries()))
        # No second save or stale warning, even if the old email reappears.
        self.desk.text = native.DEFINITE
        retry, payload = self.accept()
        self.assertEqual(retry, 409)
        self.assertNotIn("warning", payload)

    def test_paid_between_ticks_wins_over_the_quoted_promise(self):
        self.desk.text = "CONFIDENTIAL INV-204. Payment cleared today.\n> " + native.DEFINITE
        self.refused({"kind": "reply_rules_out", "reason": "payment_already_made"})

    def test_request_for_a_copy_is_not_labeled_paid(self):
        self.desk.text = "INV-204. Could you send a copy of the invoice?"
        self.refused({"kind": "reply_rules_out"})

    def test_negated_receipt_is_not_proof_of_payment(self):
        self.desk.text = "INV-204. No payment has been received."
        self.refused({"kind": "reply_rules_out"})

    def test_a_meeting_date_does_not_suggest_a_followup(self):
        self.desk.text = "INV-204. Our meeting is on 18 December."
        self.refused()

    def test_yearly_numbers_are_separate_invoices(self):
        from backend.recall.checks import reminder_conflict
        from datetime import date
        reply = "Regarding INV-2026-0114: we will pay on 18 December."
        args = (reply, "2026-12-21", date(2026, 12, 7))
        self.assertEqual(reminder_conflict("INV-2026-0113", *args, changed=True), {"kind": "wrong_case"})
        self.assertIsNone(reminder_conflict("INV-2026-0114", *args, changed=True))

    def test_unidentified_new_text_cannot_supply_a_reason(self):
        self.desk.text = "We have paid this invoice."
        self.refused()

    def test_secure_text_never_explains_a_refusal(self):
        self.watcher.read_text = lambda *_: TextResult(text="INV-204. We have paid.", skipped_secure=1)
        self.refused()

    def test_repeated_quote_and_interleaved_text_never_supply_a_date(self):
        self.desk.text = "INV-204.\n> We have paid.\nWe will pay on 18 December."
        self.refused()

    def test_different_invoice_wins_over_paid(self):
        self.desk.text = native.PAID
        self.refused({"kind": "wrong_case"})

    def fresh_offer(self):
        self.desk.text = "INV-204. We will pay on Friday, 18 December."
        conflict = {"kind": "date_mismatch", "suggestion": "2026-12-21"}
        self.assertEqual(self.accept()[1]["warning"], conflict)
        self.clock.t += 21_000  # ordinary activity after the watcher's notice cooldown
        native.drive(self.watcher, self.desk, self.clock, native.pause_after_typing() + [5000])
        review = self.watcher.board.snapshot()
        self.assertEqual(review["current"]["state"]["proposal"]["ghost_fields"][0]["value"],
                         conflict["suggestion"])
        self.assertEqual(self.accept()[0], 409)
        self.assertFalse(self.bridge.diary.reminder_pending(self.watcher.config.session_id, "INV-204"))
        feed = FeedServer(self.watcher.board, 0, on_act=self.watcher.on_feed_action,
                          on_note=self.watcher.on_feed_note, log=lambda _: None).start()
        self.addCleanup(feed.stop)

        def act(offer, action, **data):
            payload = dict(action=action, offer_id=offer["offer_id"], revision=offer["revision"], **data)
            return self.bridge.post(payload, "/v1/act", port=feed.port)

        return review, act

    def test_new_promise_requires_a_fresh_offer_and_approval(self):
        review, act = self.fresh_offer()
        status, result = act(review["current"], "accept")
        self.assertEqual((status, result["forwarded"]), (200, True))
        self.assertEqual(act(review["current"], "accept")[0], 409)
        self.assertTrue(self.bridge.diary.reminder_pending(self.watcher.config.session_id, "INV-204"))
        self.assertEqual(self.bridge.diary.verified_reminders(), 0)

    def test_user_correction_before_promised_day_still_stops(self):
        review, act = self.fresh_offer()
        self.assertEqual(act(review["current"], "note", user_note="Make it Wednesday")[0], 202)
        revised = self.watcher.board.wait(review["revision"] + 1, 2)["current"]
        self.assertNotEqual(revised["offer_id"], review["current"]["offer_id"])
        self.assertEqual(revised["state"]["proposal"]["ghost_fields"][0]["value"], "2026-12-16")
        self.accept = lambda: act(revised, "accept")
        self.refused({"kind": "date_mismatch", "suggestion": "2026-12-21"})

    def test_same_message_bad_proposal_still_stops(self):
        # A bad upstream date can survive the fingerprint check. Simulate this
        # without altering the Mail source, bypassing approval or invoking a model.
        offer = self.watcher.board.find(("Mail", "Inbox"))
        offer["proposal"]["ghost_fields"][0]["value"] = "2026-12-13"
        self.refused({"kind": "date_mismatch", "suggestion": "2026-12-14"})

    def test_quoted_old_payment_is_not_a_new_payment(self):
        self.desk.text = native.DEFINITE + "\n> INV-204. Payment cleared."
        self.refused()

    def test_incomplete_payment_text_is_not_evidence(self):
        self.watcher.read_text = lambda *_: TextResult(text="INV-204 is paid", stopped="chars")
        self.refused()

    def test_two_possible_payment_dates_have_no_single_replacement(self):
        self.desk.text = "INV-204. We will pay on Dec 18 or Dec 19."
        self.refused()

    def test_checker_failure_cannot_authorize(self):
        with patch("backend.recall.checks.run_all", side_effect=RuntimeError("CONFIDENTIAL")):
            self.refused()

    def test_normal_approval_still_requires_verified_receipt(self):
        status, body = self.accept()
        self.assertEqual((status, body.get("forwarded")), (200, True))
        self.assertNotIn("warning", body)
        self.assertEqual(self.bridge.diary.verified_reminders(), 0)
        self.assertEqual(self.accept()[0], 409)
