"""Approval and receipt state for a local Pip practice session."""

from __future__ import annotations

import base64
import os
import threading
import time
import uuid
from datetime import date

from backend.executor.browser_adapter import BrowserDesktop, probe_browser_runtime
from backend.executor.cua_adapter import BlankDesktop, CuaDesktop, probe_cua_runtime
from backend.executor.desk import (
    CASES,
    FIELDS,
    INVOICE_IDS,
    QUEUES,
    actions,
    question,
    receipt_text,
    run_desk,
)


def is_mock_mode():
    return os.environ.get("MOCK_MODE", "true").lower() not in ("0", "false", "no")


def identifier(prefix):
    return prefix + "-" + uuid.uuid4().hex


def stale_notice(event):
    return {
        "decision": "stay_silent",
        "pill_text": "",
        "reason_silent": "case_changed",
        "workflow_id": event["workflow_hint"],
        "case_id": event["case_id"],
    }


def failure(message, case_id="", mode="mock"):
    return {
        "run_id": "",
        "status": "failed",
        "case_id": case_id,
        "executor_mode": mode,
        "mock_mode": mode == "mock",
        "receipt_text": message,
        "steps": [],
    }


def append_step(steps, label, status="done"):
    steps.append({"index": len(steps) + 1, "label": label, "status": status})


def approved_value(proposal, edits):
    field = FIELDS.get(proposal["action_type"])
    if not isinstance(edits, dict) or set(edits) - {field, "operator_note"}:
        raise ValueError("Edit only the proposed field.")
    if not isinstance(edits.get("operator_note", ""), str):
        raise TypeError("Notes must be plain text.")
    if not field:
        return ""
    values = {row["field_id"]: row["value"] for row in proposal.get("ghost_fields", [])}
    value = edits.get(field, values.get(field))
    if not isinstance(value, str) or not value.strip() or len(value) > 4000 or "\0" in value:
        raise ValueError("Enter a non-empty date or draft.")
    if field == "followup-date" and date.fromisoformat(value).isoformat() != value:
        raise ValueError("Use a valid YYYY-MM-DD date.")
    return value.replace("\r\n", "\n")


