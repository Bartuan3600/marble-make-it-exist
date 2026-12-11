"""End-to-end smoke tests for Pip's base backend structure (MOCK_MODE=true)."""
from __future__ import annotations

import os
import unittest
from datetime import date
from unittest.mock import patch

from backend.api.server import PipApp
from backend.recall.diary import SessionDiary
from backend.recall.learning import LearningOverlay
from backend.watch.core import WindowState, build_notice_event


class PipBackendSmokeTests(unittest.TestCase):
    def setUp(self) -> None:
        env = patch.dict(os.environ, {
            "MOCK_MODE": "true", "PIP_DB_PATH": ":memory:",
            "PIP_DIARY_PATH": ":memory:", "PIP_LEARNED_PATH": ":memory:",
        })
        env.start()
        self.addCleanup(env.stop)
        self.app = PipApp()
        self.app.recall.diary = SessionDiary(":memory:")
        self.app.recall.learning = LearningOverlay(":memory:")

    def test_observe_validates_whole_batch_and_redacts_secure_fields(self):
        def observe(body):
            return self.app.handle("POST", "/api/v1/observe", body)

        step = {
            "session_id": "mac", "surface": "desktop", "app": "Numbers", "window_title": "Private workbook",
            "kind": "type", "target": "Date", "value": "Private input", "ts_ms": 100,
        }
        for bad in (
            {"screenshot_b64": "abc"}, {"value": "x" * 121}, {"target": "x" * 81},
            {"ts_ms": -1}, {"ts_ms": True}, {"kind": "send"}, {"case_id": None}, {"surface": []},
        ):
            self.assertEqual(observe({"events": [step, {**step, **bad}]})[0], 400)
        for bad in ({"events": None}, {"events": [None]}, {"events": [step], "extra": 1}, {}):
            self.assertEqual(observe(bad)[0], 400)
        self.assertEqual(self.app.recall.diary.entries("mac"), [])
        self.assertEqual(observe({"events": []}), (200, {"accepted": 0}))
        self.assertEqual(observe(step), (200, {"accepted": 1}))
        self.assertEqual(observe({"events": [
            {**step, "kind": "save", "case_id": "INV-204", "target": "Save"},
            {**step, "session_id": "other", "kind": "switch", "target": "Mail"},
        ]}), (200, {"accepted": 2}))
        lines = self.app.recall.diary.lines("mac")
        self.assertEqual(len(lines), 2)
        self.assertIn("type Date", lines[0])
        self.assertIn("INV-204", lines[1])
        self.assertNotIn("Private", str(lines))
        self.assertNotIn("Mail", str(lines))
        self.assertEqual(observe({**step, "target": "Password", "value": "secret example"})[0], 200)
        self.assertNotIn("secret example", str(self.app.recall.diary.entries("mac")))
        self.assertEqual(self.app.recall.steps("mac")[0]["target"], "Date")
        self.assertFalse(self.app.telemetry.local_spans)
        self.assertFalse(self.app.executor.offers)

    def test_reply_updates_the_offer_and_rejects_stale_instructions(self):
        event = {
            "session_id": "notes", "surface": "browser", "case_id": "INV-204", "idle_ms": 900,
            "workflow_hint": "invoice-follow-up", "user_typing": False, "reply_visible": True,
            "visible_text": "We will pay this Friday.",
        }
        _, initial = self.app.handle("POST", "/api/v1/notice", event)
        note = {**event, "user_note": "two days later", "in_reply_to": initial["proposal_id"]}
        _, updated = self.app.handle("POST", "/api/v1/notice", note)
        self.assertEqual(updated["ghost_fields"][0]["value"], "2026-12-16")
        self.assertEqual(self.app.handle("POST", "/api/v1/notice", note)[1]["decision"], "stay_silent")
        self.assertFalse(self.app.executor.records)
        self.assertEqual(self.app.handle("POST", "/api/v1/execute", initial)[1]["status"], "failed")
        self.assertEqual(self.app.handle("POST", "/api/v1/execute", updated)[1]["record"]["date"], "2026-12-16")

    def test_follow_up_proposal_returns_targets_without_batch_authority(self):
        self.app.recall.popup_budget = 4  # Three notices plus one repeat in the same hour.
        for case in ("INV-402", "INV-204", "INV-317"):
            key = {"session_id": "repeat", "case_id": case}
            _, p = self.app.handle("POST", "/api/v1/notice", {
                **key, "surface": "browser", "workflow_hint": "invoice-follow-up", "idle_ms": 900,
                "user_typing": False, "reply_visible": True, "visible_text": "We will pay on 23 December.",
            })
            if case != "INV-402":
                status, result = self.app.handle("POST", "/api/v1/outcome", {
                    **key, "kind": "accepted", "proposal_id": p["proposal_id"],
                })
                self.assertEqual(status, 200)
        follow_up = result["next_proposal"]
        self.assertEqual(follow_up["kind"], "repeat_offer")
        self.assertEqual(self.app.handle("POST", "/api/v1/execute", follow_up)[1]["status"], "failed")
        _, accepted = self.app.handle("POST", "/api/v1/outcome", {
            **key, "proposal_id": follow_up["proposal_id"], "kind": "accepted",
        })
        self.assertEqual(accepted["repeat_targets"], [{"case_id": "INV-402", "label": "INV-402"}])
        self.app.recall.popup_budget = 8
        self.app.recall.contract_v2 = False
        _, advisory = self.app.handle("POST", "/api/v1/notice", {
            **key, "surface": "browser", "workflow_hint": "invoice-follow-up", "idle_ms": 900,
            "user_typing": False, "reply_visible": True, "visible_text": "We will pay on 23 December.",
        })
        self.assertNotIn("kind", advisory)
        self.assertEqual(advisory["decision"], "offer")
        _, blocked = self.app.handle("POST", "/api/v1/execute", {
            **advisory, "edited_values": {"followup-date": "2026-12-28"},
        })
        self.assertEqual(blocked["status"], "failed")
        self.assertIn("separately", blocked["receipt_text"])
        self.assertFalse(self.app.executor.runs)
        self.assertFalse(self.app.executor.records)

    def test_corrections_never_revive_a_quiet_or_cancelled_offer(self):
        for change in (
            {"visible_text": "We have already paid the invoice today."},
            {"waved_off_cases": ["INV-204"]}, {"user_typing": True, "idle_ms": 100}, None,
        ):
            with self.subTest(change=change):
                event = {
                    "session_id": str(change), "case_id": "INV-204", "surface": "browser",
                    "workflow_hint": "invoice-follow-up", "idle_ms": 900, "user_typing": False,
                    "reply_visible": True, "visible_text": "We will pay on 18 December.",
                }
                _, first = self.app.handle("POST", "/api/v1/notice", event)
                self.assertEqual(first["decision"], "offer")
                pid = first["proposal_id"]
                if change is not None:
                    event.update(change)
                    self.assertEqual(self.app.handle("POST", "/api/v1/notice", event)[1]["decision"], "stay_silent")
                else:
                    self.app.handle("POST", "/api/v1/cancel", {"proposal_id": pid})
                for fields in ({"in_reply_to": pid}, {}):
                    note = {**event, "user_note": "two days later", **fields}
                    _, rejected = self.app.handle("POST", "/api/v1/notice", note)
                    self.assertEqual(rejected["decision"], "stay_silent")
                    self.assertEqual(rejected["reason_silent"], "case_changed")
                    self.assertFalse(rejected.get("ghost_fields"))
                self.assertEqual(self.app.handle("POST", "/api/v1/execute", first)[1]["status"], "failed")
        self.assertFalse(self.app.executor.records)

    def test_changed_evidence_on_the_note_itself_invalidates_original_approval(self):
        event = {
            "session_id": "changed", "case_id": "INV-204", "surface": "browser",
            "workflow_hint": "invoice-follow-up", "idle_ms": 900, "user_typing": False,
            "reply_visible": True, "visible_text": "We will pay on 18 December.",
        }
        _, offer = self.app.handle("POST", "/api/v1/notice", event)
        _, rejected = self.app.handle("POST", "/api/v1/notice", {
            **event, "in_reply_to": offer["proposal_id"], "user_note": "two days later",
            "visible_text": "We have already paid the invoice today.",
        })
        self.assertEqual(rejected["decision"], "stay_silent")
        self.assertEqual(self.app.handle("POST", "/api/v1/execute", offer)[1]["status"], "failed")
        self.assertFalse(self.app.executor.records)

    def test_learning_requires_two_distinct_answers_and_can_be_undone(self):
        def post(body):
            return self.app.handle("POST", "/api/v1/outcome", body)

        def routine():
            status, cards = self.app.handle("GET", "/api/v1/routines")
            self.assertEqual(status, 200)
            return next(card for card in cards if card["id"] == "invoice-follow-up")

        before = routine()
        self.assertEqual(set(before), {"id", "title", "version", "status", "trust", "options_count"})
        self.assertGreater(before["options_count"], 0)
        for case in ("INV-301", "INV-302"):
            key = {"session_id": "training", "case_id": case}
            status, proposal = self.app.handle("POST", "/api/v1/notice", {
                **key, "surface": "browser", "workflow_hint": "invoice-follow-up", "idle_ms": 900,
                "user_typing": False, "reply_visible": True,
                "visible_text": "We'll settle this after our board meeting next week.",
            })
            self.assertEqual(status, 200)
            answer = {**key, "kind": "answered", "detail": "vague_timing", "proposal_id": proposal["proposal_id"]}
            self.assertEqual(post(answer), (200, {"ok": True}))
            self.assertEqual(post(answer), (200, {"ok": True}))
            if case == "INV-301":
                self.assertEqual(self.app.handle("GET", "/api/v1/learned"), (200, []))
        status, items = self.app.handle("GET", "/api/v1/learned")
        self.assertEqual(status, 200)
        item, = items
        self.assertEqual(set(item), {"id", "name", "routine_id", "learned_from", "status"})
        self.assertEqual(item["status"], "pending")
        self.assertEqual(item["learned_from"], "INV-301, INV-302")
        self.assertEqual(item["routine_id"], before["id"])
        confirm = {**key, "kind": "confirm_learning", "learned_id": item["id"]}
        self.assertEqual(post({**confirm, "detail": "never"})[0], 400)
        self.assertEqual(post({**confirm, "learned_id": "other"})[0], 409)
        self.assertEqual(routine()["version"], before["version"])
        self.assertEqual(post({**confirm, "detail": "Just today"}), (200, {"ok": True}))
        self.assertEqual(self.app.handle("GET", "/api/v1/learned")[1][0]["status"], "active")
        self.assertEqual(post({**confirm, "kind": "undo_learning"}), (200, {"ok": True}))
        self.assertEqual(self.app.handle("GET", "/api/v1/learned"), (200, []))
        self.assertEqual(routine(), before)

    def test_mac_watcher_notice_reaches_practice_desk_only_after_approval(self):
        event = build_notice_event(
            "mac", WindowState("TextEdit", "Packing scales P-104"), 2300, "P-104",
            visible_text="P-104 · Packing scales\n€310 requested from Copper Fern.\n"
                         "Budget €900 · Copper Fern: Inactive / Lunar Birch: Active",
        )
        self.assertEqual(event["workflow_hint"], "unknown")
        self.assertEqual(self.app.handle("POST", "/api/v1/notice", {**event, "user_note": "a" * 281})[0], 400)
        status, proposal = self.app.handle("POST", "/api/v1/notice", event)
        self.assertEqual(status, 200)
        self.assertEqual(proposal["workflow_id"], "purchase-routing")
        self.assertFalse(self.app.executor.runs)
        req = {key: proposal[key] for key in ("proposal_id", "workflow_id", "case_id", "action_type")}
        _, paused = self.app.handle("POST", "/api/v1/execute", req)
        self.assertEqual(paused["status"], "needs_user_input")
        _, done = self.app.handle("POST", "/api/v1/execute", {**req, "operator_answer": "Vendor review"})
        self.assertEqual(done["receipt_text"], "P-104 → Vendor review")
        self.assertTrue(done["mock_mode"])
        entries = self.app.recall.diary.entries("mac", "P-104")
        self.assertEqual([e["kind"] for e in entries][-3:], ["accepted", "answered", "finished"])
        self.assertEqual(entries[-1]["proposal_id"], req["proposal_id"])
        self.assertEqual(self.app.handle("POST", "/api/v1/notice", event)[1]["reason_silent"], "already_done")

    def test_playbooks_seeded_from_marble_upstream(self) -> None:
        status, data = self.app.handle("GET", "/api/v1/playbooks")
        self.assertEqual(status, 200)
        ids = {p["workflow_id"] for p in data["playbooks"]}
        self.assertIn("invoice-follow-up", ids)
        self.assertIn("purchase-routing", ids)

    def test_only_practice_invoices_use_the_date_on_the_desk(self) -> None:
        def followup(surface, case_id, reply):
            status, proposal = self.app.handle("POST", "/api/v1/notice", {
                "session_id": "clock", "surface": surface, "workflow_hint": "invoice-follow-up",
                "case_id": case_id, "visible_text": reply, "reply_visible": True,
                "idle_ms": 900, "user_typing": False,
            })
            self.assertEqual(status, 200)
            return proposal["ghost_fields"][0]["value"]

        with patch.object(self.app.recall, "_today", return_value=date(2027, 1, 4)):
            friday = "We will pay this Friday."
            self.assertEqual(followup("browser", "INV-204", friday), "2026-12-14")
            self.assertEqual(followup("browser", "INV-118", "We will pay today."), "2026-12-08")
            self.assertEqual(followup("desktop", "INV-204", friday), "2027-01-11")
            self.assertEqual(followup("browser", "INV-999", friday), "2027-01-11")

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
