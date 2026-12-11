"""Notice gate + Recall proposal generator (MOCK_MODE=true safe default)."""
from __future__ import annotations

import os
import re
import uuid
from typing import Any

from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient

MIN_IDLE_MS = 600
DAY_RE = re.compile(r"\b(monday|tuesday|wednesday|thursday|friday|\d{1,2}\s+\w+)\b", re.I)


def is_mock_mode() -> bool:
    return os.environ.get("MOCK_MODE", "true").lower() not in ("0", "false", "no")


class RecallEngine:
    """Evaluates NoticeEvent -> Proposal following contracts/schemas.json."""

    def __init__(self, store: PlaybookStore, telemetry: TelemetryClient) -> None:
        self.store = store
        self.telemetry = telemetry

    def _silent(self, event: dict[str, Any], reason: str) -> dict[str, Any]:
        proposal = {
            "proposal_id": f"prop-{uuid.uuid4().hex[:8]}",
            "decision": "stay_silent",
            "reason_silent": reason,
            "workflow_id": event.get("workflow_hint", "unknown"),
            "playbook_version": 1,
            "case_id": event.get("case_id", ""),
            "action_type": "none",
            "pill_text": "",
            "what": "",
            "why": "",
            "evidence_quote": None,
            "source_summary": "",
            "confidence": 0.0,
            "ghost_fields": [],
            "requires_send_confirmation": False,
            "alternatives": [],
        }
        self.telemetry.record_span("notice_recall", {"decision": "stay_silent", "reason": reason})
        return proposal

    def evaluate_notice(self, event: dict[str, Any]) -> dict[str, Any]:
        case_id = str(event.get("case_id", "")).strip()
        waved_off = set(event.get("waved_off_cases") or [])

        if event.get("user_typing"):
            return self._silent(event, "user_typing")
        if int(event.get("idle_ms", 0)) < MIN_IDLE_MS:
            return self._silent(event, "idle_below_threshold")
        if case_id and case_id in waved_off:
            return self._silent(event, "case_waved_off")

        workflow_id = str(event.get("workflow_hint", "unknown"))
        playbook = self.store.get_playbook(workflow_id)
        if not playbook:
            return self._silent(event, "unknown_workflow")

        if workflow_id == "invoice-follow-up":
            if not event.get("reply_visible"):
                return self._silent(event, "reply_not_visible")
            return self._propose_invoice(event, playbook)

        if workflow_id == "purchase-routing":
            if not event.get("facts_visible"):
                return self._silent(event, "facts_not_visible")
            return self._propose_purchase(event, playbook)

        return self._silent(event, "unsupported_workflow")

    def _propose_invoice(self, event: dict[str, Any], playbook: dict[str, Any]) -> dict[str, Any]:
        case_id = str(event.get("case_id", "INV-000"))
        case_title = str(event.get("case_title") or case_id)
        reply = str(event.get("visible_text") or "").strip()
        rollout_count = max(1, int(playbook.get("rollout_count", 2)))

        date_match = DAY_RE.search(reply)
        if date_match:
            followup_date = "2026-12-14"  # Next workday after Fri 11 Dec in Marble desk
            proposal = {
                "proposal_id": f"prop-{uuid.uuid4().hex[:8]}",
                "decision": "offer",
                "reason_silent": None,
                "workflow_id": "invoice-follow-up",
                "playbook_version": playbook["version"],
                "case_id": case_id,
                "action_type": "schedule_followup",
                "pill_text": f"Follow up {case_id}? ⌥↑",
                "what": f"Schedule follow-up: Mon 14 Dec ({followup_date})",
                "why": "Reply names a payment date -> follow up next workday",
                "evidence_quote": reply or "We will pay this Friday, 11 December.",
                "source_summary": f"From {rollout_count} past runs · saves ~1 min",
                "confidence": 0.93,
                "ghost_fields": [
                    {
                        "field_id": "followup-date",
                        "label": "Follow-up date",
                        "value": followup_date,
                    }
                ],
                "requires_send_confirmation": False,
                "alternatives": ["Prepare reminder draft instead"],
            }
        else:
            draft_body = (
                f"Hi {case_title},\n\n"
                f"Thanks for the update on {case_id}. Could you share the exact date you expect "
                f"payment to go through so we can note it on our end?\n\nBest regards,"
            )
            proposal = {
                "proposal_id": f"prop-{uuid.uuid4().hex[:8]}",
                "decision": "offer",
                "reason_silent": None,
                "workflow_id": "invoice-follow-up",
                "playbook_version": playbook["version"],
                "case_id": case_id,
                "action_type": "draft_reminder",
                "pill_text": f"Draft reminder {case_id}? ⌥↑",
                "what": f"Prepare polite reminder draft for {case_title}",
                "why": "Reply has no firm date -> draft reminder (confirm before sending)",
                "evidence_quote": reply or "We are looking into this and expect to pay soon.",
                "source_summary": f"From {rollout_count} past runs · draft first, confirm to send",
                "confidence": 0.90,
                "ghost_fields": [
                    {
                        "field_id": "reminder-draft",
                        "label": "Reminder draft",
                        "value": draft_body,
                    }
                ],
                "requires_send_confirmation": True,
                "alternatives": ["Schedule a follow-up date instead"],
            }

        self.telemetry.record_span(
            "notice_recall",
            {
                "workflow_id": "invoice-follow-up",
                "case_id": case_id,
                "action_type": proposal["action_type"],
                "mock_mode": is_mock_mode(),
            },
        )
        return proposal

    def _propose_purchase(self, event: dict[str, Any], playbook: dict[str, Any]) -> dict[str, Any]:
        case_id = str(event.get("case_id", "P-104"))
        visible_text = str(event.get("visible_text") or "")
        rollout_count = max(1, int(playbook.get("rollout_count", 4)))
        inactive_preferred = "inactive" in visible_text.lower() or case_id in ("P-102", "P-104")

        proposal = {
            "proposal_id": f"prop-{uuid.uuid4().hex[:8]}",
            "decision": "ask_mid_run" if inactive_preferred else "offer",
            "reason_silent": None,
            "workflow_id": "purchase-routing",
            "playbook_version": playbook["version"],
            "case_id": case_id,
            "action_type": "route_purchase",
            "pill_text": f"Vendor review {case_id}? ⌥→" if inactive_preferred else f"Route {case_id}? ⌥→",
            "what": f"Route {case_id} -> Vendor review" if inactive_preferred else f"Route {case_id} -> Purchasing",
            "why": (
                "Preferred vendor is inactive; switching vendors needs review"
                if inactive_preferred
                else "Within budget and preferred vendor is active"
            ),
            "evidence_quote": visible_text or "Preferred vendor Copper Fern is Inactive; Lunar Birch is Active.",
            "source_summary": f"From {rollout_count} past runs",
            "confidence": 0.88,
            "ghost_fields": [],
            "requires_send_confirmation": False,
            "alternatives": ["Purchasing", "Budget review"],
        }
        self.telemetry.record_span(
            "notice_recall",
            {
                "workflow_id": "purchase-routing",
                "case_id": case_id,
                "decision": proposal["decision"],
                "mock_mode": is_mock_mode(),
            },
        )
        return proposal
