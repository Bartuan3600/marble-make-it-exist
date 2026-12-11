"""Tests for approval boundaries, actual desk verification and loopback transport."""

import os
import subprocess
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, call, patch

from app.check_report import demonstrated_steps, load_plan
from app.start_local import load_config
from backend.api.server import PipApp, create_server
from backend.executor.cua_adapter import BlankDesktop, CuaDesktop
from backend.executor.desk import (
    PURCHASE_TRACES,
    ScreenTrace,
    act_on_screen,
    purchase_checks,
    run_desk,
    shared_sequence,
)
from backend.executor.invoice import DESK_URL, READY, SAVE, InvoiceDesk


class StandbyTests(unittest.TestCase):
    def test_blank_is_claimed_once_and_removed_by_its_only_consumer(self):
        started = threading.Event()

        def boot(desktop, report):
            desktop.box = "only-this-box"
            started.set()

        standby = BlankDesktop()
        with (
            patch.object(CuaDesktop, "prepare", boot),
            patch("backend.executor.cua_adapter.docker") as docker,
        ):
            try:
                standby.start()
                standby.start()
                self.assertTrue(started.wait(2))
                with CuaDesktop(agent=True) as used:
                    self.assertTrue(standby.take(used, lambda _: None))
                    self.assertEqual(used.box, "only-this-box")
                    self.assertTrue(used.waiting)
                    self.assertTrue(used.agent)
                    self.assertFalse(standby.take(CuaDesktop(), lambda _: None))
                    docker.assert_not_called()
                docker.assert_called_once_with("rm", "-f", "only-this-box", timeout=60)
            finally:
                standby.close()

    def test_idle_expiry_and_shutdown_clean_up_without_case_data(self):
        def boot(desktop, report):
            desktop.box = "empty"

        for ttl in (0, 120):
            with (
                patch.object(CuaDesktop, "prepare", boot),
                patch("backend.executor.cua_adapter.docker") as docker,
            ):
                standby = BlankDesktop(ttl)
                try:
                    standby.start()
                    with standby.changed:
                        self.assertTrue(
                            standby.changed.wait_for(
                                lambda pool=standby, timeout=ttl: (
                                    pool.blank is not None if timeout else pool.worker is None
                                ),
                                2,
                            )
                        )
                finally:
                    standby.close()
                docker.assert_called_once_with("rm", "-f", "empty", timeout=60)
                self.assertIsNone(standby.blank)

    def test_failed_background_preparation_is_recoverable(self):
        standby = BlankDesktop()
        with (
            patch.object(CuaDesktop, "prepare", side_effect=RuntimeError("unavailable")),
            self.assertWarnsRegex(UserWarning, "standby unavailable"),
        ):
            standby.start()
            self.assertFalse(standby.take(CuaDesktop(), lambda _: None))
            standby.close()

    def test_standby_losing_focus_never_reloads_another_page(self):
        desk = CuaDesktop()
        desk.box, desk.waiting = "test", True
        with (
            patch.object(desk, "_write"),
            patch.object(desk, "guest", return_value=b"Unrelated") as guest,
        ):
            with self.assertRaisesRegex(RuntimeError, "lost focus"):
                desk.open("test")
            self.assertEqual(guest.call_count, 1)


class TraceTests(unittest.TestCase):
    def test_matched_controls_use_new_value_and_a_moved_control_resumes_screen_targeting(self):
        desktop = Mock(agent=True)
        desktop.locate.return_value = (24, 15)
        changed = Mock()
        trace = ScreenTrace((("date", (10, 10, 30, 20)), ("saveDate", (20, 10, 40, 20))), changed)
        field = {"controls": {"date": [10, 10, 30, 20]}}
        moved = {"controls": {"saveDate": [21, 10, 41, 20]}}
        desktop.title.side_effect = [
            'Pip {"controls":{"date":[10,10,30,20]}}',
            'Pip {"controls":{"saveDate":[21,10,41,20]}}',
        ]
        act_on_screen(desktop, field, "date", "Date", Mock(), Mock(), "2026-12-16", trace)
        desktop.fill.assert_called_once_with("date", "2026-12-16", 10, 15)
        desktop.locate.assert_not_called()
        desktop.screenshot.assert_not_called()
        act_on_screen(desktop, moved, "saveDate", "Save", Mock(), Mock(), trace=trace)
        changed.assert_called_once_with()
        desktop.locate.assert_called_once()
        desktop.click.assert_called_once_with(24, 15)
        self.assertNotIn("2026-12-16", str(trace.visited))

    def test_public_report_requires_agreement_between_clicks_and_procedure(self):
        order, support = load_plan()
        self.assertEqual(support, 4)
        sop = '"Reports", "Bestsellers", "Period", "Year", "From", "To", "Show Report"'
        elements = [
            {"text": "REPORTS"},
            {"text": "Bestsellers"},
            {"xpath": "sales_report_period_type"},
            {"xpath": "sales_report_period_type"},
            {"xpath": "sales_report_from"},
            {"xpath": "sales_report_to"},
            {"text": "Show Report"},
        ]
        events = [
            {
                "type": "action",
                "data": {"type": "mouseup", "element_attributes": {"element": el}},
            }
            for el in elements
        ]
        self.assertEqual(tuple(demonstrated_steps(sop, events)), order)
        self.assertEqual(demonstrated_steps(sop, events[:-1]), [])
        self.assertEqual(demonstrated_steps(sop.replace("Year", "Month"), events), [])

    def test_plan_needs_repeated_agreement_on_every_allowed_step(self):
        self.assertEqual(shared_sequence(["ba", "ab", "ba"], "ab"), (("b", "a"), 2))
        for paths in (
            [],
            ["ab"],
            ["ab", "ba"],
            ["aa", "aa"],
            ["abc", "abc"],
            ["a", "a"],
        ):
            with self.assertRaises(RuntimeError):
                shared_sequence(paths, "ab")

    def test_excludes_current_purchase_and_works_without_a_recorded_answer(self):
        self.assertNotIn("P-105", PURCHASE_TRACES)
        self.assertEqual(purchase_checks("P-105"), (("budget", "vendor"), 4))
        self.assertEqual(purchase_checks("P-104"), (("budget", "vendor"), 3))


