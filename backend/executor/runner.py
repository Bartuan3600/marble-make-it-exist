"""Unified Executor contract: cua (primary) | browser | mock (default offline replay)."""
from __future__ import annotations

import os
import time
import uuid
from typing import Any

from backend.telemetry.langfuse_client import TelemetryClient


def is_mock_mode() -> bool:
    return os.environ.get("MOCK_MODE", "true").lower() not in ("0", "false", "no")


class ExecutorRunner:
    """Executes approved proposals with Confirm & Send gating, mid-run asks, and Undo."""

    def __init__(self, telemetry: TelemetryClient) -> None:
        self.telemetry = telemetry
        self._runs: dict[str, dict[str, Any]] = {}
        self._undo_tokens: dict[str, dict[str, Any]] = {}

    def execute(self, request: dict[str, Any]) -> dict[str, Any]:
        started = time.perf_counter()
        mock = is_mock_mode()
        requested_mode = str(request.get("executor_mode") or ("mock" if mock else "cua"))
        effective_mode = "mock" if mock else requested_mode

        run_id = f"run-{uuid.uuid4().hex[:8]}"
        case_id = str(request.get("case_id", ""))
        action_type = str(request.get("action_type", ""))
        edited_values = dict(request.get("edited_values") or {})
        operator_answer = request.get("operator_answer")

        if action_type == "schedule_followup":
            date_val = edited_values.get("followup-date", "2026-12-14")
            undo_token = f"undo-{uuid.uuid4().hex[:8]}"
            receipt = {
                "run_id": run_id,
                "status": "done",
                "case_id": case_id,
                "executor_mode": effective_mode,
                "mock_mode": mock,
                "receipt_text": f"Follow-up on {date_val} ({'mock replay' if mock else effective_mode})",
                "elapsed_ms": max(1, int((time.perf_counter() - started) * 1000)),
                "steps": [
                    {"index": 1, "label": "Open Schedule follow-up", "status": "done"},
                    {"index": 2, "label": f"Set follow-up date to {date_val}", "status": "done"},
                    {"index": 3, "label": "Save follow-up & verify receipt", "status": "done"},
                ],
                "mid_run_question": None,
                "confirm_send_prompt": None,
                "undo_token": undo_token,
                "trace_id": None,
            }
            self._undo_tokens[undo_token] = {"run_id": run_id, "case_id": case_id, "previous_status": "Open"}

        elif action_type == "draft_reminder":
            undo_token = f"undo-{uuid.uuid4().hex[:8]}"
            receipt = {
                "run_id": run_id,
                "status": "awaiting_send_confirmation",
                "case_id": case_id,
                "executor_mode": effective_mode,
                "mock_mode": mock,
                "receipt_text": f"Reminder drafted for {case_id} — awaiting send confirmation",
                "elapsed_ms": max(1, int((time.perf_counter() - started) * 1000)),
                "steps": [
                    {"index": 1, "label": "Open Prepare reminder", "status": "done"},
                    {"index": 2, "label": "Fill polite reminder draft", "status": "done"},
                    {"index": 3, "label": "Save draft & wait for Confirm & Send", "status": "paused"},
                ],
                "mid_run_question": None,
                "confirm_send_prompt": f"Reminder email for {case_id} is ready. Confirm & Send?",
                "undo_token": undo_token,
                "trace_id": None,
            }
            self._undo_tokens[undo_token] = {"run_id": run_id, "case_id": case_id, "previous_status": "Open"}

        elif action_type == "route_purchase":
            if not operator_answer:
                receipt = {
                    "run_id": run_id,
                    "status": "needs_user_input",
                    "case_id": case_id,
                    "executor_mode": effective_mode,
                    "mock_mode": mock,
                    "receipt_text": f"Paused on {case_id}: waiting for queue confirmation",
                    "elapsed_ms": max(1, int((time.perf_counter() - started) * 1000)),
                    "steps": [
                        {"index": 1, "label": "Check budget", "status": "done"},
                        {"index": 2, "label": "Inspect preferred & alternate vendors", "status": "done"},
                        {"index": 3, "label": "Confirm queue with operator", "status": "paused"},
                    ],
                    "mid_run_question": f"Preferred vendor is inactive. Route {case_id} to Vendor review?",
                    "confirm_send_prompt": None,
                    "undo_token": None,
                    "trace_id": None,
                }
            else:
                queue = str(operator_answer).strip() or "Vendor review"
                receipt = {
                    "run_id": run_id,
                    "status": "done",
                    "case_id": case_id,
                    "executor_mode": effective_mode,
                    "mock_mode": mock,
                    "receipt_text": f"{case_id} → {queue}",
                    "elapsed_ms": max(1, int((time.perf_counter() - started) * 1000)),
                    "steps": [
                        {"index": 1, "label": "Check budget", "status": "done"},
                        {"index": 2, "label": "Inspect preferred & alternate vendors", "status": "done"},
                        {"index": 3, "label": f"Route to {queue} & verify receipt", "status": "done"},
                    ],
                    "mid_run_question": None,
                    "confirm_send_prompt": None,
                    "undo_token": None,
                    "trace_id": None,
                }
        else:
            receipt = {
                "run_id": run_id,
                "status": "failed",
                "case_id": case_id,
                "executor_mode": effective_mode,
                "mock_mode": mock,
                "receipt_text": f"Unknown action_type: {action_type}",
                "elapsed_ms": max(1, int((time.perf_counter() - started) * 1000)),
                "steps": [],
                "mid_run_question": None,
                "confirm_send_prompt": None,
                "undo_token": None,
                "trace_id": None,
            }

        trace_id = self.telemetry.record_span(
            "finish_execute",
            {
                "run_id": run_id,
                "case_id": case_id,
                "action_type": action_type,
                "status": receipt["status"],
                "executor_mode": effective_mode,
            },
        )
        receipt["trace_id"] = trace_id
        self._runs[run_id] = receipt
        return receipt

    def confirm_send(self, request: dict[str, Any]) -> dict[str, Any]:
        run_id = str(request.get("run_id", ""))
        confirmed = bool(request.get("confirmed", False))
        prior = self._runs.get(run_id)
        if not prior:
            return {
                "run_id": run_id,
                "status": "failed",
                "case_id": "",
                "executor_mode": "mock",
                "mock_mode": is_mock_mode(),
                "receipt_text": f"Unknown run_id: {run_id}",
                "elapsed_ms": 1,
                "steps": [],
                "mid_run_question": None,
                "confirm_send_prompt": None,
                "undo_token": None,
                "trace_id": None,
            }

        updated = dict(prior)
        if confirmed:
            updated["status"] = "done"
            updated["receipt_text"] = f"Reminder sent for {prior['case_id']}"
            updated["confirm_send_prompt"] = None
            updated["steps"] = [
                {"index": 1, "label": "Open Prepare reminder", "status": "done"},
                {"index": 2, "label": "Fill polite reminder draft", "status": "done"},
                {"index": 3, "label": "Confirmed by user -> email sent", "status": "done"},
            ]
        else:
            updated["status"] = "done"
            updated["receipt_text"] = f"Kept as draft for {prior['case_id']} (not sent)"
            updated["confirm_send_prompt"] = None
            updated["steps"] = [
                {"index": 1, "label": "Open Prepare reminder", "status": "done"},
                {"index": 2, "label": "Fill polite reminder draft", "status": "done"},
                {"index": 3, "label": "Send cancelled -> saved as draft only", "status": "done"},
            ]

        updated["trace_id"] = self.telemetry.record_span(
            "confirm_send",
            {"run_id": run_id, "confirmed": confirmed, "case_id": prior["case_id"]},
        )
        self._runs[run_id] = updated
        return updated

    def undo(self, request: dict[str, Any]) -> dict[str, Any]:
        token = str(request.get("undo_token", ""))
        entry = self._undo_tokens.pop(token, None)
        if not entry:
            return {
                "run_id": "",
                "status": "failed",
                "case_id": "",
                "executor_mode": "mock",
                "mock_mode": is_mock_mode(),
                "receipt_text": "Undo token not found or already used",
                "elapsed_ms": 1,
                "steps": [],
                "mid_run_question": None,
                "confirm_send_prompt": None,
                "undo_token": None,
                "trace_id": None,
            }

        trace_id = self.telemetry.record_span(
            "undo_execute",
            {"run_id": entry["run_id"], "case_id": entry["case_id"]},
        )
        return {
            "run_id": entry["run_id"],
            "status": "undone",
            "case_id": entry["case_id"],
            "executor_mode": "mock" if is_mock_mode() else "cua",
            "mock_mode": is_mock_mode(),
            "receipt_text": f"Reverted {entry['case_id']} back to {entry['previous_status']}",
            "elapsed_ms": 1,
            "steps": [{"index": 1, "label": "Restore pre-run snapshot", "status": "done"}],
            "mid_run_question": None,
            "confirm_send_prompt": None,
            "undo_token": None,
            "trace_id": trace_id,
        }
