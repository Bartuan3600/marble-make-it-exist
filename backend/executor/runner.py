"""Approval and receipt state for a local Pip practice session."""

from __future__ import annotations

import base64
import hashlib
import os
import re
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
    ScreenTrace,
    actions,
    question,
    receipt_text,
    run_desk,
)
from backend.executor.invoice import InvoiceDesk
from backend.recall.engine import MIN_IDLE_MS

INVOICE_DESK_DATE = date(2026, 12, 7)


def is_mock_mode():
    return os.environ.get("MOCK_MODE", "true").lower() not in ("0", "false", "no")


def identifier(prefix):
    return prefix + "-" + uuid.uuid4().hex


def silent_notice(event, reason):
    return {
        "decision": "stay_silent",
        "pill_text": "",
        "reason_silent": reason,
        "workflow_id": event["workflow_hint"],
        "case_id": event["case_id"],
    }


def notice_context(event):
    """Compare evidence supplied with a correction without retaining a second copy of the screen."""
    keys = (
        "surface", "workflow_hint", "routine_hint", "app", "window_title",
        "case_title", "visible_text", "screenshot_b64",
    )
    return {
        key: hashlib.sha256(event[key].encode("utf-8", "surrogatepass")).digest()
        for key in keys if event.get(key) is not None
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


def approved_input(proposal, edits):
    """Return the approved value and a short diary note only for an actual edit."""
    field = FIELDS.get(proposal["action_type"])
    if not isinstance(edits, dict) or set(edits) - {field, "operator_note"}:
        raise ValueError("Edit only the proposed field.")
    if not isinstance(edits.get("operator_note", ""), str):
        raise TypeError("Notes must be plain text.")
    if not field:
        return "", None
    values = {row["field_id"]: row["value"] for row in proposal.get("ghost_fields", [])}
    value = edits.get(field, values.get(field))
    if not isinstance(value, str) or not value.strip() or len(value) > 4000 or "\0" in value:
        raise ValueError("Enter a non-empty date or draft.")
    if field == "followup-date" and date.fromisoformat(value).isoformat() != value:
        raise ValueError("Use a valid YYYY-MM-DD date.")
    value = value.replace("\r\n", "\n")
    detail = None
    if field in edits and value != values.get(field, "").replace("\r\n", "\n"):
        detail = f"{field}={value}" if field == "followup-date" else field
    return value, detail


class ExecutorRunner:
    """One current proposal per tab. Lock transitions, never hold the lock during CUA."""

    def __init__(self, telemetry, recall):
        self.recall = recall
        self.telemetry = telemetry
        self.mode = "mock" if is_mock_mode() else os.getenv("PIP_EXECUTOR", "cua")
        self.lock = threading.RLock()
        self.frames = threading.Condition(self.lock)
        self.standby = None
        self.invoice = InvoiceDesk() if (
            self.mode == "browser" and os.getenv("PIP_DIRECT_INVOICES") == "1"
        ) else None
        self.cua_slot = threading.Lock()
        self.replay_enabled = os.getenv("PIP_REPLAY_VERIFIED") == "1"
        self.verified_steps = {}
        self.reminder_token = os.environ.get("PIP_REMINDER_TOKEN", "")
        if self.reminder_token and not re.fullmatch(r"[a-fA-F0-9]{64}", self.reminder_token):
            raise ValueError("PIP_REMINDER_TOKEN must be 32 random bytes encoded in hex")
        self.offers = {}
        self.feedback = {}  # One feedback history per tab, even after its approval has been consumed.
        self.current = {}
        self.issued_proposal_ids = set()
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
            self.feedback.clear()
            self.verified_steps.clear()
            self.current.clear()
            self.progress.clear()
            self.frames.notify_all()
        if self.standby:
            self.standby.close()
        if self.invoice:
            self.invoice.close()

    def capabilities(self):
        return {
            "mock_mode": self.mode == "mock",
            "executor_mode": self.mode,
            "standby": self.standby.status if self.standby else "off",
            "direct_invoices": self.invoice is not None,
            "replay_verified": self.replay_enabled,
            "cua": probe_cua_runtime() if self.mode == "cua" else {"cua_ready": False},
            "browser": probe_browser_runtime(),
        }

    def notice(self, event):
        session = event["session_id"]
        context = notice_context(event)
        with self.lock:
            active = self.offers.get(self.current.get(session))
            if active and active["busy"] and event["surface"] == active["surface"] == "desktop":
                # The Mac watcher can notice a different app while an approved
                # practice desktop works in the background. Only Cancel stops it.
                return silent_notice(event, "run_in_progress")
            if "in_reply_to" in event or event.get("user_note", "").strip():
                reply = event.get("in_reply_to", self.current.get(session))
                if (
                    not active or active["busy"] or self.current.get(session) != reply
                    or active["proposal"]["case_id"] != event["case_id"]
                    or active["advisory"]
                ):
                    return silent_notice(event, "case_changed")
                # Recall's diary can outlive an approval. A correction cannot
                # revive a cancelled offer or carry a promise onto a paid invoice.
                prior = active["context"]
                workflow = active["proposal"]["workflow_id"]
                if (
                    event["user_typing"] or event["idle_ms"] < MIN_IDLE_MS
                    or event["case_id"] in event.get("waved_off_cases", ())
                    or (workflow == "invoice-follow-up" and event.get("reply_visible") is False)
                    or (workflow == "purchase-routing" and event.get("facts_visible") is False)
                    or any(prior.get(k) != v for k, v in context.items())
                ):
                    self.cancel(reply)
                    return silent_notice(event, "case_changed")
                context = prior
                event = {**event, "in_reply_to": reply}
            previous = self.current.pop(session, None)
            self.offers.pop(previous, None)
            self.feedback.pop(previous, None)
            self.progress.pop(previous, None)
            self.frames.notify_all()
            if (self.reminder_token and event["surface"] == "desktop"
                    and self.recall.diary.reminder_pending(session, event["case_id"])):
                return silent_notice(event, "run_in_progress")
            # Only the newest request in a tab may publish an offer. This
            # private marker is never a proposal ID or an approval token.
            marker = object()
            self.current[session] = marker
        practice_invoice = (
            event["surface"] == "browser"
            and event["workflow_hint"] == "invoice-follow-up"
            and event["case_id"] in INVOICE_IDS
        )
        proposal = self.recall.evaluate_notice(
            event, today=INVOICE_DESK_DATE if practice_invoice else None,
            diary_guard=(self.lock, lambda: self.current.get(session) is marker),
        )
        with self.lock:
            if self.current.get(session) is not marker:
                return silent_notice(event, "case_changed")
            del self.current[session]
            if proposal["decision"] != "stay_silent":
                # Approval requests carry no session. Never let a recycled ID
                # authorize a different offer, even after the first one expires.
                pid = proposal.get("proposal_id")
                if not isinstance(pid, str) or not pid or pid in self.issued_proposal_ids:
                    return silent_notice(event, "internal_error")
                self.issued_proposal_ids.add(pid)
                self.current[session] = pid
                # Recall also sends action_type=none when the optional kind is disabled.
                advisory = (
                    proposal.get("action_type") == "none"
                    or proposal.get("kind") == "repeat_offer"
                    or bool(proposal.get("repeat_targets"))
                )
                self.offers[pid] = {
                    "session": session,
                    "surface": event["surface"],
                    "context": context,
                    "proposal": proposal,
                    "busy": False,
                    "practice_invoice": practice_invoice,
                    "advisory": advisory,
                    "trace_id": self.recall.last_trace_id,
                }
                self.feedback[pid] = {"proposal": proposal, "reported": {}}
                if self._native_reminder(self.offers[pid]):
                    # The card ships with fictional examples. They are never this person's saves.
                    n = self.recall.diary.verified_reminders()
                    source = f"{n} verified Reminder{'s' if n != 1 else ''}" if n else "Invoice examples"
                    proposal["source_summary"] = re.sub(r"^From \d+ past runs?", source, proposal["source_summary"])
                if self.invoice and practice_invoice and not advisory:
                    self.invoice.prepare()
                if self.standby and not self.cua_slot.locked():
                    self.standby.start()
        return proposal

    def _remember_outcome(self, kind, detail, result, feedback):
        """Only forward public follow-ups. A repeat is feedback-only, never an execution token."""
        extra = {}
        if isinstance(result, dict):
            if "repeat_targets" in result:
                extra["repeat_targets"] = [
                    {"case_id": t["case_id"], "label": t["label"]} for t in result["repeat_targets"]
                ]
            if result.get("routine"):
                routine = result["routine"]
                extra["routine"] = {k: routine[k] for k in ("id", "status", "accepts") if k in routine}
            nxt = result.get("next_proposal")
            if (
                nxt and nxt.get("proposal_id") and nxt["proposal_id"] not in self.issued_proposal_ids
                and "next" not in feedback
            ):
                self.issued_proposal_ids.add(nxt["proposal_id"])
                feedback["next"] = {"proposal": nxt, "reported": {}}
                extra["next_proposal"] = nxt
        feedback["reported"][kind] = (detail, extra)
        return extra

    def _native_reminder(self, offer):
        return (bool(self.reminder_token) and offer["surface"] == "desktop"
                and offer["proposal"]["workflow_id"] == "invoice-follow-up"
                and offer["proposal"]["action_type"] == "schedule_followup")

    def approve_reminder(self, event):
        """Retire the exact proposal and reserve its date. Approval alone never earns a run."""
        pid, session = event["proposal_id"], event["session_id"]
        with self.lock:
            offer = self.offers.get(pid)
            if (not offer or self.current.get(session) != pid or offer["session"] != session
                    or offer["busy"] or offer["advisory"] or not self._native_reminder(offer)):
                return False
            proposal = offer["proposal"]
            if (proposal["case_id"] != event["case_id"] or proposal["decision"] != "offer"
                    or not (proposal.get("kind") == "offer"
                            or (proposal.get("kind") == "question" and proposal.get("model_read") is True))
                    or proposal.get("requires_send_confirmation")):
                return False
            try:
                due, _ = approved_input(proposal, {})
            except (TypeError, ValueError):
                return False
            diary = self.recall.diary
            source = diary.outcome_offer(session, event["case_id"], pid)
            if not source or source["proposal_id"] != pid:
                return False
            self.recall._log(session, source["case_id"], "reminder_approved", "Apple Reminder approved",
                             routine_id=source["routine_id"], option_id=source["option_id"],
                             action_type=source["action_type"], proposal_id=pid,
                             detail={"offer_id": event["offer_id"], "revision": event["revision"], "due_date": due})
            self.cancel(pid)
            return True

    def report_outcome(self, event):
        """Record manual feedback. It never approves an action or produces a receipt."""
        kind = event["kind"]
        session, case_id = event["session_id"], event["case_id"]
        with self.lock:
            if kind in ("confirm_learning", "undo_learning"):
                item_id = event["learned_id"]
                item = next((i for i in self.recall.list_learned() if i["id"] == item_id), None)
                if not item:
                    return False
                if kind == "undo_learning":
                    return {"ok": True} if self.recall.undo_learning(item_id) else False
                if item["status"] != "pending":
                    return False
                confirmed = self.recall.confirm_learning(item_id, event.get("detail", "Yes"))
                return {"ok": True} if confirmed else False

            # Recall can fall back to the last offer for a case. Never let a
            # stale, cross-tab or mismatched ID reach that fallback.
            current = self.current.get(session)
            feedback = self.feedback.get(current)
            if not feedback:
                return False
            pid = event.get("proposal_id", current)
            if pid != current:
                feedback = feedback.get("next")
                if not feedback or feedback["proposal"]["proposal_id"] != pid:
                    return False
            proposal = feedback["proposal"]
            if proposal["case_id"] != case_id or self.offers.get(current, {}).get("busy"):
                return False
            if (kind in ("accepted", "answered", "undone") and current in self.offers
                    and self._native_reminder(self.offers[current])):
                return False
            detail = None
            if kind == "edited":
                # Only keep the name of the edited field, never free-form content.
                detail = FIELDS.get(proposal["action_type"])
            elif kind == "answered":
                detail = event.get("detail", "").strip()
                if detail.lower() in ("yes", "no"):
                    detail = detail.lower()
                elif not any(
                    detail in (option["id"], option["label"])
                    for card in self.recall.cards if card["id"] == proposal["workflow_id"]
                    for option in card["options"]
                ):
                    return False
            reported = feedback["reported"]
            if kind in reported:
                prior, extra = reported[kind]
                if kind == "answered" and detail != prior:
                    return False
                return {"ok": True, **extra}  # Retrying the UI event is only one example.
            if pid == current and pid not in self.offers:
                return False  # A completed run can only acknowledge events it actually recorded.
            if kind == "undone" and "accepted" not in reported:
                return False
            result = self.recall.record_outcome(session, case_id, kind, detail, pid)
            if isinstance(result, dict) and result.get("recorded") is False:
                return False
            extra = self._remember_outcome(kind, detail, result, feedback)
            if kind in ("waved_off", "undone") or (kind == "answered" and detail == "no"):
                if pid == current:
                    self.cancel(pid)
                else:
                    self.feedback[current].pop("next")
            return {"ok": True, **extra}

    def cancel(self, proposal_id):
        with self.lock:
            offer = self.offers.pop(proposal_id, None)
            self.feedback.pop(proposal_id, None)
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
            if since and item.get("revision") == since:
                return {}
            if item.get("status") == "running":
                return {**item, "elapsed_ms": self._elapsed(self.offers[proposal_id])}
            return item

    @staticmethod
    def _elapsed(offer):
        prior = offer.get("paused", {}).get("elapsed_ms", 0)
        return prior + int((time.monotonic() - offer["started"]) * 1000)

    def _publish(self, pid, steps, **fields):
        """Publish a new immutable snapshot under the condition lock, including the final transition."""
        if len(self.progress) >= 16 and pid not in self.progress:
            oldest = next((p for p, frame in self.progress.items() if frame["status"] != "running"), None)
            if oldest:
                self.progress.pop(oldest)
        self.progress[pid] = {
            **fields,
            "revision": uuid.uuid4().hex,
            "index": len(steps),
            "completed": [s["label"] for s in steps[:-1] if s["status"] == "done"],
        }
        self.frames.notify_all()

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

    def _outcome(self, key, pid, receipt, kind, detail=None):
        # Never retry a verified write because diary storage failed or log edited contents.
        metadata = {"run_id": receipt["run_id"], "kind": kind}
        session, case_id = key
        try:
            timing = {"run_ms": receipt["elapsed_ms"]} if kind == "finished" else {}
            result = self.recall.record_outcome(session, case_id, kind, detail, pid, **timing)
            if isinstance(result, dict) and result.get("recorded") is False:
                metadata["recorded"] = False
            elif pid in self.feedback:
                extra = self._remember_outcome(kind, detail, result, self.feedback[pid])
                receipt.update(extra)
        except Exception as exc:  # noqa: BLE001 - a diary failure cannot invalidate a completed action
            metadata["error"] = type(exc).__name__
        self.telemetry.record_span("recall_outcome", metadata, trace_id=receipt["trace_id"])

    def execute(self, request):
        pid = request.get("proposal_id")
        with self.lock:
            offer = self.offers.get(pid)
            if not offer or offer["busy"]:
                return failure("This suggestion has expired or is already running.")
            proposal = offer["proposal"]
            if self._native_reminder(offer):
                return failure("Use the Mac companion to save this Reminder.", proposal["case_id"])
            if offer["advisory"]:
                return failure("Review and approve each suggested case separately.", proposal["case_id"])
            case_id, action = proposal["case_id"], proposal["action_type"]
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
                value, edit = approved_input(proposal, request.get("edited_values", {}))
            except (TypeError, ValueError):
                return failure("Check the proposed date or reminder text.", case_id)
            offer["busy"] = True
            self.progress.pop(pid, None)

        offer["started"] = time.monotonic()
        run_id = offer.setdefault("run_id", identifier("run"))
        mode = offer.get("mode", requested)
        driver = f"{mode} setup"
        path = "setup"
        steps = list(offer.get("paused", {}).get("steps", []))
        if answer:
            steps[-1] = {**steps[-1], "label": "Approved " + answer, "status": "done"}

        def check_active():
            with self.lock:
                if self.offers.get(pid) is not offer:
                    raise RuntimeError("The run was cancelled or the case changed.")

        def publish(label, frame=None, bounds=None):
            with self.frames:
                check_active()
                self._publish(
                    pid, steps, run_id=run_id, case_id=case_id, status="running",
                    executor_mode=mode, execution_path=path, label=label, driver=driver, total=total,
                    bounds=bounds, image=base64.b64encode(frame).decode() if frame else None,
                )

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

        def screen_fallback():
            nonlocal driver, path
            driver = screen_driver + " · layout changed, using screen controls"
            path = mode + "_screen"

        acquired = False
        total = None
        trace = None
        try:
            ask = question(case_id) if action == "route_purchase" and not answer else None
            queue = (answer or "Purchasing") if action == "route_purchase" and not ask else None
            mode, driver, desktop = self._select_mode(mode)
            if answer and mode != offer["mode"]:
                raise RuntimeError("The original executor is unavailable. Reopen this case.")
            # Count this phase's actual trace, the desktop open/verify steps
            # and any user gate. The next branch is unknown until they answer.
            plan = list(actions(case_id, action, queue))
            total = len(steps) + len(plan) + (2 if desktop else 0)
            if ask or action == "draft_reminder":
                total += 1
            path = "mock" if not desktop else mode + "_screen"
            if mode == "browser" and self.invoice and offer["practice_invoice"] and self.invoice.ready():
                path, driver = "browser_dom", "Chrome · invoice form"
                total = 3 + int(action == "draft_reminder")
                result = self.invoice.save(case_id, action, value, progress, check_active)
            elif desktop:
                if self.replay_enabled:
                    screen_driver = driver
                    trace_key = (
                        offer["session"], mode, proposal["workflow_id"], proposal.get("playbook_version"),
                        action, queue,
                    )
                    with self.lock:
                        previous = self.verified_steps.get(trace_key)
                    trace = ScreenTrace(previous, screen_fallback)
                    if previous:
                        path = mode + "_verified_replay"
                        driver = ("Cua" if mode == "cua" else "Chrome") + " · verified step replay"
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
                    options = {"trace": trace} if trace else {}
                    result = run_desk(desktop, case_id, action, value, queue, progress, check_active, **options)
            else:
                for _, label in plan:
                    progress(label)
                result = receipt_text(action, case_id, value, queue) if not ask else ""
            steps[-1]["status"] = "done"
            status = "done"
        except Exception as exc:  # noqa: BLE001 - optional SDKs have unrelated exception hierarchies
            # Never turn a failed real write into a successful simulated receipt.
            status = "failed"
            result = str(exc) if type(exc) is RuntimeError else f"{driver} failed ({type(exc).__name__})."
            if steps and steps[-1]["status"] == "running":
                steps[-1]["status"] = "failed"
                result = f"Stopped at step {steps[-1]['index']}. {result}"
            else:
                result = f"Stopped before execution. {result}"
                append_step(steps, "Stopped before verification", "failed")
        finally:
            if acquired:
                self.cua_slot.release()

        with self.lock:
            if status == "done":
                # Cancellation can also arrive after the final desktop check.
                # Keep the run evidence, but commit no record or pending prompt.
                if self.offers.get(pid) is not offer:
                    status, result = "failed", "The run was cancelled or the case changed."
                    steps[-1]["status"] = "failed"
                elif ask:
                    status, result = "needs_user_input", "Waiting for a queue for " + case_id
                    append_step(steps, "Choose a queue", "paused")
                elif action == "draft_reminder":
                    status = "awaiting_send_confirmation"
                    append_step(steps, "Confirm or keep the draft", "paused")
            # Only a verified, still-current run can teach a replay. Never store
            # input text, screenshots, an operator answer as authority, or a partial save.
            if trace and trace.visited and status != "failed":
                if len(self.verified_steps) >= 32 and trace_key not in self.verified_steps:
                    self.verified_steps.pop(next(iter(self.verified_steps)))
                self.verified_steps[trace_key] = tuple(trace.visited)
            receipt = {
                "run_id": run_id,
                "case_id": case_id,
                "executor_mode": mode,
                "execution_path": path,
                "driver": driver,
                "mock_mode": mode == "mock",
                "status": status,
                "steps": steps,
                "trace_id": offer["trace_id"],
                "receipt_text": result,
                "elapsed_ms": self._elapsed(offer),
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
                key = (offer["session"], case_id)
                if status != "failed" and action in FIELDS:
                    before = self.records.get(key, {"result": "Open", "body": "", "date": ""})
                    field = "body" if action == "draft_reminder" else "date"
                    record = {"result": result, "body": "", "date": "", field: value, "run_id": run_id}
                    token = identifier("undo")
                    self.snapshots[token] = (key, before, pid)
                    self.records[key] = record
                    receipt.update(undo_token=token, record=record)
                # Recall treats accepted as already done. A pause or failure
                # must stay retryable. Drafts finish only after an explicit choice.
                if status != "failed":
                    reported = self.feedback[pid]["reported"]
                    if "accepted" not in reported:
                        self._outcome(key, pid, receipt, "accepted")
                    if edit and "edited" not in reported:
                        self._outcome(key, pid, receipt, "edited", edit)
                    if answer and "answered" not in reported:
                        self._outcome(key, pid, receipt, "answered", answer)
                    if status == "done":
                        self._outcome(key, pid, receipt, "finished", result)
                    elif status == "awaiting_send_confirmation":
                        receipt["confirm_send_prompt"] = "Send this reminder to the practice outbox?"
            span = "ask" if status == "needs_user_input" else "finish_execute"
            if self.current.get(offer["session"]) != pid:
                pid = None  # A cancelled run keeps its receipt, never resurrect its frame.
            return self._record(receipt, span, pid, total)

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
            receipt = dict(prior)
            if body != prior["record"]["body"]:
                self._outcome(key, pid, receipt, "edited", "reminder-draft")
            self._outcome(key, pid, receipt, "finished", result)
            return self._record(
                {
                    **receipt,
                    "status": "done",
                    "steps": steps,
                    "record": record,
                    "receipt_text": result,
                    "confirm_send_prompt": None,
                    "undo_token": None if confirmed else token,
                },
                "confirm_send", pid,
            )

    def undo(self, request):
        with self.lock:
            token = request.get("undo_token")
            if token not in self.snapshots:
                return failure("Undo has expired.")
            key, before, pid = self.snapshots[token]
            prior = self.runs.get(self.records[key].get("run_id"))
            if not prior or prior.get("undo_token") != token:
                return failure("A newer change exists. Undo it first.")
            self.snapshots.pop(token)
            self.records[key] = before
            steps = list(prior["steps"])
            if steps and steps[-1]["status"] == "paused":
                steps.pop()
            append_step(steps, "Restored previous invoice")
            receipt = dict(prior)
            receipt.pop("next_proposal", None)
            if pid in self.feedback:
                self.feedback[pid].pop("next", None)
            self._outcome(key, pid, receipt, "undone")
            return self._record(
                {
                    **receipt,
                    "status": "undone",
                    "steps": steps,
                    "record": before,
                    "receipt_text": "Restored " + before["result"],
                    "undo_token": None,
                    "confirm_send_prompt": None,
                },
                "undo_execute", pid if self.current.get(key[0]) == pid else None,
            )

    def _record(self, receipt, span, pid, total=None):
        metadata = {k: receipt[k] for k in ("run_id", "case_id", "executor_mode", "execution_path", "status")}
        metadata["elapsed_ms"] = receipt["elapsed_ms"]
        receipt["trace_id"] = self.telemetry.record_span(span, metadata, trace_id=receipt["trace_id"])
        if span == "finish_execute" and not receipt["mock_mode"]:
            self.telemetry.record_score(
                receipt["trace_id"], "receipt_verified", float(receipt["status"] != "failed")
            )
        self.runs[receipt["run_id"]] = receipt
        if pid:
            steps = receipt["steps"]
            last = self.progress.get(pid, {})
            self._publish(
                pid, steps, **metadata, driver=receipt["driver"],
                label=steps[-1]["label"], total=total if receipt["status"] == "failed" else len(steps),
                bounds=None, image=last.get("image") if span != "undo_execute" else None,
            )
        return receipt
