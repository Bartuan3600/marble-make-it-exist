"""Independent read-back and bounded, approval-gated replacement of a single field."""
from __future__ import annotations

import hashlib
from dataclasses import dataclass
from typing import Optional

from .controller import LLMClickController, scripted_model
from .models import RiskLevel
from .safety import GateDecision


@dataclass(frozen=True)
class ExpectedState:
    app: str = ""
    window: str = ""
    label: str = ""
    value: Optional[str] = None
    document_hash: str = ""
    frame_hash: str = ""
    role: str = ""
    changed_from: str = ""
    visual_click: bool = False

    @classmethod
    def from_step(cls, step, *, window, slots, frame_bytes=None):
        """Bind the selected live window and resolved inputs to a #175 step."""
        expected = step["expected"]
        anchor = step["anchor"]
        if "value" in expected:
            return cls(step["app"], window, anchor["label"], slots[expected["value"]], role=anchor["role"])
        if expected.get("frame") and frame_bytes:
            return cls(step["app"], window, frame_hash=hashlib.sha256(frame_bytes).hexdigest())
        raise ValueError("This step needs human review")


def _target(snapshot, expected):
    if not expected.window or not expected.app:
        return None
    if not expected.label and expected.role not in {"AXTextField", "AXTextArea", "AXComboBox", "AXCell"}:
        return None
    if (snapshot.app_name, snapshot.window_title) != (expected.app, expected.window):
        return None
    matches = [e for e in snapshot.elements if e.name == expected.label
               and (not expected.role or e.role == expected.role)]
    return matches[0] if len(matches) == 1 else None


def _correct(router, trace, snap, target, expected, approve):
    """No model-generated follow-up actions. Revalidate on the executor's fresh observation."""
    if not approve or not target.enabled or target.role not in {"Edit", "AXTextField", "AXTextArea", "AXCell"}:
        return False
    if router.gate.risky_label(target.name) or any(c in expected.value for c in "\r\n\t"):
        return False
    if sum(s.executed for s in trace.steps) >= router.gate.max_steps:
        return False

    def confirm(action, decision, current):
        if current.state_hash() != snap.state_hash() or _target(current, expected) != target:
            return False
        return approve(action, decision, current) and router.driver.observe().state_hash() == snap.state_hash()

    class CorrectionGate:
        max_steps = 2  # one replacement and the scripted terminal message

        def check(self, action, snapshot, step_index, current_title):
            result = router.gate.check(action, snapshot, sum(s.executed for s in trace.steps), current_title)
            if result.risk is RiskLevel.SAFE:
                return GateDecision(RiskLevel.REVIEW, "Replace the mismatched field", result.coords)
            return result

    calls = [("ui_type", {"target_id": target.id, "text": expected.value, "clear_first": True}),
             ("ui_done", {"success": True})]
    controller = LLMClickController(router.driver, scripted_model(calls), gate=CorrectionGate())
    result = controller.run("Correct one field", approve_fn=confirm)
    for step in result.steps:
        step.index = len(trace.steps)
        trace.steps.append(step)
    return result.status == "done" and result.steps[0].executed


def review_result(router, request, trace, approve):
    expected = request.expected
    driver = router.driver
    document = trace.tier == "document_api"
    capture = getattr(driver, "screenshot", None)

    def phase(status, detail):
        router._record_phase(trace, "review", status, detail, request)

    def emit(phase_name, **fields):
        # Flat CompletionReviewState JSON consumed by the SwiftUI host.
        event = {"phase": phase_name, **fields}
        trace.review_events.append(event)
        if router.on_review:
            try:
                router.on_review(dict(event))
            except Exception:
                phase("failed", "Review display unavailable")

    phase("pending", "Checking result")
    emit("checking", summary="Checking result")
    try:
        for attempt in range(3):
            needs_ui = not document or (expected and (expected.value is not None or expected.frame_hash))
            snap = driver.observe() if driver and (needs_ui or capture) else None
            if capture:
                trace.final_frame_hash = hashlib.sha256(capture()).hexdigest()
            # A changed document must never trigger a blind overwrite of a newer edit.
            if document:
                readback = router.documents.read(request.file_path, request.sheet_or_section)
                if readback.sha256 != trace.after_hash or (expected and expected.document_hash
                                                         and expected.document_hash != readback.sha256):
                    break
            if expected is None:
                # A live model saying "done" is not evidence that the goal was met.
                if not document and (getattr(driver, "requires_approval", False)
                                     or not any(s.changed for s in trace.steps)):
                    break
                if trace.verified:
                    phase("ok", "Document or UI change verified")
                    emit("verified", summary="Result checked", healed_count=0)
                    return
                break
            if expected.document_hash and not document:
                if not request.file_path or router.documents.read(
                        request.file_path, request.sheet_or_section).sha256 != expected.document_hash:
                    break
            if expected.frame_hash:
                if (trace.final_frame_hash != expected.frame_hash or not snap
                        or (expected.app and snap.app_name != expected.app)
                        or (expected.window and snap.window_title != expected.window)):
                    break
            if expected.visual_click:
                # The adapter pins the process and window ID even if navigation changes the title.
                # A missing target after dispatch alone is not evidence of a response.
                if (not snap or snap.app_name != expected.app or not getattr(driver, "effect_seen", False)
                        or not any(step.executed for step in trace.steps)):
                    break
            elif expected.changed_from:
                # A recorded click is never repeated to manufacture a visible change.
                if (not snap or not any(step.executed for step in trace.steps)
                        or snap.app_name != expected.app or snap.window_title != expected.window
                        or snap.state_hash() == expected.changed_from):
                    break
            elif expected.value is not None:
                target = _target(snap, expected) if snap else None
                if target is None:
                    break
                if target.value != expected.value:
                    if attempt == 2 or not request.allow_ui_fallback:
                        break
                    phase("pending", "Correcting with mouse and keys")
                    emit("self_healing", issue="1 field", attempt=attempt + 1, max_attempts=2)
                    if not _correct(router, trace, snap, target, expected, approve):
                        break
                    trace.corrections += 1
                    continue
            elif not expected.document_hash and not expected.frame_hash:
                break
            trace.verified = True
            trace.final_message = "Checked and fixed" if trace.corrections else "Checked"
            if snap and not document:
                trace.after_hash = snap.state_hash()
            phase("ok", trace.final_message)
            emit("verified", summary=trace.final_message, healed_count=int(trace.corrections > 0))
            return
    except Exception as exc:
        phase("failed", f"Review unavailable ({type(exc).__name__})")
    trace.status, trace.verified = "review_required", False
    trace.final_message = ("Result not verified. Undo is available." if trace.undo_token else
                           "Result not verified. Review the app and use its Undo if appropriate.")
    phase("failed", trace.final_message)
    emit("needs_undo", reason=trace.final_message)
