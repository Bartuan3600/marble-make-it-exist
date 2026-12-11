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

    def notice(self, text: str, today: date, rules_fast: bool) -> dict:
        diary_mod.reset_shared()
        learning_mod.reset_shared()
        self.addCleanup(diary_mod.reset_shared)
        self.addCleanup(learning_mod.reset_shared)
        engine = RecallEngine(PlaybookStore(), TelemetryClient(), today=lambda: today,
                              rules_fast=rules_fast)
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

    def test_paid_replies_stay_silent(self) -> None:
        for text in PAID:
            self.assert_silent(text, "payment_already_made")

    def test_copy_requests_stay_silent(self) -> None:
        for text in COPY:
            self.assert_silent(text, "not_a_payment_reply")

    def test_refused_date_never_schedules(self) -> None:
        for text in REFUSED:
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
