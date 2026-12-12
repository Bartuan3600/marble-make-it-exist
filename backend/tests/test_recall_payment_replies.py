"""Issue #86: paid, copy-request and refused-date replies never schedule a follow-up.

Seven independent synthetic replies used to produce a follow-up even though the built-in
evaluation passed. Each row runs with the live-model path off (MOCK_MODE) and with
rules_fast on, on the Dec 11 clock and on the Dec 7 practice clock.
"""
from __future__ import annotations

import os
import unittest
from datetime import date
from unittest import mock

from backend.recall import diary as diary_mod
from backend.recall import learning as learning_mod
from backend.recall.engine import RecallEngine
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient

CLEAN_ENV = {
    "MOCK_MODE": "true",
    "LANGFUSE_PUBLIC_KEY": "",
    "LANGFUSE_SECRET_KEY": "",
    "OPENAI_API_KEY": "",
    "OPENAI_BASE_URL": "",
    "OPENAI_MODEL": "",
    "OPENAI_DECISION_MODEL": "",
    "PIP_TODAY": "",
    "PIP_DIARY_PATH": "",
    "PIP_LEARNED_PATH": "",
}
CLOCKS = {"dec11": date(2026, 12, 11), "dec7_practice": date(2026, 12, 7)}

PAID = [
    "The money left our account on Monday.",
    "Our payment cleared today. Please check your records.",
    "You received our payment today. Please check your records.",
    "Our payment went through today. Please check your records.",
    "Our payment cleared on 8 December. Please check your records.",
    "Our payment has cleared. Please check your records.",
]
COPY = [
    "Could you email the invoice again? We will pay on 18 December.",
    "Please send another copy of this invoice so we can pay on 18 December.",
]
REFUSED = [
    "We will not pay on 18 December. The invoice is disputed.",
    "We will not pay on 11 December. We will pay on 18 December.",
    "We won’t pay on 18 December, we dispute this invoice.",
]
STILL_ELIGIBLE = [
    "Payment is scheduled for 18 December.",
    "Transfer is booked for 18 December.",
    "We have not yet paid the invoice. We will pay on 18 December.",
    "We haven't paid it yet. We'll pay on 18 December.",
    "We haven’t paid it yet. We’ll pay on 18 December.",
]


