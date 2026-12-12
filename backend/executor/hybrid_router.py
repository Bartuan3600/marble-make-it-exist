"""Hybrid Action Router: Tier-1 Document APIs (#150) first, Tier-2 UI-Click Executor (#160) fallback.

Routing order:
  1. Tier 1 (`document_api`): Deterministic stdlib adapters for saved Excel (.xlsx), Word (.docx),
     PDF (.pdf read-only), CSV/TSV, Markdown, and plain text files with explicit approval on writes,
     atomic save, exact read-back verification, and byte-exact Undo.
  2. Tier 2 (`ui_click`): Falls back to `LLMClickController` (UIA/AX + optional Set-of-Mark vision
     fallback #164 + `SafetyGate`) only when live app UI interaction is needed (ribbon button, open
     dialog, non-API app, locked Office file, or PDF UI action).

Unified Trace:
  Both tiers emit one JSON-serializable `HybridRunTrace` carrying PR #160's `StepTrace` list plus a
  Notice -> Recall -> Ask -> Verify -> Undo timeline mirrored into `TelemetryClient` (Langfuse #142,
  automatic no-op when keys are absent or MOCK_MODE=true).

Cross-platform (Python 3.9+, stdlib only): runs identically on macOS, Windows, and Linux.
"""
from __future__ import annotations

import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

from ..telemetry.langfuse_client import TelemetryClient
from .controller import ApproveFn, LLMClickController, ModelFn, StepTrace
from .doc_adapters import DocumentAdapterRegistry
from .drivers import UIDriver
from .models import RiskLevel, UIAction, UISnapshot
from .safety import GateDecision, SafetyGate
from .review import ExpectedState, review_result

TIER_DOCUMENT_API = "document_api"
TIER_UI_CLICK = "ui_click"


@dataclass(frozen=True)
class ActionRequest:
    goal: str
    operation: str = "auto"  # "auto" | "read" | "extract" | "append_rows" | "update_fields" | "ui_interact"
    file_path: Optional[str] = None
    rows: Tuple[Dict[str, str], ...] = ()
    fields: Dict[str, str] = field(default_factory=dict)
    sheet_or_section: Optional[str] = None
    requires_live_ui: bool = False
    allow_ui_fallback: bool = True
    dry_run: bool = False
    risk_hint: Optional[str] = None
    trace_id: Optional[str] = None
    session_id: Optional[str] = None
    expected: Optional[ExpectedState] = None

    def resolved_operation(self) -> str:
        if self.operation != "auto":
            return self.operation
        if self.requires_live_ui:
            return "ui_interact"
        if self.rows:
            return "append_rows"
        if self.fields:
            return "update_fields"
        if self.file_path:
            return "read"
        return "ui_interact"

    def is_write(self) -> bool:
        return self.resolved_operation() in ("append_rows", "update_fields")


@dataclass(frozen=True)
class RouteDecision:
    tier: str  # "document_api" | "ui_click"
    reason: str
    adapter_format: Optional[str] = None
    fallback_from_tier1: bool = False


@dataclass
class TimelineEntry:
    phase: str  # "notice" | "recall" | "ask" | "verify" | "undo"
    status: str  # "ok" | "pending" | "approved" | "declined" | "blocked" | "failed"
    detail: str
    tier: str
    ts_ms: int = field(default_factory=lambda: int(time.time() * 1000))


@dataclass
class HybridRunTrace:
    """Unified JSON trace across Tier-1 Document APIs and Tier-2 UI-Click Executor."""

    goal: str
    tier: str
    route_reason: str
    status: str = "running"  # done | needs_approval | declined | blocked | failed | undone | max_steps | error
    final_message: str = ""
    dry_run: bool = False
    trace_id: Optional[str] = None
    undo_token: Optional[str] = None
    before_hash: str = ""
    after_hash: str = ""
    verified: bool = False
    fallback_from_tier1: bool = False
    extracted_data: Optional[Dict[str, Any]] = None
    steps: List[StepTrace] = field(default_factory=list)
    timeline: List[TimelineEntry] = field(default_factory=list)
    corrections: int = 0
    final_frame_hash: str = ""
    review_events: List[Dict[str, Any]] = field(default_factory=list)

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


DocumentApproveFn = Callable[[ActionRequest, GateDecision], bool]


