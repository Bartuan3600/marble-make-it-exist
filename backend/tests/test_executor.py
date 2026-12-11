"""Tests for approval boundaries, actual desk verification and loopback transport."""

import os
import subprocess
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from app.check_report import demonstrated_steps, load_plan
from app.start_local import load_config
from backend.api.server import PipApp, create_server
from backend.executor.cua_adapter import BlankDesktop, CuaDesktop
from backend.executor.desk import (
    PURCHASE_TRACES,
    purchase_checks,
    run_desk,
    shared_sequence,
)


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

    def request(self, case="INV-204", session="one"):
        invoice = case.startswith("INV")
        text = {
            "INV-204": "We will pay this Friday, 11 December 2026.",
            "INV-118": "We expect to pay soon.",
        }.get(case, "")
        proposal = self.post(
            "notice",
            session_id=session,
            case_id=case,
            surface="browser",
            idle_ms=600,
            workflow_hint="invoice-follow-up" if invoice else "purchase-routing",
            user_typing=False,
            visible_text=text,
            reply_visible=invoice,
            facts_visible=not invoice,
        )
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

    def test_date_only_accepts_valid_iso_and_restores_real_prior_state(self):
        req = self.request()
        for value in ("", "2026-02-31", "20261214", 1):
            result = self.post("execute", **req, edited_values={"followup-date": value})
            self.assertEqual(result["status"], "failed")
        first = self.post("execute", **req, edited_values={"followup-date": "2026-12-16"})
        second = self.post("execute", **self.request())
        self.assertEqual(second["record"]["date"], "2026-12-14")
        self.assertEqual(self.post("undo", undo_token=first["undo_token"])["status"], "failed")
        restored = self.post("undo", undo_token=second["undo_token"])
        self.assertEqual(restored["record"], first["record"])
        self.assertEqual(self.post("undo", undo_token=second["undo_token"])["status"], "failed")
        self.assertEqual(self.post("undo", undo_token=first["undo_token"])["record"]["result"], "Open")

    def test_draft_confirmation_is_strict_once_and_local(self):
        rec = self.post("execute", **self.request("INV-118"), edited_values={"reminder-draft": "My draft"})
        self.assertEqual(rec["record"]["body"], "My draft")
        for value in ("false", "true", 1, None):
            self.assertEqual(
                self.post("confirm-send", run_id=rec["run_id"], confirmed=value)["status"], "failed"
            )
        self.assertFalse(self.runner.outbox)

        def confirm(_):
            return self.post("confirm-send", run_id=rec["run_id"], confirmed=True, edited_body="Final")

        with ThreadPoolExecutor(2) as pool:
            self.assertCountEqual([r["status"] for r in pool.map(confirm, range(2))], ["done", "failed"])
        self.assertEqual(self.runner.outbox, {rec["run_id"]: {"case_id": "INV-118", "body": "Final"}})
        self.assertEqual(self.post("undo", undo_token=rec["undo_token"])["status"], "failed")

    def test_no_confirmation_after_keep_undo_switch_or_cancel(self):
        for action in ("keep", "undo", "switch", "cancel"):
            req = self.request("INV-118")
            rec = self.post("execute", **req)
            if action == "keep":
                self.post("confirm-send", run_id=rec["run_id"], confirmed=False)
            elif action == "undo":
                self.post("undo", undo_token=rec["undo_token"])
            elif action == "switch":
                self.request()
            else:
                self.post("cancel", proposal_id=req["proposal_id"])
            self.assertEqual(
                self.post("confirm-send", run_id=rec["run_id"], confirmed=True)["status"], "failed"
            )
        self.assertFalse(self.runner.outbox)

    def test_purchase_pause_resumes_once_and_only_for_approved_queue(self):
        req = self.request("P-104")
        self.assertEqual(self.post("execute", **req, operator_answer="Purchasing")["status"], "failed")
        paused = self.post("execute", **req)
        self.assertEqual(paused["status"], "needs_user_input")
        self.assertEqual(self.post("execute", **req, operator_answer="Maybe")["status"], "failed")
        done = self.post("execute", **req, operator_answer="Budget review")
        self.assertEqual(done["run_id"], paused["run_id"])
        self.assertEqual(done["receipt_text"], "P-104 → Budget review")
        self.assertEqual(self.post("execute", **req, operator_answer="Vendor review")["status"], "failed")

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

    def test_unavailable_falls_back_but_failed_execution_is_never_success(self):
        self.runner.mode = "cua"
        with patch("backend.executor.runner.probe_cua_runtime", return_value={"cua_ready": False}):
            fallback = self.post("execute", **self.request())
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
        self.runner.mode = "browser"
        req = self.request()

        def cancel_before_save(desktop, case_id, action, value, queue, progress, check):
            self.post("cancel", proposal_id=req["proposal_id"])
            check()
            self.fail("A cancelled operation reached Save")

        with (
            patch("backend.executor.runner.probe_browser_runtime", return_value={"browser_ready": True}),
            patch("backend.executor.runner.run_desk", side_effect=cancel_before_save),
        ):
            self.assertEqual(self.post("execute", **req)["status"], "failed")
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