class ExecutorRunner:
    """One current proposal per tab. Lock transitions, never hold the lock during CUA."""

    def __init__(self, telemetry):
        self.telemetry = telemetry
        self.mode = "mock" if is_mock_mode() else os.getenv("PIP_EXECUTOR", "cua")
        self.lock = threading.RLock()
        self.frames = threading.Condition(self.lock)
        self.standby = None
        self.cua_slot = threading.Lock()
        self.offers = {}
        self.current = {}
        self.runs = {}
        self.records = {}
        self.snapshots = {}
        self.progress = {}
        self.outbox = {}

    def prepare_live(self):
        """Only the live launcher opts into preparing a disposable desktop early."""
        if self.mode == "cua" and probe_cua_runtime()["cua_ready"]:
            self.standby = BlankDesktop()
            self.standby.start()

    def close(self):
        with self.frames:
            self.offers.clear()
            self.frames.notify_all()
        if self.standby:
            self.standby.close()

    def capabilities(self):
        return {
            "mock_mode": self.mode == "mock",
            "executor_mode": self.mode,
            "standby": self.standby.status if self.standby else "off",
            "cua": probe_cua_runtime() if self.mode == "cua" else {"cua_ready": False},
            "browser": probe_browser_runtime(),
        }

    def notice(self, event, recall):
        session = event["session_id"]
        with self.lock:
            if event.get("user_note") or "in_reply_to" in event:
                # Check before retiring anything. A delayed reply must not dismiss a newer offer.
                active = self.current.get(session)
                offer = self.offers.get(active)
                if (not offer or offer["busy"] or event.get("in_reply_to", active) != active
                        or offer["proposal"]["case_id"] != event["case_id"]
                        or offer["proposal"].get("action_type") == "none"
                        or offer["proposal"].get("kind") == "repeat_offer"):
                    return stale_notice(event)
                event = dict(event, in_reply_to=active)
            previous = self.current.pop(session, None)
            self.offers.pop(previous, None)
            self.progress.pop(previous, None)
            marker = object()
            self.current[session] = marker
        proposal = recall.evaluate_notice(event)
        with self.lock:
            if self.current.get(session) is not marker:
                return stale_notice(event)
            del self.current[session]
            if proposal["decision"] != "stay_silent":
                # Use one ID from Recall through the trace, correction and approval.
                pid = proposal["proposal_id"]
                if not pid or pid in self.offers:
                    return stale_notice(event)
                self.current[session] = pid
                self.offers[pid] = {
                    "session": session,
                    "proposal": proposal,
                    "busy": False,
                    "trace_id": recall.last_trace_id,
                }
                if self.standby and not self.cua_slot.locked():
                    self.standby.start()
        return proposal

    def cancel(self, proposal_id):
        with self.lock:
            offer = self.offers.pop(proposal_id, None)
            self.progress.pop(proposal_id, None)
            self.frames.notify_all()
            session = next((s for s, pid in self.current.items() if pid == proposal_id), None)
            if session:
                del self.current[session]
            return {"cancelled": bool(offer or session)}

    def get_progress(self, proposal_id, since=None):
        # A long model call shouldn't resend the same full PNG or spin up
        # hundreds of request threads. Ordinary GETs still return immediately.
        with self.frames:
            def changed():
                item = self.progress.get(proposal_id, {})
                return item.get("revision") != since or not self.offers.get(proposal_id, {}).get("busy")

            if since and not self.frames.wait_for(changed, timeout=3):
                return {}
            item = self.progress.get(proposal_id, {})
            return {} if since and item.get("revision") == since else item

    def get_run(self, run_id):
        with self.lock:
            return self.runs.get(run_id)

    def _select_mode(self, requested):
        mode = "mock" if self.mode == "mock" else requested
        if mode == "cua":
            caps = probe_cua_runtime()
            if not caps["cua_ready"]:
                return "mock", "Offline replay · Cua image or Docker unavailable", None
            agent = caps["live_llm_cua_ready"]
            return mode, "Cua + OpenAI" if agent else "Cua · trace replay", CuaDesktop(agent)
        if mode == "browser":
            if not probe_browser_runtime()["browser_ready"]:
                return "mock", "Offline replay · Playwright unavailable", None
            return mode, "Chrome · trace replay", BrowserDesktop()
        return "mock", "Offline replay", None

    def execute(self, request):
        pid = request.get("proposal_id")
        with self.lock:
            offer = self.offers.get(pid)
            if not offer or offer["busy"]:
                return failure("This suggestion has expired or is already running.")
            proposal = offer["proposal"]
            case_id, action = proposal["case_id"], proposal["action_type"]
            if (action == "none" or proposal.get("kind") == "repeat_offer" or proposal.get("repeat_targets")):
                return failure("Review each case separately.", case_id)
            if any(proposal[k] != request.get(k) for k in ("case_id", "action_type", "workflow_id")):
                return failure("Approval does not match the suggestion.", case_id)
            if request.get("active_case_id", case_id) != case_id:
                self.cancel(pid)
                return failure("Case changed. No changes applied.", case_id)
            if action == "route_purchase":
                if case_id not in CASES or proposal["workflow_id"] != "purchase-routing":
                    return failure("Unknown purchase.", case_id)
            elif (
                action not in FIELDS
                or case_id not in INVOICE_IDS
                or proposal["workflow_id"] != "invoice-follow-up"
            ):
                return failure("Unsupported practice case.", case_id)
            requested = request.get("executor_mode", self.mode)
            if requested not in ("mock", "browser", "cua"):
                return failure("Unknown executor.", case_id)
            answer = request.get("operator_answer")
            if answer is not None and ("paused" not in offer or answer not in QUEUES):
                return failure("Choose a queue after reviewing this request.", case_id)
            if "paused" in offer and not answer:
                return offer["paused"]
            try:
                value = approved_value(proposal, request.get("edited_values", {}))
            except (TypeError, ValueError):
                return failure("Check the proposed date or reminder text.", case_id)
            offer["busy"] = True
            self.progress.pop(pid, None)

        started = time.monotonic()
        run_id = offer.setdefault("run_id", identifier("run"))
        ask = question(case_id) if action == "route_purchase" and not answer else None
        queue = (answer or "Purchasing") if action == "route_purchase" and not ask else None
        mode, driver, desktop = self._select_mode(offer.get("mode", requested))
        steps = list(offer.get("paused", {}).get("steps", []))
        if answer:
            steps[-1] = {**steps[-1], "label": "Approved " + answer, "status": "done"}

        def check_active():
            with self.lock:
                if self.offers.get(pid) is not offer:
                    raise RuntimeError("Stopped because the active case changed.")

        def publish(label, frame=None, bounds=None):
            with self.frames:
                check_active()
                if len(self.progress) >= 16 and pid not in self.progress:
                    self.progress.pop(next(iter(self.progress)))
                self.progress[pid] = {
                    "revision": uuid.uuid4().hex,
                    "label": label,
                    "driver": driver,
                    "index": len(steps),
                    "completed": [s["label"] for s in steps if s["status"] == "done"],
                    "bounds": bounds,
                    "image": base64.b64encode(frame).decode() if frame else None,
                }
                self.frames.notify_all()

        def progress(label, frame=None, bounds=None):
            check_active()
            if steps and steps[-1]["status"] == "running":
                steps[-1]["status"] = "done"
            append_step(steps, label, "running")
            publish(label, frame, bounds)
            self.telemetry.record_span(
                "executor_step",
                {"run_id": run_id, "case_id": case_id, "step": label, "executor_mode": mode},
                trace_id=offer["trace_id"],
            )

        def startup(label):
            check_active()
            if self.get_progress(pid).get("label") != label:
                publish(label)

        acquired = False
        try:
            if answer and mode != offer["mode"]:
                raise RuntimeError("The original executor is unavailable. Reopen this case.")
            if desktop:
                if mode == "cua":
                    acquired = self.cua_slot.acquire(blocking=False)
                    if not acquired:
                        raise RuntimeError("The practice desktop is busy. Wait for the current run to finish.")
                progress("Opening practice desktop")
                with desktop:
                    if mode == "cua" and self.standby:
                        if not self.standby.take(desktop, startup):
                            desktop.boot(startup)
                        startup("Opening the practice form")
                    result = run_desk(desktop, case_id, action, value, queue, progress, check_active)
            else:
                for _, label in actions(case_id, action, queue):
                    progress(label)
                result = receipt_text(action, case_id, value, queue) if not ask else ""
            steps[-1]["status"] = "done"
            status = "done"
            if ask:
                status, result = "needs_user_input", "Waiting for a queue for " + case_id
                append_step(steps, "Choose a queue", "paused")
            elif action == "draft_reminder":
                status = "awaiting_send_confirmation"
                append_step(steps, "Confirm or keep the draft", "paused")
            with self.lock:
                check_active()
        except Exception as exc:  # noqa: BLE001 - optional SDKs have unrelated exception hierarchies
            # Never turn a failed real write into a successful simulated receipt.
            status = "failed"
            result = str(exc) if type(exc) is RuntimeError else f"{driver} failed ({type(exc).__name__})."
            if steps and steps[-1]["status"] == "running":
                steps[-1]["status"] = "failed"
            else:
                append_step(steps, "Stopped before verification", "failed")
        finally:
            if acquired:
                self.cua_slot.release()

        with self.lock:
            if self.offers.get(pid) is not offer:
                return failure("Stopped. The case changed.", case_id, mode)
            elapsed = int((time.monotonic() - started) * 1000)
            receipt = {
                "run_id": run_id,
                "case_id": case_id,
                "executor_mode": mode,
                "driver": driver,
                "mock_mode": mode == "mock",
                "status": status,
                "steps": steps,
                "trace_id": offer["trace_id"],
                "receipt_text": result,
                "elapsed_ms": elapsed + offer.get("paused", {}).get("elapsed_ms", 0),
                "mid_run_question": ask if status == "needs_user_input" else None,
                "undo_token": None,
                "confirm_send_prompt": None,
            }
            if status == "needs_user_input":
                offer.update(paused=receipt, mode=mode, busy=False)
                if mode == "cua" and self.standby:
                    self.standby.start()
            else:
                self.offers.pop(pid, None)
                if status != "failed" and action in FIELDS:
                    key = (offer["session"], case_id)
                    before = self.records.get(key, {"result": "Open", "body": "", "date": ""})
                    field = "body" if action == "draft_reminder" else "date"
                    record = {"result": result, "body": "", "date": "", field: value, "run_id": run_id}
                    token = identifier("undo")
                    self.snapshots[token] = (key, before, pid)
                    self.records[key] = record
                    receipt.update(undo_token=token, record=record)
                    if field == "body":
                        receipt["confirm_send_prompt"] = "Send this reminder to the practice outbox?"
            self.frames.notify_all()
            return self._record(receipt, "ask" if status == "needs_user_input" else "finish_execute")

    def confirm_send(self, request):
        with self.lock:
            prior = self.runs.get(request.get("run_id"))
            confirmed = request.get("confirmed")
            if not prior or prior["status"] != "awaiting_send_confirmation" or type(confirmed) is not bool:
                return failure("A pending draft and an explicit choice are required.")
            token = prior["undo_token"]
            key, _, pid = self.snapshots[token]
            if self.current.get(key[0]) != pid or self.records[key] != prior["record"]:
                return failure("The draft has changed. Review it again.")
            body = request.get("edited_body")
            if body is None:
                body = prior["record"]["body"]
            if not isinstance(body, str) or not body.strip() or len(body) > 4000:
                return failure("Enter a reminder before confirming.")
            # Marble's practice app has no mail provider. Only write the local practice outbox.
            result = "Reminder sent (simulation)" if confirmed else "Reminder drafted"
            record = {**prior["record"], "body": body, "result": result}
            self.records[key] = record
            if confirmed:
                self.outbox[prior["run_id"]] = {"case_id": key[1], "body": body}
                self.snapshots.pop(token)
            steps = prior["steps"][:-1]
            append_step(steps, "Added to practice outbox" if confirmed else "Kept as draft")
            return self._record(
                {
                    **prior,
                    "status": "done",
                    "steps": steps,
                    "record": record,
                    "receipt_text": result,
                    "confirm_send_prompt": None,
                    "undo_token": None if confirmed else token,
                },
                "confirm_send",
            )

    def undo(self, request):
        with self.lock:
            token = request.get("undo_token")
            if token not in self.snapshots:
                return failure("Undo has expired.")
            key, before, _ = self.snapshots[token]
            prior = self.runs.get(self.records[key].get("run_id"))
            if not prior or prior.get("undo_token") != token:
                return failure("A newer change exists. Undo it first.")
            self.snapshots.pop(token)
            self.records[key] = before
            steps = list(prior["steps"])
            if steps and steps[-1]["status"] == "paused":
                steps.pop()
            append_step(steps, "Restored previous invoice")
            return self._record(
                {
                    **prior,
                    "status": "undone",
                    "steps": steps,
                    "record": before,
                    "receipt_text": "Restored " + before["result"],
                    "undo_token": None,
                    "confirm_send_prompt": None,
                },
                "undo_execute",
            )

    def _record(self, receipt, span):
        metadata = {k: receipt[k] for k in ("run_id", "case_id", "executor_mode", "status")}
        receipt["trace_id"] = self.telemetry.record_span(span, metadata, trace_id=receipt["trace_id"])
        if span == "finish_execute" and not receipt["mock_mode"]:
            self.telemetry.record_score(
                receipt["trace_id"], "receipt_verified", float(receipt["status"] != "failed")
            )
        self.runs[receipt["run_id"]] = receipt
        return receipt
