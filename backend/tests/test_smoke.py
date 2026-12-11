"""End-to-end smoke tests for Pip's base backend structure (MOCK_MODE=true)."""
from __future__ import annotations

import os
import unittest

from backend.api.server import PipApp


class PipBackendSmokeTests(unittest.TestCase):
    def setUp(self) -> None:
        os.environ["MOCK_MODE"] = "true"
        self.app = PipApp()

    def test_playbooks_seeded_from_marble_upstream(self) -> None:
        status, data = self.app.handle("GET", "/api/v1/playbooks")
        self.assertEqual(status, 200)
        ids = {p["workflow_id"] for p in data["playbooks"]}
        self.assertIn("invoice-follow-up", ids)
        self.assertIn("purchase-routing", ids)

    def test_notice_stays_silent_when_typing_or_waved_off(self) -> None:
        _, typing_res = self.app.handle(
            "POST",
            "/api/v1/notice",
            {
                "session_id": "s1",
                "surface": "browser",
                "workflow_hint": "invoice-follow-up",
                "case_id": "INV-204",
                "reply_visible": True,
                "idle_ms": 900,
                "user_typing": True,
            },
        )
        self.assertEqual(typing_res["decision"], "stay_silent")
        self.assertEqual(typing_res["reason_silent"], "user_typing")

        _, waved_res = self.app.handle(
            "POST",
            "/api/v1/notice",
            {
                "session_id": "s1",
                "surface": "browser",
                "workflow_hint": "invoice-follow-up",
                "case_id": "INV-204",
                "reply_visible": True,
                "idle_ms": 900,
                "user_typing": False,
                "waved_off_cases": ["INV-204"],
            },
        )
        self.assertEqual(waved_res["decision"], "stay_silent")
        self.assertEqual(waved_res["reason_silent"], "case_waved_off")

    def test_inv204_followup_edit_and_undo(self) -> None:
        _, proposal = self.app.handle(
            "POST",
            "/api/v1/notice",
            {
                "session_id": "s1",
                "surface": "browser",
                "workflow_hint": "invoice-follow-up",
                "case_id": "INV-204",
                "case_title": "Fern Workshop",
                "visible_text": "Thanks for checking. We will pay this Friday, 11 December.",
                "reply_visible": True,
                "idle_ms": 800,
                "user_typing": False,
            },
        )
        self.assertEqual(proposal["decision"], "offer")
        self.assertEqual(proposal["action_type"], "schedule_followup")
        self.assertEqual(proposal["ghost_fields"][0]["field_id"], "followup-date")

        _, receipt = self.app.handle(
            "POST",
            "/api/v1/execute",
            {
                "proposal_id": proposal["proposal_id"],
                "workflow_id": "invoice-follow-up",
                "case_id": "INV-204",
                "action_type": "schedule_followup",
                "edited_values": {"followup-date": "2026-12-15"},
            },
        )
        self.assertEqual(receipt["status"], "done")
        self.assertIn("2026-12-15", receipt["receipt_text"])
        self.assertTrue(receipt["undo_token"])

        _, undone = self.app.handle("POST", "/api/v1/undo", {"undo_token": receipt["undo_token"]})
        self.assertEqual(undone["status"], "undone")

    def test_inv118_draft_and_confirm_send_gate(self) -> None:
        _, proposal = self.app.handle(
            "POST",
            "/api/v1/notice",
            {
                "session_id": "s1",
                "surface": "desktop",
                "workflow_hint": "invoice-follow-up",
                "case_id": "INV-118",
                "case_title": "Alder Studio",
                "visible_text": "We are looking into this and expect to pay soon.",
                "reply_visible": True,
                "idle_ms": 750,
                "user_typing": False,
            },
        )
        self.assertEqual(proposal["action_type"], "draft_reminder")
        self.assertTrue(proposal["requires_send_confirmation"])

        _, receipt = self.app.handle(
            "POST",
            "/api/v1/execute",
            {
                "proposal_id": proposal["proposal_id"],
                "workflow_id": "invoice-follow-up",
                "case_id": "INV-118",
                "action_type": "draft_reminder",
            },
        )
        self.assertEqual(receipt["status"], "awaiting_send_confirmation")
        self.assertTrue(receipt["confirm_send_prompt"])

        _, sent = self.app.handle(
            "POST",
            "/api/v1/confirm-send",
            {"run_id": receipt["run_id"], "confirmed": True},
        )
        self.assertEqual(sent["status"], "done")
        self.assertIn("sent", sent["receipt_text"].lower())

    def test_p104_mid_run_ask_and_resume(self) -> None:
        _, proposal = self.app.handle("POST", "/api/v1/notice", {
            "session_id": "s1", "surface": "browser", "workflow_hint": "purchase-routing",
            "case_id": "P-104", "facts_visible": True, "idle_ms": 600, "user_typing": False,
            "visible_text": "Budget €900 | Copper Fern: Inactive / Lunar Birch: Active",
        })
        _, paused = self.app.handle(
            "POST",
            "/api/v1/execute",
            {
                "proposal_id": proposal["proposal_id"],
                "workflow_id": "purchase-routing",
                "case_id": "P-104",
                "action_type": "route_purchase",
            },
        )
        self.assertEqual(paused["status"], "needs_user_input")
        self.assertIn("Vendor review", paused["mid_run_question"])

        _, done = self.app.handle(
            "POST",
            "/api/v1/execute",
            {
                "proposal_id": proposal["proposal_id"],
                "workflow_id": "purchase-routing",
                "case_id": "P-104",
                "action_type": "route_purchase",
                "operator_answer": "Vendor review",
            },
        )
        self.assertEqual(done["status"], "done")
        self.assertEqual(done["run_id"], paused["run_id"])
        self.assertEqual(done["receipt_text"], "P-104 → Vendor review")


if __name__ == "__main__":
    unittest.main()