class ExecutorTests(unittest.TestCase):
    def test_timed_out_docker_launch_removes_only_its_named_desktop(self):
        with patch("backend.executor.cua_adapter.docker") as docker:
            docker.side_effect = [subprocess.TimeoutExpired("docker", 120), b""]
            with self.assertRaisesRegex(RuntimeError, "Docker did not finish"), CuaDesktop() as desktop:
                desktop.open("<html></html>")
            start, cleanup = docker.call_args_list
            name = start.args[start.args.index("--name") + 1]
            self.assertRegex(name, r"^pip-desk-[a-f0-9]{32}$")
            self.assertEqual(cleanup.args, ("rm", "-f", name))

    def setUp(self):
        env = patch.dict(
            os.environ,
            {
                "MOCK_MODE": "true",
                "PIP_DB_PATH": ":memory:",
                "PIP_DIARY_PATH": ":memory:",
                "PIP_LEARNED_PATH": ":memory:",
                "LANGFUSE_PUBLIC_KEY": "test",
                "LANGFUSE_SECRET_KEY": "test",
            },
        )
        env.start()
        self.addCleanup(env.stop)
        self.app = PipApp()
        self.runner = self.app.executor

    def post(self, endpoint, **data):
        status, result = self.app.handle("POST", "/api/v1/" + endpoint, data)
        self.assertEqual(status, 200)
        return result

    def capture_outcomes(self):
        hook = patch.object(self.app.recall, "record_outcome", create=True)
        self.addCleanup(hook.stop)
        return hook.start()

    def notice(self, case="INV-204", session=None):
        invoice = case.startswith("INV")
        text = {
            "INV-204": "We will pay this Friday, 11 December 2026.",
            "INV-118": "We expect to pay soon.",
        }.get(case, "")
        return self.post(
            "notice",
            session_id=session or self.id(),
            case_id=case,
            surface="browser",
            idle_ms=600,
            workflow_hint="invoice-follow-up" if invoice else "purchase-routing",
            user_typing=False,
            visible_text=text,
            reply_visible=invoice,
            facts_visible=not invoice,
        )

    def request(self, case="INV-204", session=None):
        proposal = self.notice(case, session)
        return {key: proposal[key] for key in ("proposal_id", "case_id", "workflow_id", "action_type")}

    def test_offline_never_probes_docker_or_sends_telemetry(self):
        with patch("backend.executor.runner.probe_cua_runtime", side_effect=AssertionError):
            self.runner.prepare_live()
            self.assertIsNone(self.runner.standby)
            health = self.app.handle("GET", "/api/v1/health")[1]
            self.assertFalse(health["langfuse_enabled"])
            receipt = self.post("execute", **self.request(), executor_mode="cua")
        self.assertTrue(receipt["mock_mode"])
        self.assertEqual(receipt["executor_mode"], "mock")
        self.assertEqual({s["trace_id"] for s in self.app.telemetry.local_spans}, {receipt["trace_id"]})

    def test_browser_health_does_not_wait_for_docker(self):
        self.runner.mode = "browser"
        with patch("backend.executor.runner.probe_cua_runtime", side_effect=AssertionError):
            status, health = self.app.handle("GET", "/api/v1/health")
        self.assertEqual(status, 200)
        self.assertEqual(health["capabilities"]["executor_mode"], "browser")
        self.assertFalse(health["capabilities"]["cua"]["cua_ready"])

    def test_no_forged_stale_or_repeated_approval(self):
        req = self.request()
        for change in (
            {"case_id": "INV-118"},
            {"proposal_id": "made-up"},
            {"action_type": "draft_reminder"},
            {"active_case_id": "INV-118"},
        ):
            self.assertEqual(self.post("execute", **(req | change))["status"], "failed")
        self.assertEqual(self.post("execute", **req)["status"], "failed")
        first = self.request()
        second = self.request("INV-118")
        self.assertEqual(self.post("execute", **first)["status"], "failed")
        self.assertEqual(self.post("execute", **second)["status"], "awaiting_send_confirmation")
        self.assertEqual(self.post("execute", **second)["status"], "failed")

    def test_concurrent_tabs_share_recall_but_keep_their_own_ids_and_records(self):
        evaluate = self.app.recall.evaluate_notice
        evaluated = threading.Barrier(2, timeout=5)

        def overlap(*args, **kwargs):
            proposal = evaluate(*args, **kwargs)
            evaluated.wait()  # Both traces exist before either offer is registered.
            return proposal

        with (
            patch.object(self.app.recall, "evaluate_notice", side_effect=overlap) as shared,
            ThreadPoolExecutor(2) as pool,
        ):
            requests = list(pool.map(lambda tab: self.request(session=tab), ("left", "right")))
        self.assertEqual(shared.call_count, 2)
        spans = {s["input"]["session_id"]: s for s in self.app.telemetry.local_spans}
        self.assertNotEqual(spans["left"]["trace_id"], spans["right"]["trace_id"])
        for tab, req, day in zip(("left", "right"), requests, ("2026-12-15", "2026-12-16")):
            self.assertEqual(req["proposal_id"], spans[tab]["output"]["proposal_id"])
            receipt = self.post("execute", **req, edited_values={"followup-date": day})
            self.assertEqual(receipt["trace_id"], spans[tab]["trace_id"])
            self.assertEqual(self.runner.records[tab, "INV-204"]["date"], day)

    def test_late_notice_cannot_replace_the_newer_offer_in_its_session(self):
        evaluate = self.app.recall.evaluate_notice
        waiting, release = threading.Event(), threading.Event()

        def delayed(event, **kwargs):
            proposal = evaluate(event, **kwargs)
            if event["case_id"] == "INV-118":
                waiting.set()
                self.assertTrue(release.wait(5))
            return proposal

        with (
            patch.object(self.app.recall, "evaluate_notice", side_effect=delayed),
            ThreadPoolExecutor(1) as pool,
        ):
            late = pool.submit(self.notice, "INV-118")
            try:
                self.assertTrue(waiting.wait(5))
                current = self.request()
            finally:
                release.set()
            self.assertEqual(late.result()["decision"], "stay_silent")
        self.assertEqual(list(self.runner.offers), [current["proposal_id"]])
        self.assertEqual(self.post("execute", **current)["status"], "done")

    def test_slow_evaluation_cannot_replace_the_same_cases_newer_diary_entry(self):
        recall = self.app.recall
        decide = recall._decide
        waiting, release = threading.Event(), threading.Event()

        def delayed(event, today, meta):
            proposal = decide(event, today, meta)
            if event["visible_text"] == "We will pay this Friday.":
                waiting.set()
                self.assertTrue(release.wait(5))
            return proposal

        event = {
            "session_id": self.id(), "case_id": "INV-204", "surface": "browser",
            "workflow_hint": "invoice-follow-up", "idle_ms": 900, "user_typing": False, "reply_visible": True,
        }
        with patch.object(recall, "_decide", side_effect=delayed), ThreadPoolExecutor(1) as pool:
            late = pool.submit(self.post, "notice", **event, visible_text="We will pay this Friday.")
            try:
                self.assertTrue(waiting.wait(5))
                current = self.post("notice", **event, visible_text="We will pay on 18 December.")
            finally:
                release.set()
            self.assertEqual(late.result()["decision"], "stay_silent")
        self.assertEqual(recall.diary.recent_offer(self.id(), "INV-204")["proposal_id"], current["proposal_id"])
        self.assertEqual(recall.popups_last_hour(self.id()), 1)
        revised = self.post("notice", **event, user_note="two days later", in_reply_to=current["proposal_id"])
        self.assertEqual(revised["ghost_fields"][0]["value"], "2026-12-23")

    def test_reused_recall_id_never_redirects_an_approval(self):
        first = self.request()
        with patch.object(self.app.recall, "evaluate_notice", return_value={**first, "decision": "offer"}):
            self.assertEqual(self.notice(session="other")["decision"], "stay_silent")
            self.assertEqual(self.post("execute", **first)["status"], "done")
            self.assertEqual(self.notice()["decision"], "stay_silent")
        self.assertEqual(self.post("execute", **first)["status"], "failed")
        self.assertNotIn(("other", "INV-204"), self.runner.records)

    def test_offer_without_a_recall_id_cannot_be_approved(self):
        with patch.object(self.app.recall, "evaluate_notice", return_value={"decision": "offer"}):
            self.assertEqual(self.notice()["decision"], "stay_silent")
        self.assertFalse(self.runner.offers)

    def test_diary_failure_keeps_the_receipt_and_does_not_repeat_the_write(self):
        outcomes = self.capture_outcomes()
        outcomes.side_effect = OSError("private storage path")
        req = self.request()
        receipt = self.post("execute", **req)
        self.assertEqual(receipt["status"], "done")
        self.assertEqual(self.post("execute", **req)["status"], "failed")
        errors = [s for s in self.app.telemetry.local_spans if s["name"] == "recall_outcome"]
        self.assertEqual([s["metadata"]["error"] for s in errors], ["OSError", "OSError"])
        self.assertNotIn("private storage path", str(errors))
        self.assertEqual(self.post("undo", undo_token=receipt["undo_token"])["status"], "undone")

    def test_client_feedback_cannot_forge_completion_or_cancel_a_different_offer(self):
        first = self.request()
        current = self.request()
        event = {"session_id": self.id(), "case_id": current["case_id"], "kind": "waved_off"}
        outcomes = self.capture_outcomes()
        for invalid in (
            {"kind": "finished"}, {"kind": "unknown"}, {"kind": "confirm_learning"}, {"detail": []},
            {"proposal_id": ""}, {"screenshot_b64": "abc"},
        ):
            self.assertEqual(self.app.handle("POST", "/api/v1/outcome", {**event, **invalid}), (400, {"ok": False}))
        for stale in (
            {"proposal_id": first["proposal_id"]}, {"case_id": "INV-118"}, {"session_id": "different-tab"},
        ):
            self.assertEqual(self.app.handle("POST", "/api/v1/outcome", {**event, **stale}), (409, {"ok": False}))
        outcomes.assert_not_called()
        self.assertEqual(self.post("outcome", **event), {"ok": True})
        outcomes.assert_called_once_with(self.id(), current["case_id"], "waved_off", None, current["proposal_id"])
        self.assertEqual(self.post("execute", **current)["status"], "failed")

    def test_ui_and_executor_record_each_action_once(self):
        req = self.request()
        event = {"session_id": self.id(), "case_id": req["case_id"], "proposal_id": req["proposal_id"]}
        self.post("outcome", **event, kind="accepted")
        self.post("outcome", **event, kind="edited", detail="private note")
        self.assertFalse(self.runner.records)
        done = self.post("execute", **req, edited_values={"followup-date": "2026-12-15"})
        self.post("outcome", **event, kind="accepted")
        self.post("outcome", **event, kind="edited")
        self.assertEqual(self.post("undo", undo_token=done["undo_token"])["status"], "undone")
        self.post("outcome", **event, kind="undone")
        entries = self.app.recall.diary.entries(self.id())
        self.assertNotIn("private note", str(entries))
        self.assertEqual([e["kind"] for e in entries if e["kind"] != "noticed"],
                         ["offered", "accepted", "edited", "finished", "undone"])
        self.assertEqual(entries[-2]["detail"]["run_ms"], done["elapsed_ms"])
        self.assertNotIn("run_ms", entries[-1].get("detail") or {})
        self.assertEqual(self.runner.get_progress(req["proposal_id"])["status"], "undone")

    def test_refused_feedback_is_neither_acknowledged_nor_cached(self):
        req = self.request()
        pid = req["proposal_id"]
        event = {"session_id": self.id(), "case_id": req["case_id"], "proposal_id": pid, "kind": "accepted"}
        with patch.object(self.app.recall, "record_outcome", return_value={"recorded": False}):
            self.assertEqual(self.app.handle("POST", "/api/v1/outcome", event), (409, {"ok": False}))
            done = self.post("execute", **req)
            self.assertEqual(done["status"], "done")
            self.assertEqual(self.app.handle("POST", "/api/v1/outcome", event), (409, {"ok": False}))
        spans = [s for s in self.app.telemetry.local_spans if s["name"] == "recall_outcome"]
        self.assertEqual([s["metadata"]["recorded"] for s in spans], [False, False])
        self.assertEqual(self.post("undo", undo_token=done["undo_token"])["status"], "undone")

    def test_date_only_accepts_valid_iso_and_restores_real_prior_state(self):
        # Isolate the undo stack from Recall's suppression of repeat offers.
        outcomes = self.capture_outcomes()
        req = self.request()
        for value in ("", "2026-02-31", "20261214", 1):
            result = self.post("execute", **req, edited_values={"followup-date": value})
            self.assertEqual(result["status"], "failed")
        first = self.post("execute", **req, edited_values={"followup-date": "2026-12-16"})
        next_req = self.request()
        second = self.post("execute", **next_req, edited_values={"followup-date": "2026-12-14"})
        self.assertEqual(second["record"]["date"], "2026-12-14")
        self.assertEqual(self.post("undo", undo_token=first["undo_token"])["status"], "failed")
        restored = self.post("undo", undo_token=second["undo_token"])
        self.assertEqual(restored["record"], first["record"])
        self.assertEqual(self.post("undo", undo_token=second["undo_token"])["status"], "failed")
        self.assertEqual(self.post("undo", undo_token=first["undo_token"])["record"]["result"], "Open")
        key = self.id(), "INV-204"
        pid, next_pid = req["proposal_id"], next_req["proposal_id"]
        self.assertEqual(outcomes.call_args_list, [
            call(*key, "accepted", None, pid),
            call(*key, "edited", "followup-date=2026-12-16", pid),
            call(*key, "finished", first["receipt_text"], pid, run_ms=first["elapsed_ms"]),
            call(*key, "accepted", None, next_pid),
            call(*key, "finished", second["receipt_text"], next_pid, run_ms=second["elapsed_ms"]),
            call(*key, "undone", None, next_pid),
            call(*key, "undone", None, pid),
        ])

    def test_draft_confirmation_is_strict_once_and_local(self):
        outcomes = self.capture_outcomes()
        req = self.request("INV-118")
        rec = self.post("execute", **req, edited_values={"reminder-draft": "My draft"})
        self.assertEqual(rec["record"]["body"], "My draft")
        for value in ("false", "true", 1, None):
            self.assertEqual(
                self.post("confirm-send", run_id=rec["run_id"], confirmed=value)["status"], "failed"
            )
        self.assertFalse(self.runner.outbox)
        key, pid = (self.id(), "INV-118"), req["proposal_id"]
        self.assertEqual(outcomes.call_args_list, [
            call(*key, "accepted", None, pid),
            call(*key, "edited", "reminder-draft", pid),
        ])

        def confirm(_):
            return self.post("confirm-send", run_id=rec["run_id"], confirmed=True, edited_body="Final")

        with ThreadPoolExecutor(2) as pool:
            self.assertCountEqual([r["status"] for r in pool.map(confirm, range(2))], ["done", "failed"])
        self.assertEqual(self.runner.outbox, {rec["run_id"]: {"case_id": "INV-118", "body": "Final"}})
        self.assertEqual(self.post("undo", undo_token=rec["undo_token"])["status"], "failed")
        self.assertEqual(outcomes.call_args_list[2:], [
            call(*key, "edited", "reminder-draft", pid),
            call(*key, "finished", "Reminder sent (simulation)", pid, run_ms=rec["elapsed_ms"]),
        ])

    def test_no_confirmation_after_keep_undo_switch_or_cancel(self):
        for action in ("keep", "undo", "switch", "cancel"):
            req = self.request("INV-118", session=action)
            rec = self.post("execute", **req)
            if action == "keep":
                self.post("confirm-send", run_id=rec["run_id"], confirmed=False)
            elif action == "undo":
                self.post("undo", undo_token=rec["undo_token"])
            elif action == "switch":
                self.request(session=action)
            else:
                self.post("cancel", proposal_id=req["proposal_id"])
            self.assertEqual(
                self.post("confirm-send", run_id=rec["run_id"], confirmed=True)["status"], "failed"
            )
        self.assertFalse(self.runner.outbox)

    def test_blank_draft_keeps_the_saved_version_pending_for_correction_or_undo(self):
        for value in ("", "   "):
            with self.subTest(value=value):
                req = self.request("INV-118", session="draft-" + value)
                pending = self.post("execute", **req, edited_values={"reminder-draft": "Saved text"})
                run_id, token = pending["run_id"], pending["undo_token"]
                for confirmed in (False, True):
                    rejected = self.post("confirm-send", run_id=run_id, confirmed=confirmed, edited_body=value)
                    self.assertEqual(rejected["status"], "failed")
                    saved = self.runner.get_run(run_id)
                    self.assertEqual(saved["status"], "awaiting_send_confirmation")
                    self.assertEqual(saved["undo_token"], token)
                    self.assertEqual(saved["record"]["body"], "Saved text")
                    self.assertFalse(self.runner.outbox)
                if value:
                    kept = self.post("confirm-send", run_id=run_id, confirmed=False, edited_body="Fixed")
                    self.assertEqual(kept["status"], "done")
                    self.assertEqual(kept["record"]["body"], "Fixed")
                    self.assertEqual(self.post("confirm-send", run_id=run_id, confirmed=False)["status"], "failed")
                self.assertEqual(self.post("undo", undo_token=token)["status"], "undone")
                self.assertFalse(self.runner.outbox)

    def test_purchase_pause_resumes_once_and_only_for_approved_queue(self):
        outcomes = self.capture_outcomes()
        req = self.request("P-104")
        self.assertEqual(self.post("execute", **req, operator_answer="Purchasing")["status"], "failed")
        with patch("backend.executor.runner.time") as clock:
            clock.monotonic.side_effect = [10, 11.25, 50, 52]
            paused = self.post("execute", **req)
            self.assertEqual(paused["status"], "needs_user_input")
            waiting = self.runner.get_progress(req["proposal_id"])
            self.assertEqual(waiting["status"], paused["status"])
            self.assertEqual(waiting["index"], waiting["total"])
            self.assertEqual(waiting["label"], "Choose a queue")
            self.assertEqual(self.post("execute", **req, operator_answer="Maybe")["status"], "failed")
            outcomes.assert_not_called()
            done = self.post("execute", **req, operator_answer="Budget review")
        self.assertEqual(paused["elapsed_ms"], 1250)
        self.assertEqual(done["elapsed_ms"], 3250)  # Excludes time spent waiting for the user.
        self.assertEqual(done["driver"], "Offline replay")
        self.assertEqual(done["run_id"], paused["run_id"])
        final = self.runner.get_progress(req["proposal_id"], waiting["revision"])
        self.assertEqual(final["status"], "done")
        self.assertEqual(final["run_id"], waiting["run_id"])
        self.assertEqual(final["elapsed_ms"], done["elapsed_ms"])
        self.assertEqual((final["index"], final["total"]), (len(done["steps"]),) * 2)
        self.assertGreater(final["total"], waiting["total"])
        self.assertEqual(done["receipt_text"], "P-104 → Budget review")
        self.assertEqual(self.post("execute", **req, operator_answer="Vendor review")["status"], "failed")
        key, pid = (self.id(), "P-104"), req["proposal_id"]
        self.assertEqual(outcomes.call_args_list, [
            call(*key, "accepted", None, pid),
            call(*key, "answered", "Budget review", pid),
            call(*key, "finished", done["receipt_text"], pid, run_ms=done["elapsed_ms"]),
        ])

    def test_all_purchase_examples(self):
        for case, queue in [
            ("P-101", "Purchasing"),
            ("P-102", "Vendor review"),
            ("P-103", "Budget review"),
            ("P-104", "Vendor review"),
        ]:
            req = self.request(case)
            result = self.post("execute", **req)
            if case != "P-101":
                self.assertIn(queue, result["mid_run_question"])
                result = self.post("execute", **req, operator_answer=queue)
            self.assertEqual(result["receipt_text"], f"{case} → {queue}")

    def test_unseen_request_pauses_with_both_exceptions_before_operator_choice(self):
        proposal = self.post(
            "notice",
            session_id="unseen",
            case_id="P-105",
            surface="browser",
            workflow_hint="purchase-routing",
            facts_visible=True,
            idle_ms=700,
            user_typing=False,
            visible_text="€760 requested from River Pine. Budget €600 | River Pine: Inactive / North Maple: Active",
        )
        req = {key: proposal[key] for key in ("proposal_id", "case_id", "workflow_id", "action_type")}
        pause = self.post("execute", **req)
        self.assertEqual(pause["status"], "needs_user_input")
        self.assertIn("€160", pause["mid_run_question"])
        self.assertIn("River Pine is inactive", pause["mid_run_question"])
        self.assertEqual(
            self.post("execute", **req, operator_answer="Budget review")["receipt_text"],
            "P-105 → Budget review",
        )

    def test_progress_drops_previous_phase_and_wakes_on_cancel(self):
        req = self.request("P-104")
        pid = req["proposal_id"]
        self.post("execute", **req)
        previous = self.runner.get_progress(pid)
        self.assertEqual(self.runner.get_progress(pid, previous["revision"]), {})
        original = self.runner._select_mode

        def select(mode):
            self.assertFalse(self.runner.get_progress(pid))
            return original(mode)

        with patch.object(self.runner, "_select_mode", side_effect=select):
            self.post("execute", **req, operator_answer="Budget review")
        self.assertNotEqual(previous["revision"], self.runner.get_progress(pid)["revision"])
        req = self.request("INV-118")
        pid = req["proposal_id"]
        self.runner.offers[pid]["busy"] = True
        self.runner.progress[pid] = previous
        with ThreadPoolExecutor(max_workers=1) as pool:
            pending = pool.submit(self.runner.get_progress, pid, previous["revision"])
            self.post("cancel", proposal_id=pid)
            self.assertEqual(pending.result(timeout=1), {})

    def test_prepared_invoice_reads_only_until_approval_and_never_retries_an_uncertain_save(self):
        self.runner.mode = "browser"
        self.runner.invoice = InvoiceDesk()
        self.addCleanup(self.runner.close)
        page = Mock(url=DESK_URL)
        page.evaluate.side_effect = [True, True, TimeoutError("uncertain write"), True]
        with (
            patch("backend.executor.invoice.BrowserDesktop") as chrome,
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk") as screen,
        ):
            chrome.return_value.__enter__.return_value.new_page.return_value = page
            req = self.request()
            self.assertTrue(self.runner.invoice.ready())
            self.assertEqual([c.args[0] for c in page.evaluate.call_args_list], [READY])
            self.assertFalse(self.runner.records)
            self.assertEqual(self.post("execute", **{**req, "case_id": "INV-118"})["status"], "failed")
            self.assertEqual(page.evaluate.call_count, 1)
            failed = self.post("execute", **req)
            self.assertEqual(failed["execution_path"], "browser_dom")
            self.assertEqual(failed["status"], "failed")
            self.assertEqual(failed["steps"][-1]["label"], "Save follow-up")
            self.assertEqual(self.post("execute", **req)["status"], "failed")
            self.assertEqual(sum(c.args[0] == SAVE for c in page.evaluate.call_args_list), 1)
            screen.assert_not_called()
            self.assertFalse(self.runner.records)

    def test_missing_direct_target_falls_back_before_any_write(self):
        self.runner.mode = "browser"
        self.runner.invoice = Mock()
        self.runner.invoice.ready.return_value = False
        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", return_value="Reminder drafted") as screen,
        ):
            req = self.request("INV-118")
            self.runner.invoice.prepare.assert_called_once_with()
            result = self.post("execute", **req)
            self.assertEqual(result["execution_path"], "browser_screen")
            self.assertEqual(result["status"], "awaiting_send_confirmation")
            self.runner.invoice.save.assert_not_called()
            screen.assert_called_once()
            self.assertFalse(self.runner.outbox)

    def test_unverified_save_never_teaches_a_replay(self):
        self.runner.mode = "browser"
        self.runner.replay_enabled = True
        req = self.request()

        def partial(*args, trace):
            trace.matches("saveDate", (0, 0, 5, 5))
            raise RuntimeError("Receipt missing")

        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", side_effect=partial),
        ):
            self.assertEqual(self.post("execute", **req)["status"], "failed")
        self.assertFalse(self.runner.verified_steps)
        self.assertFalse(self.runner.records)

    def test_mac_app_switch_leaves_progress_on_the_approved_background_run(self):
        self.runner.mode = "browser"
        event = {
            "session_id": self.id(), "case_id": "INV-118", "surface": "desktop",
            "workflow_hint": "unknown", "idle_ms": 850, "user_typing": False,
            "visible_text": "We are looking into this and expect to pay soon.",
        }
        proposal = self.post("notice", **event)
        pid = proposal["proposal_id"]

        def working(desktop, case_id, action, value, queue, progress, check):
            progress("Prepare reminder")
            other = self.post("notice", **{**event, "app": "Numbers", "case_id": "O-1042"})
            self.assertEqual(other["reason_silent"], "run_in_progress")
            self.assertEqual(self.runner.get_progress(pid)["status"], "running")
            check()
            return "Reminder drafted"

        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", side_effect=working),
        ):
            result = self.post("execute", **proposal)
        self.assertEqual(result["status"], "awaiting_send_confirmation")
        self.assertEqual(self.runner.get_progress(pid)["status"], result["status"])
        self.post("confirm-send", run_id=result["run_id"], confirmed=False)
        self.assertEqual(self.runner.get_progress(pid)["status"], "done")
        self.assertFalse(self.runner.outbox)

    def test_unavailable_falls_back_but_failed_execution_is_never_success(self):
        self.runner.mode = "cua"
        with patch("backend.executor.runner.probe_cua_runtime", return_value={"cua_ready": False}):
            fallback = self.post("execute", **self.request(session="fallback"))
            self.assertTrue(fallback["mock_mode"])
            self.assertIn("unavailable", fallback["driver"])
        caps = {"cua_ready": True, "live_llm_cua_ready": False}
        with (
            patch("backend.executor.runner.probe_cua_runtime", return_value=caps),
            patch("backend.executor.runner.run_desk", side_effect=RuntimeError("Missing receipt")),
        ):
            failed = self.post("execute", **self.request())
        self.assertEqual(failed["status"], "failed")
        self.assertFalse(failed["mock_mode"])
        self.assertIsNone(failed["undo_token"])

    def test_cancellation_prevents_late_write(self):
        outcomes = self.capture_outcomes()
        self.runner.mode = "browser"
        req = self.request()

        def cancel_before_save(desktop, case_id, action, value, queue, progress, check):
            self.post("cancel", proposal_id=req["proposal_id"])
            check()
            self.fail("A cancelled operation reached Save")

        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", side_effect=cancel_before_save),
            patch("backend.executor.runner.time") as clock,
        ):
            clock.monotonic.side_effect = [10, 12.5]
            stopped = self.post("execute", **req)
        self.assertEqual(stopped["status"], "failed")
        self.assertEqual(stopped["elapsed_ms"], 2500)
        self.assertEqual(stopped["steps"][-1]["status"], "failed")
        self.assertEqual(stopped["trace_id"], self.app.telemetry.local_spans[0]["trace_id"])
        self.assertEqual(self.app.handle("GET", "/api/v1/runs/" + stopped["run_id"]), (200, stopped))
        self.assertEqual(self.app.handle("GET", "/api/v1/progress/" + req["proposal_id"]), (200, {}))
        outcomes.assert_not_called()
        self.assertFalse(self.runner.records)

    def test_case_switch_after_last_check_cannot_publish_a_confirmation(self):
        self.runner.mode = "browser"
        draft = self.request("INV-118")

        def late_draft(*args):
            self.request("INV-204")
            return "Reminder drafted"

        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", side_effect=late_draft),
        ):
            stopped = self.post("execute", **draft)
        self.assertEqual(stopped["status"], "failed")
        self.assertIsNone(stopped["confirm_send_prompt"])
        self.assertIsNone(stopped["undo_token"])
        self.assertFalse(self.runner.records)
        self.assertFalse(self.runner.outbox)

    def test_progress_during_run_and_unverified_result_report_the_same_step(self):
        outcomes = self.capture_outcomes()
        req = self.request()
        self.runner.mode = "browser"
        ready, release = threading.Event(), threading.Event()

        def unverified(desktop, case_id, action, value, queue, progress, check):
            progress("Save follow-up", b"synthetic")
            ready.set()
            if not release.wait(5):
                raise TimeoutError
            raise RuntimeError("Could not verify the saved result.")

        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", side_effect=unverified),
            patch("backend.executor.runner.time") as clock,
            ThreadPoolExecutor(1) as pool,
        ):
            clock.monotonic.side_effect = [20, 22.25, 52.75]
            pending = pool.submit(self.post, "execute", **req)
            try:
                self.assertTrue(ready.wait(5))
                code, frame = self.app.handle("GET", "/api/v1/progress/" + req["proposal_id"])
                self.assertEqual(code, 200)
                self.assertEqual((frame["index"], frame["label"]), (2, "Save follow-up"))
                self.assertEqual(frame["status"], "running")
                self.assertEqual(frame["case_id"], req["case_id"])
                self.assertEqual(frame["elapsed_ms"], 2250)
                self.assertGreater(frame["total"], frame["index"])
                self.assertIn("replay", frame["driver"])
                self.assertEqual(self.app.handle("GET", "/api/v1/progress/unknown"), (200, {}))
            finally:
                release.set()
            failed = pending.result()
        self.assertEqual(failed["status"], "failed")
        self.assertEqual(failed["elapsed_ms"], 32750)
        stopped = self.runner.get_progress(req["proposal_id"], frame["revision"])
        self.assertEqual(stopped["run_id"], frame["run_id"])
        self.assertEqual(stopped["status"], "failed")
        self.assertEqual(stopped["index"], frame["index"])
        self.assertEqual(stopped["total"], frame["total"])
        self.assertEqual(stopped["elapsed_ms"], failed["elapsed_ms"])
        self.assertEqual(stopped["image"], frame["image"])
        self.assertEqual(failed["steps"][-1], {"index": 2, "label": "Save follow-up", "status": "failed"})
        self.assertIn("Stopped at step 2", failed["receipt_text"])
        self.assertIn("Could not verify", failed["receipt_text"])
        self.assertIsNone(failed["undo_token"])
        outcomes.assert_not_called()
        self.assertFalse(self.runner.records)

    def test_executor_setup_error_returns_a_failed_receipt(self):
        self.runner.mode = "cua"
        req = self.request()
        with patch.object(self.runner, "_select_mode", side_effect=OSError("private setup details")):
            failed = self.post("execute", **req)
        self.assertEqual(failed["status"], "failed")
        self.assertEqual(failed["executor_mode"], "cua")
        self.assertIn("Stopped before execution", failed["receipt_text"])
        self.assertNotIn("private setup details", failed["receipt_text"])
        self.assertNotIn(req["proposal_id"], self.runner.offers)
        self.assertFalse(self.runner.records)

    def test_model_cannot_click_unapproved_controls(self):
        class WrongTarget:
            agent = True

            def open(self, html):
                pass

            def title(self):
                return 'Pip {"controls":{"account":[10,20,30,40]}}'

            def screenshot(self):
                return b"synthetic"

            def locate(self, frame, label):
                return 800, 700

            def click(self, x, y):
                raise AssertionError("Unexpected click")

        with self.assertRaisesRegex(RuntimeError, "outside the approved control"):
            run_desk(
                WrongTarget(),
                "INV-204",
                "schedule_followup",
                "2026-12-14",
                None,
                lambda *_: None,
                lambda: None,
            )

    def test_env_priority_and_no_expansion(self):
        with TemporaryDirectory() as tmp, patch.dict(os.environ, {"WEB_PORT": "4000"}, clear=True):
            root = Path(tmp)
            (root / ".env").write_text("API_PORT=7000\nWEB_PORT=2000\nOPENAI_API_KEY='test'\nBAD=x\n")
            (root / ".env.local").write_text("API_PORT=9000\nPORT_OFFSET=10\n")
            load_config(root)
            self.assertEqual(os.getenv("OPENAI_API_KEY"), "test")
            self.assertEqual(os.getenv("API_PORT"), "9000")
            self.assertEqual(os.getenv("WEB_PORT"), "4000")
            self.assertNotIn("BAD", os.environ)

    def test_loopback_server_blocks_private_files_and_foreign_origins(self):
        with create_server(port=0, web=True, app=self.app) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:

                def request(method, path, body=None, **headers):
                    client = HTTPConnection("127.0.0.1", server.server_port, timeout=5)
                    try:
                        client.request(method, path, body, headers)
                        response = client.getresponse()
                        response.read()
                        return response.status
                    finally:
                        client.close()

                for path in ("/.env", "/.git/config", "/app/../.env", "/app/start_local.py"):
                    self.assertEqual(request("GET", path), 404)
                self.assertEqual(request("GET", "/"), 200)
                self.assertEqual(request("GET", "/api/v1/health", Origin="https://example.com"), 403)
                self.assertEqual(request("GET", "/api/v1/health", Host="example.com"), 403)
                self.assertEqual(request("POST", "/api/v1/execute", "{}"), 415)
                headers = {"Content-Type": "application/json"}
                for body in ("[1]", "{", '{"proposal_id":[]}'):
                    self.assertEqual(request("POST", "/api/v1/execute", body, **headers), 400)
            finally:
                server.shutdown()
                thread.join()