class HybridActionRouter:
    """Selects Tier-1 Document APIs first and falls back to Tier-2 LLMClickController only when needed."""

    def __init__(
        self,
        *,
        documents: Optional[DocumentAdapterRegistry] = None,
        driver: Optional[UIDriver] = None,
        model_fn: Optional[ModelFn] = None,
        gate: Optional[SafetyGate] = None,
        telemetry: Optional[TelemetryClient] = None,
        on_review: Optional[Callable[[dict], None]] = None,
    ) -> None:
        self.documents = documents or DocumentAdapterRegistry()
        self.driver = driver
        self.model_fn = model_fn
        self.gate = gate or SafetyGate()
        self.telemetry = telemetry or TelemetryClient()
        self.on_review = on_review
        self._traces_by_undo: Dict[str, HybridRunTrace] = {}

    # ------------------------------------------------------------------ routing policy
    def decide_route(self, request: ActionRequest) -> RouteDecision:
        op = request.resolved_operation()
        if request.requires_live_ui or op == "ui_interact":
            return RouteDecision(TIER_UI_CLICK, "live app UI interaction requested")

        if not request.file_path:
            return RouteDecision(TIER_UI_CLICK, "no document path provided; using UI-click executor")

        path = Path(request.file_path)
        ext = path.suffix.lower()

        if op in ("read", "extract"):
            if self.documents.supports_read(request.file_path) and path.exists():
                return RouteDecision(TIER_DOCUMENT_API, f"deterministic Tier-1 read adapter for {ext}", ext.lstrip("."))
            return RouteDecision(
                TIER_UI_CLICK,
                f"no Tier-1 read adapter available for {path.name!r}; falling back to UI-click executor",
                fallback_from_tier1=True,
            )

        # Write / update path
        if not self.documents.supports_write(request.file_path):
            return RouteDecision(
                TIER_UI_CLICK,
                f"{ext or 'file'} is read-only or unsupported for Tier-1 writes; falling back to UI-click executor",
                fallback_from_tier1=True,
            )

        if not path.exists():
            return RouteDecision(
                TIER_UI_CLICK,
                f"target file {path.name!r} not found on disk; falling back to UI-click executor",
                fallback_from_tier1=True,
            )

        lock_name = self.documents.is_locked(request.file_path)
        if lock_name:
            if request.allow_ui_fallback:
                return RouteDecision(
                    TIER_UI_CLICK,
                    f"document is open in another app (lock {lock_name}); falling back to UI-click executor",
                    fallback_from_tier1=True,
                )
            return RouteDecision(
                TIER_DOCUMENT_API,
                f"document locked by {lock_name} (UI fallback disabled)",
                ext.lstrip("."),
            )

        return RouteDecision(TIER_DOCUMENT_API, f"deterministic Tier-1 write adapter for {ext}", ext.lstrip("."))

    # ------------------------------------------------------------------ main entry
    def run(
        self,
        request: ActionRequest,
        *,
        approve_fn: Optional[ApproveFn] = None,
        doc_approve_fn: Optional[DocumentApproveFn] = None,
    ) -> HybridRunTrace:
        route = self.decide_route(request)
        trace = HybridRunTrace(
            goal=request.goal,
            tier=route.tier,
            route_reason=route.reason,
            dry_run=request.dry_run,
            fallback_from_tier1=route.fallback_from_tier1,
        )
        tid = self._record_phase(trace, "notice", "ok", f"Observed goal: {request.goal}", request)
        trace.trace_id = tid
        self._record_phase(trace, "recall", "ok", f"Selected {route.tier}: {route.reason}", request)

        if route.tier == TIER_DOCUMENT_API:
            self._run_tier1(request, route, trace, approve_fn=approve_fn, doc_approve_fn=doc_approve_fn)
        elif route.fallback_from_tier1 and not request.allow_ui_fallback:
            trace.status, trace.final_message = "blocked", "UI fallback disabled"
        else:
            self._run_tier2(request, trace, approve_fn=approve_fn)
        if trace.status == "done" and not request.dry_run:
            review_result(self, request, trace, approve_fn)
        self._score_verified(trace, trace.verified)
        return trace

    # ------------------------------------------------------------------ Tier 1: Document APIs (#150)
    def _run_tier1(
        self,
        request: ActionRequest,
        route: RouteDecision,
        trace: HybridRunTrace,
        *,
        approve_fn: Optional[ApproveFn],
        doc_approve_fn: Optional[DocumentApproveFn],
    ) -> HybridRunTrace:
        assert request.file_path is not None
        op = request.resolved_operation()
        file_name = Path(request.file_path).name

        # Gate check for risky goal/hint + mandatory approval on writes (#150 safety rule)
        risk_text = f"{request.goal} {request.risk_hint or ''}".strip()
        risky_term = self.gate.risky_label(risk_text)
        needs_approval = request.is_write() or risky_term is not None
        if risky_term is not None:
            decision = GateDecision(RiskLevel.REVIEW, f"request looks destructive/external ({risky_term!r})")
        elif request.is_write():
            decision = GateDecision(RiskLevel.REVIEW, f"document write to {file_name} requires explicit approval")
        else:
            decision = GateDecision(RiskLevel.SAFE, "read-only document extraction")

        if needs_approval:
            approved = self._request_doc_approval(request, decision, approve_fn, doc_approve_fn)
            if approved is None:
                self._record_phase(trace, "ask", "pending", f"refused without approval: {decision.reason}", request)
                trace.status = "needs_approval"
                trace.final_message = f"refused without approval: {decision.reason}"
                trace.steps.append(StepTrace(
                    index=0, observed_title=file_name, observed_hash="",
                    tool_name=f"doc_{op}", tool_args={"file_path": request.file_path},
                    risk=decision.risk.value, gate_reason=decision.reason, approved=False,
                    executed=False, message=trace.final_message,
                ))
                return trace
            if not approved:
                self._record_phase(trace, "ask", "declined", f"human declined: {decision.reason}", request)
                trace.status = "declined"
                trace.final_message = f"human declined: {decision.reason}"
                trace.steps.append(StepTrace(
                    index=0, observed_title=file_name, observed_hash="",
                    tool_name=f"doc_{op}", tool_args={"file_path": request.file_path},
                    risk=decision.risk.value, gate_reason=decision.reason, approved=False,
                    executed=False, message=trace.final_message,
                ))
                return trace
            self._record_phase(trace, "ask", "approved", f"approved: {decision.reason}", request)
        else:
            self._record_phase(trace, "ask", "ok", "read-only step; no approval needed", request)

        try:
            if not request.is_write():
                read_res = self.documents.read(request.file_path, request.sheet_or_section)
                trace.before_hash = read_res.sha256
                trace.after_hash = read_res.sha256
                trace.verified = True
                trace.extracted_data = read_res.to_dict()
                trace.status = "done"
                trace.final_message = f"Extracted {read_res.format} context from {file_name}."
                trace.steps.append(StepTrace(
                    index=0, observed_title=file_name, observed_hash=read_res.sha256,
                    tool_name="doc_read", tool_args={"file_path": request.file_path},
                    risk=decision.risk.value, gate_reason=decision.reason, approved=True,
                    executed=True, after_hash=read_res.sha256, changed=False,
                    message=trace.final_message,
                ))
                self._record_phase(trace, "verify", "ok", trace.final_message, request)
                return trace

            write_res = self.documents.write(
                request.file_path,
                rows=request.rows,
                fields=request.fields,
                sheet_or_section=request.sheet_or_section,
                dry_run=request.dry_run,
            )
            trace.before_hash = write_res.before_hash
            trace.after_hash = write_res.after_hash
            trace.verified = write_res.verified
            trace.undo_token = write_res.undo_token
            trace.status = "done" if write_res.ok else "failed"
            trace.final_message = write_res.message
            trace.steps.append(StepTrace(
                index=0, observed_title=file_name, observed_hash=write_res.before_hash,
                tool_name=f"doc_{op}",
                tool_args={"file_path": request.file_path, "rows": len(request.rows), "fields": len(request.fields)},
                risk=decision.risk.value, gate_reason=decision.reason, approved=True,
                executed=not request.dry_run and write_res.ok,
                after_hash=write_res.after_hash,
                changed=write_res.after_hash != write_res.before_hash,
                message=write_res.message,
            ))
            if write_res.undo_token:
                self._traces_by_undo[write_res.undo_token] = trace
            self._record_phase(trace, "verify", "ok" if write_res.verified else "failed", write_res.message, request)
            return trace
        except PermissionError as exc:
            trace.status = "blocked"
            trace.final_message = str(exc)
            self._record_phase(trace, "verify", "blocked", trace.final_message, request)
            return trace
        except Exception as exc:
            trace.status = "failed"
            trace.final_message = f"Tier-1 document adapter error: {exc}"
            self._record_phase(trace, "verify", "failed", trace.final_message, request)
            return trace

    # ------------------------------------------------------------------ Tier 2: UI-Click Executor (#160)
    def _run_tier2(
        self,
        request: ActionRequest,
        trace: HybridRunTrace,
        *,
        approve_fn: Optional[ApproveFn],
    ) -> HybridRunTrace:
        if self.driver is None or self.model_fn is None:
            trace.status = "blocked"
            trace.final_message = "Tier-2 UI-click fallback requires a configured UIDriver and model_fn."
            self._record_phase(trace, "ask", "blocked", trace.final_message, request)
            return trace

        controller = LLMClickController(self.driver, self.model_fn, gate=self.gate)
        try:
            ui_trace = controller.run(request.goal, dry_run=request.dry_run, approve_fn=approve_fn)
        except (NotImplementedError, PermissionError) as exc:
            trace.status = "blocked"
            trace.final_message = f"UI driver unavailable on this platform: {exc}"
            self._record_phase(trace, "verify", "blocked", trace.final_message, request)
            return trace
        except Exception as exc:
            trace.status = "error"
            trace.final_message = f"UI-click executor error: {exc}"
            self._record_phase(trace, "verify", "failed", trace.final_message, request)
            return trace

        trace.steps = list(ui_trace.steps)
        trace.status = ui_trace.status
        trace.final_message = ui_trace.final_message
        if trace.steps:
            trace.before_hash = trace.steps[0].observed_hash
            last_after = next((s.after_hash for s in reversed(trace.steps) if s.after_hash), trace.before_hash)
            trace.after_hash = last_after
        trace.verified = ui_trace.status == "done" and (
            request.dry_run or any(s.changed for s in trace.steps) or bool(trace.steps)
        )

        # Map UI controller approval/gate outcomes onto the unified Ask + Verify timeline
        if ui_trace.status == "needs_approval":
            self._record_phase(trace, "ask", "pending", ui_trace.final_message, request)
        elif ui_trace.status == "declined":
            self._record_phase(trace, "ask", "declined", ui_trace.final_message, request)
        elif any(s.approved is True for s in trace.steps):
            self._record_phase(trace, "ask", "approved", "risky UI action approved by human", request)
        else:
            self._record_phase(trace, "ask", "ok", "all UI actions passed SafetyGate as safe", request)

        verify_status = "ok" if trace.verified else ("blocked" if ui_trace.status == "blocked" else "failed")
        self._record_phase(trace, "verify", verify_status, ui_trace.final_message or ui_trace.status, request)
        return trace

    # ------------------------------------------------------------------ Undo (Tier 1)
    def undo(self, undo_token: str) -> HybridRunTrace:
        ok, message, snap = self.documents.undo(undo_token)
        prior = self._traces_by_undo.get(undo_token)
        if prior is None:
            trace = HybridRunTrace(
                goal="undo",
                tier=TIER_DOCUMENT_API,
                route_reason="undo document write",
                status="undone" if ok else "failed",
                final_message=message,
                verified=ok,
            )
            self._record_phase(trace, "undo", "ok" if ok else "failed", message, None)
            return trace

        if ok:
            prior.status = "undone"
            prior.final_message = message
            prior.undo_token = None
            prior.after_hash = snap.before_hash if snap else prior.before_hash
            self._traces_by_undo.pop(undo_token, None)
        self._record_phase(prior, "undo", "ok" if ok else "failed", message, None)
        self._score_verified(prior, ok, name="undo_verified")
        return prior

    # ------------------------------------------------------------------ helpers
    @staticmethod
    def _request_doc_approval(
        request: ActionRequest,
        decision: GateDecision,
        approve_fn: Optional[ApproveFn],
        doc_approve_fn: Optional[DocumentApproveFn],
    ) -> Optional[bool]:
        if doc_approve_fn is not None:
            return bool(doc_approve_fn(request, decision))
        if approve_fn is not None:
            synthetic_action = UIAction("type", text=request.goal, reason=decision.reason)
            synthetic_snap = UISnapshot(Path(request.file_path or "").name, "DocumentAPI", 1, 1, ())
            return bool(approve_fn(synthetic_action, decision, synthetic_snap))
        return None

    def _record_phase(
        self,
        trace: HybridRunTrace,
        phase: str,
        status: str,
        detail: str,
        request: Optional[ActionRequest],
    ) -> str:
        entry = TimelineEntry(phase=phase, status=status, detail=detail, tier=trace.tier)
        trace.timeline.append(entry)
        tid = self.telemetry.record_span(
            f"hybrid.{phase}",
            {
                "tier": trace.tier,
                "phase": phase,
                "status": status,
                "fallback_from_tier1": trace.fallback_from_tier1,
                "dry_run": trace.dry_run,
            },
            trace_id=trace.trace_id or (request.trace_id if request else None),
            input={"goal": trace.goal, "file_path": request.file_path if request else None},
            output={"detail": detail},
            session_id=request.session_id if request else None,
        )
        trace.trace_id = tid
        return tid

    def _score_verified(self, trace: HybridRunTrace, ok: bool, name: str = "action_verified") -> None:
        if trace.trace_id:
            self.telemetry.record_score(trace.trace_id, name, 1.0 if ok else 0.0, comment=trace.final_message)