class PaymentReplyTests(unittest.TestCase):
    def setUp(self) -> None:
        patcher = mock.patch.dict(os.environ, CLEAN_ENV)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.n = 0

    def notice(self, text: str, today: date, rules_fast: bool, llm=None) -> dict:
        diary_mod.reset_shared()
        learning_mod.reset_shared()
        self.addCleanup(diary_mod.reset_shared)
        self.addCleanup(learning_mod.reset_shared)
        engine = RecallEngine(PlaybookStore(), TelemetryClient(), today=lambda: today,
                              rules_fast=rules_fast, llm=llm)
        self.n += 1
        return engine.evaluate_notice({
            "session_id": "qa", "surface": "browser", "workflow_hint": "invoice-follow-up",
            "case_id": "INV-%d" % (9300 + self.n), "case_title": "Synthetic Co",
            "visible_text": text, "reply_visible": True, "idle_ms": 900, "user_typing": False,
        })

    def each(self):
        for clock, today in CLOCKS.items():
            for rules_fast in (False, True):
                yield clock, today, rules_fast

    def assert_silent(self, text: str, reason=None) -> None:
        for clock, today, rules_fast in self.each():
            with self.subTest(text=text, clock=clock, rules_fast=rules_fast):
                p = self.notice(text, today, rules_fast)
                self.assertEqual(p["decision"], "stay_silent", p)
                self.assertNotEqual(p.get("action_type"), "schedule_followup", p)
                self.assertFalse(p.get("ghost_fields"), p)  # nothing executable left behind
                if reason:
                    self.assertEqual(p["reason_silent"], reason, p)

    def test_desktop_case_binding_and_neutral_greeting(self):
        diary_mod.reset_shared()
        learning_mod.reset_shared()
        self.addCleanup(diary_mod.reset_shared)
        self.addCleanup(learning_mod.reset_shared)
        engine = RecallEngine(PlaybookStore(), TelemetryClient(), today=lambda: CLOCKS["dec11"])

        def decide(text, title="Re: Invoice INV-118"):
            return engine.evaluate_notice({
                "session_id": "desktop", "surface": "desktop", "app": "Mail",
                "window_title": title, "case_title": title, "case_id": "INV-118",
                "visible_text": text, "idle_ms": 2400, "user_typing": False,
            })

        for text in ("We will pay invoice INV-901 on 18 Dec.",
                     "INV-118 needs checking. We will pay inv-119 on 18 December."):
            with self.subTest(text=text):
                self.assertEqual(decide(text)["decision"], "stay_silent")
        same = decide("We will pay INV-118 on 18 December.\n> INV-901 was a different order.")
        self.assertEqual(same["action_type"], "schedule_followup")
        for title in ("INV-118", "Re: Invoice INV-118", "Inbox"):
            draft = decide("About invoice INV-118, we are looking into it and expect to pay soon.", title)
            self.assertEqual(draft["action_type"], "draft_reminder")
            body = draft["ghost_fields"][0]["value"]
            self.assertTrue(body.startswith("Hello,\n"), body)
            self.assertIn("INV-118", body)

    def test_paid_replies_stay_silent(self) -> None:
        for text in PAID:
            self.assert_silent(text, "payment_already_made")

    def test_copy_requests_stay_silent(self) -> None:
        for text in COPY:
            self.assert_silent(text, "not_a_payment_reply")

    def test_refused_date_never_schedules(self) -> None:
        for text in REFUSED:
            self.assert_silent(text)

    def test_a_date_is_not_itself_a_payment_commitment(self) -> None:
        for text in (
            "Payment is not scheduled for 18 December.",
            "The transfer isn’t booked for 18 December.",
            "Payment scheduled for 18 December has been cancelled.",
            "We will pay on 18 December if the board approves.",
            "The transfer for 18 December is on hold.",
            "Is payment scheduled for 18 December?",
            "A payment review meeting is scheduled for 18 December.",
        ):
            self.assert_silent(text)

    def test_a_confident_model_cannot_override_a_denied_or_conditional_date(self) -> None:
        model = mock.Mock(model="stub")
        model.classify.return_value = ("promises_date", 0.99)
        for text in ("Payment is not scheduled for 18 December.",
                     "We will pay on 18 December if the board approves.",
                     "On 18 December we'll decide when we will pay the balance.",
                     "On 18 December we'll let you know which day we'll pay.",
                     "We will pay the rent on 18 December. Your bill will have to wait.",
                     "Please cancel the payment scheduled for 18 December.",
                     "Payment is scheduled for 18 December. We've called it off.",
                     "We will pay on 18 December provided we get the loan."):
            with self.subTest(text=text):
                result = self.notice(text, CLOCKS["dec11"], False, llm=model)
                self.assertEqual(result["decision"], "stay_silent", result)
                self.assertFalse(result.get("ghost_fields"))
        self.assertTrue(model.classify.called)

    def test_newest_reply_and_unique_payment_day(self) -> None:
        for reply, expected in (
            ("We reopen on 16 Dec. We will pay on 18 Dec.", "2026-12-21"),
            ("The office reopens on 16 Dec. Payment to you is scheduled for 18 Dec.", "2026-12-21"),
            ("The order was placed on 16 Dec. We will send you the funds on 18 Dec.", "2026-12-21"),
            ("The 16 Dec run is for wages. Your invoice is in the 18 Dec run and will be paid that day.", "2026-12-21"),
            ("This will be paid in full on 18 December.", "2026-12-21"),
            ("We will pay in full a week from today.", "2026-12-21"),
            ("We will pay on 21/12/2026.", "2026-12-22"),
            ("We will pay on 12/21/2026.", "2026-12-22"),
            ("We will pay on 16 Dec.\n> We will pay on 22 Dec.", "2026-12-17"),
        ):
            with self.subTest(reply=reply):
                p = self.notice(reply, CLOCKS["dec11"], True)
                self.assertEqual(p["action_type"], "schedule_followup", p)
                self.assertEqual(p["ghost_fields"][0]["value"], expected)
                self.assertIn(p["evidence_quote"], reply.split("\n")[0])
                self.assertEqual(p["evidence_quote"], reply.split("\n")[0].split(". ")[-1])

    def test_pending_decisions_and_incoming_funds_are_not_payment_promises(self) -> None:
        for reply in (
            "The payment scheduled for 22 December is now void.",
            "We need approval to release the payment on 18 Dec.",
            "I have yet to confirm we will transfer the balance on 18 December.",
            "Our distributor will pay us on December 18. We can discuss terms then.",
            "Our customer will wire the full sum to us on 18 December.",
            "We will send you our payment proposal on December 18.",
            "I will pay the equipment hire on 18 Dec. Your invoice is still with my director.",
            "We'll settle the rent on December 18. The outstanding bill remains under review.",
            "We already paid that invoice on December 18.",
        ):
            self.assert_silent(reply)

    def test_uncertain_or_obsolete_dates_have_no_action(self) -> None:
        for text in (
            "I will send the payment details on 22 December.",
            "We will pay on 21 December unless the order is cancelled.",
            "We will pay on 18 December. That promise is withdrawn.",
            "No date yet.\n> We will pay on 17 December.",
            "No date yet.\nOn 11 December, Pat wrote:\nWe will pay on 17 December.",
            "We will pay on 03/04/2027.",
            "We will pay on 18 December or 21 December.",
            "We will pay on 18 December. We will also pay on 21 December.",
        ):
            self.assert_silent(text)

    def test_not_yet_paid_still_schedules_monday_dec_21(self) -> None:
        for text in STILL_ELIGIBLE:
            for clock, today, rules_fast in self.each():
                with self.subTest(text=text, clock=clock, rules_fast=rules_fast):
                    p = self.notice(text, today, rules_fast)
                    self.assertEqual(p["decision"], "offer", p)
                    self.assertEqual(p["action_type"], "schedule_followup", p)
                    values = {g["field_id"]: g["value"] for g in p["ghost_fields"]}
                    self.assertEqual(values.get("followup-date"), "2026-12-21", p)


if __name__ == "__main__":
    unittest.main()
