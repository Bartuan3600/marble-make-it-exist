"""Pip's judgment core: NoticeEvent -> Proposal (contracts/schemas.json).

Order of work: silence gate -> workflow rule learned from past runs -> proposal
with verbatim evidence. Code owns the gate, dates, routing and safety flags; an
optional LLM (never in MOCK_MODE) may only classify invoice replies and word
`why` / the reminder draft, and its output is validated before use.
"""
from __future__ import annotations

import json
import os
import re
import time
import uuid
from dataclasses import dataclass, field
from datetime import date
from pathlib import Path
from typing import Any, Callable, Optional

from backend.recall.dates import find_payment_date, next_workday, sentence_around, short_label
from backend.recall.llm import ReplyClassifier, default_classifier

MIN_IDLE_MS = 600
PILL_MAX = 48
PILL_KEY = " ⌥→"  # purchase: accept and run
PILL_KEY_OPEN = " ⌥↑"  # invoice: open pill, ghost fields appear, Tab/Enter accepts
INVOICE = "invoice-follow-up"
PURCHASE = "purchase-routing"
QUEUE_PURCHASING = "Purchasing"
QUEUE_VENDOR = "Vendor review"
QUEUE_BUDGET = "Budget review"
DEFAULT_QUEUES = (QUEUE_PURCHASING, QUEUE_VENDOR, QUEUE_BUDGET)
OUTCOME_FOLLOWUP = "Schedule follow-up"
OUTCOME_REMINDER = "Prepare reminder draft"

REPO_ROOT = Path(__file__).resolve().parents[2]
CASE_RECORDS = REPO_ROOT / "docs" / "marble-reference" / "upstream" / "app" / "purchase" / "cases.json"

VAGUE_RE = re.compile(
    r"\b(soon|shortly|asap|as soon as|next week|next month|in a few days|looking into|"
    r"working on it|end of (?:the )?month|in due course)\b",
    re.I,
)


def is_mock_mode() -> bool:
    return os.environ.get("MOCK_MODE", "true").lower() not in ("0", "false", "no")


def _now_ms() -> float:
    return time.perf_counter() * 1000.0


def _one_line(text: Any) -> str:
    return re.sub(r"\s+", " ", str(text or "")).strip()


def make_pill(prefix: str, case_id: str, key: str = PILL_KEY, suffix: str = "?") -> str:
    """'<prefix> <case_id>?' + key hint, clipped so it never exceeds PILL_MAX chars."""
    room = PILL_MAX - len(key) - len(suffix)
    core = f"{prefix} {case_id}".strip()
    if len(core) > room:
        core = core[: max(0, room - 1)].rstrip() + "…"
    return f"{core}{suffix}{key}"


def _confidence(support: int, evidence_bonus: float) -> float:
    """Honest, simple: more supporting past runs and on-screen facts -> higher."""
    value = 0.45 + 0.15 * min(max(support, 0), 2) + evidence_bonus
    return round(min(0.97, max(0.05, value)), 2)


@dataclass
class PurchaseFacts:
    amount: Optional[float] = None
    budget: Optional[float] = None
    preferred: Optional[str] = None
    vendors: list = field(default_factory=list)  # [(name, "active"|"inactive")]
    source: str = "none"  # screen | screen+case_record | case_record | none
    spans: dict = field(default_factory=dict)  # fact -> (start, end) in visible_text

    def complete(self) -> bool:
        return (
            self.amount is not None
            and self.budget is not None
            and bool(self.preferred)
            and any(n.lower() == self.preferred.lower() for n, _ in self.vendors)
        )


_NUM = r"(\d[\d,.]*)"
AMOUNT_RES = [
    re.compile(r"€\s*" + _NUM + r"\s*(?:is\s+)?(?:requested|total|request)", re.I),
    re.compile(r"(?:total|amount|requested|requests?)\s*(?:of|:|is)?\s*€\s*" + _NUM, re.I),
    re.compile(_NUM + r"\s*(?:€|eur)\s*(?:requested|total)", re.I),
]
BUDGET_RE = re.compile(r"budget[^\d€\n]{0,25}€?\s*" + _NUM, re.I)
_NAME = r"([A-Z][A-Za-z]+(?:\s[A-Z][A-Za-z]+)*)"
VENDOR_STATUS_RE = re.compile(_NAME + r"\s*(?::|is|-|–|—|\()\s*((?i:inactive|active))\b")
PREFERRED_RES = [
    re.compile(r"requested from\s+" + _NAME),
    re.compile(r"(?i:preferred)(?:\s+(?i:vendor|supplier))?\s*(?::|is)?\s*" + _NAME),
]
_NAME_PREFIX = re.compile(r"^(?:Preferred|Vendor|Supplier|Alternate|Alternative)\s+")


def _to_number(raw: str) -> Optional[float]:
    raw = raw.rstrip(".,")
    if re.fullmatch(r"\d{1,3}(?:\.\d{3})+", raw):  # 1.000 (European thousands)
        raw = raw.replace(".", "")
    raw = raw.replace(",", "")
    try:
        return float(raw)
    except ValueError:
        return None


def parse_purchase_facts(text: str) -> PurchaseFacts:
    """Read amount, budget, preferred vendor and vendor statuses from on-screen text."""
    facts = PurchaseFacts()
    if not text:
        return facts
    for rx in AMOUNT_RES:
        m = rx.search(text)
        if m:
            facts.amount = _to_number(m.group(1))
            facts.spans["amount"] = m.span()
            break
    m = BUDGET_RE.search(text)
    if m:
        facts.budget = _to_number(m.group(1))
        facts.spans["budget"] = m.span()
    seen = set()
    for m in VENDOR_STATUS_RE.finditer(text):
        name = _NAME_PREFIX.sub("", m.group(1)).strip()
        if name.lower() in seen:
            continue
        seen.add(name.lower())
        facts.vendors.append((name, m.group(2).lower()))
        facts.spans["vendor:" + name.lower()] = m.span()
    for rx in PREFERRED_RES:
        m = rx.search(text)
        if m:
            facts.preferred = _NAME_PREFIX.sub("", m.group(1)).strip()
            break
    if not facts.preferred and facts.vendors:
        facts.preferred = facts.vendors[0][0]  # desks list the preferred vendor first
    if facts.amount is not None or facts.budget is not None or facts.vendors:
        facts.source = "screen"
    return facts


class RecallEngine:
    """Evaluates NoticeEvent -> Proposal following contracts/schemas.json."""

    def __init__(
        self,
        store: Any,
        telemetry: Any,
        *,
        llm: Optional[ReplyClassifier] = None,
        today: Optional[Callable[[], date]] = None,
    ) -> None:
        self.store = store
        self.telemetry = telemetry
        self._llm_override = llm
        self._today = today or date.today
        self.last_trace_id: Optional[str] = None
        self._case_records: Optional[dict] = None

    # ------------------------------------------------------------------ entry
    def evaluate_notice(self, event: dict[str, Any], today: Optional[date] = None) -> dict[str, Any]:
        start = _now_ms()
        start_wall = int(time.time() * 1000)
        event = dict(event or {})
        meta: dict[str, Any] = {"llm_used": False, "llm_fallback": False}
        try:
            proposal = self._decide(event, today or self._today(), meta)
        except Exception as exc:  # the demo must not die: unexpected errors -> silence
            meta["error"] = type(exc).__name__
            proposal = self._silent(event, "internal_error")
        latency_ms = round(_now_ms() - start, 2)
        self._emit(event, proposal, meta, start_wall, latency_ms)
        return proposal

    # ------------------------------------------------------------------- gate
    def _decide(self, event: dict[str, Any], today: date, meta: dict[str, Any]) -> dict[str, Any]:
        case_id = str(event.get("case_id") or "").strip()
        waved_off = {str(c).strip() for c in (event.get("waved_off_cases") or [])}
        try:
            idle_ms = int(event.get("idle_ms") or 0)
        except (TypeError, ValueError):
            idle_ms = 0

        if event.get("user_typing"):
            return self._silent(event, "user_typing")
        if idle_ms < MIN_IDLE_MS:
            return self._silent(event, "idle_below_threshold")
        if case_id and case_id in waved_off:
            return self._silent(event, "case_waved_off")

        workflow_id = str(event.get("workflow_hint") or "unknown")
        playbook = self.store.get_playbook(workflow_id) if workflow_id != "unknown" else None
        if not playbook:
            return self._silent(event, "unknown_workflow")

        if workflow_id == INVOICE:
            reply = str(event.get("visible_text") or "")
            # Never quote a reply we cannot see.
            if not event.get("reply_visible") or not reply.strip():
                return self._silent(event, "reply_not_visible")
            return self._propose_invoice(event, playbook, reply, today, meta)

        if workflow_id == PURCHASE:
            if not event.get("facts_visible"):
                return self._silent(event, "facts_not_visible")
            return self._propose_purchase(event, playbook, meta)

        return self._silent(event, "unknown_workflow")

    # --------------------------------------------------------------- builders
    def _base(self, event: dict[str, Any], playbook: Optional[dict[str, Any]]) -> dict[str, Any]:
        version = 1
        if playbook:
            try:
                version = max(1, int(playbook.get("version", 1)))
            except (TypeError, ValueError):
                version = 1
        return {
            "proposal_id": f"prop-{uuid.uuid4().hex[:8]}",
            "decision": "stay_silent",
            "reason_silent": None,
            "workflow_id": str((playbook or {}).get("workflow_id") or event.get("workflow_hint") or "unknown"),
            "playbook_version": version,
            "case_id": str(event.get("case_id") or ""),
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

    def _silent(self, event: dict[str, Any], reason: str) -> dict[str, Any]:
        proposal = self._base(event, None)
        proposal["reason_silent"] = reason
        return proposal

    @staticmethod
    def _source_summary(playbook: dict[str, Any]) -> str:
        try:
            n = int(playbook.get("rollout_count") or len(playbook.get("rollouts") or []))
        except (TypeError, ValueError):
            n = 0
        return f"From {n} past run{'s' if n != 1 else ''}"

    # ----------------------------------------------------------- store access
    def _examples(self, workflow_id: str, playbook: dict[str, Any]) -> list:
        getter = getattr(self.store, "get_examples", None)
        if callable(getter):
            try:
                return list(getter(workflow_id) or [])
            except Exception:
                pass
        # Fallback for stores without get_examples: derive outcomes from raw rollouts.
        labels = {n.get("id"): n.get("label", "") for n in playbook.get("nodes", [])}
        out = []
        for r in playbook.get("rollouts", []) or []:
            outcome = ""
            receipt = r.get("expected_receipt") or ""
            if "→" in receipt:
                outcome = receipt.split("→", 1)[1].strip()
            elif r.get("events"):
                outcome = labels.get(r["events"][-1].get("node_id"), "")
            out.append({
                "rollout_id": r.get("rollout_id", ""),
                "case_label": r.get("rollout_id", ""),
                "outcome": outcome,
                "operator_feedback": r.get("operator_feedback") or "",
                "step_labels": [],
            })
        return out

    def _example_for_case(self, workflow_id: str, case_id: str, examples: list) -> Optional[dict[str, Any]]:
        getter = getattr(self.store, "get_example_for_case", None)
        if callable(getter):
            try:
                ex = getter(workflow_id, case_id)
                if ex:
                    return ex
            except Exception:
                pass
        for ex in examples:
            if ex.get("rollout_id") == case_id or str(ex.get("case_label", "")).startswith(case_id):
                return ex
        return None

    def _case_record(self, case_id: str) -> Optional[dict[str, Any]]:
        if self._case_records is None:
            try:
                rows = json.loads(CASE_RECORDS.read_text(encoding="utf-8"))
                self._case_records = {str(r.get("id")): r for r in rows}
            except Exception:
                self._case_records = {}
        return self._case_records.get(case_id)

    # ---------------------------------------------------------------- invoice
    def _propose_invoice(
        self, event: dict[str, Any], playbook: dict[str, Any], reply: str, today: date, meta: dict[str, Any]
    ) -> dict[str, Any]:
        case_id = str(event.get("case_id") or "")
        case_title = _one_line(event.get("case_title")) or case_id
        examples = self._examples(INVOICE, playbook)

        # Deterministic reading of the reply (always computed; it also checks the model).
        match = find_payment_date(reply, today)
        llm_out = self._ask_llm(reply, case_id, case_title, meta)

        pay_date: Optional[date] = None
        date_kind = "none"
        evidence = ""
        why: Optional[str] = None
        draft: Optional[str] = None
        if llm_out is not None and llm_out["names_concrete_date"]:
            m2 = find_payment_date(llm_out["evidence_sentence"], today) or match
            if m2 is None:  # model says "date" but code cannot compute one -> do not trust it
                meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason="model_date_not_parseable")
                llm_out = None
            else:
                pay_date, date_kind = m2.value, m2.kind
        if llm_out is not None:
            evidence = llm_out["evidence_sentence"]
            why, draft = llm_out["why"], llm_out["reminder_draft"]
            if not llm_out["names_concrete_date"] and match is not None:
                meta["llm_overrode_parser"] = True  # safe direction: draft, confirm before send
        else:
            if match is not None:
                pay_date, date_kind = match.value, match.kind
                evidence = sentence_around(reply, match.start, match.end)
            else:
                cue = VAGUE_RE.search(reply) or re.search(r"\bpa(?:y|id|yment)\b", reply, re.I)
                evidence = sentence_around(reply, cue.start(), cue.end()) if cue else sentence_around(reply, 0, 0)
        meta["rule"] = "concrete_date->followup" if pay_date else "vague_reply->reminder_draft"

        p = self._base(event, playbook)
        p["source_summary"] = self._source_summary(playbook)
        p["evidence_quote"] = evidence
        if pay_date is not None:
            followup = next_workday(pay_date)
            support = sum(1 for e in examples if "follow" in str(e.get("outcome", "")).lower())
            p.update(
                decision="offer",
                action_type="schedule_followup",
                pill_text=make_pill("Follow up", case_id, PILL_KEY_OPEN),
                what=f"Schedule follow-up: {short_label(followup)}",
                why=why or f"Reply names a payment date ({short_label(pay_date)}) → follow up next workday",
                confidence=_confidence(support, 0.2 if date_kind in ("explicit", "iso") else 0.1),
                ghost_fields=[{"field_id": "followup-date", "label": "Follow-up date", "value": followup.isoformat()}],
                requires_send_confirmation=False,
                alternatives=[OUTCOME_REMINDER],
            )
            meta["payment_date"] = pay_date.isoformat()
            meta["followup_date"] = followup.isoformat()
        else:
            support = sum(1 for e in examples if "reminder" in str(e.get("outcome", "")).lower())
            body = draft or (
                f"Hi {case_title},\n\nThanks for your reply about {case_id}. Could you let us know "
                f"the exact date the payment will be made, so we can note it on our side?\n\nBest regards"
            )
            p.update(
                decision="offer",
                action_type="draft_reminder",
                pill_text=make_pill("Draft reminder", case_id, PILL_KEY_OPEN),
                what=f"Reminder draft to {case_title}",
                why=why or "Reply gives no firm payment date → reminder draft",
                confidence=_confidence(support, 0.2 if VAGUE_RE.search(reply) else 0.1),
                ghost_fields=[{"field_id": "reminder-draft", "label": "Reminder draft", "value": body}],
                requires_send_confirmation=True,
                alternatives=[OUTCOME_FOLLOWUP],
            )
            p["source_summary"] += " · Draft only, not sent"
        return p

    def _ask_llm(self, reply: str, case_id: str, case_title: str, meta: dict[str, Any]) -> Optional[dict[str, Any]]:
        llm = self._llm_override if self._llm_override is not None else default_classifier(is_mock_mode())
        if llm is None:
            return None
        for key in ("model", "base_is_default"):
            value = getattr(llm, key, None)
            if value is not None:
                meta["llm_" + key] = value
        try:
            out = self._validate_llm(llm(reply=reply, case_id=case_id, case_title=case_title), reply, case_id)
        except Exception as exc:  # timeout, HTTP error, bad JSON ...
            meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason=type(exc).__name__)
            return None
        if isinstance(out, str):
            meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason=out)
            return None
        meta["llm_used"] = True
        return out

    @staticmethod
    def _validate_llm(raw: Any, reply: str, case_id: str) -> Any:
        """Return a cleaned dict, or a short reason string when the output is unusable."""
        if not isinstance(raw, dict):
            return "not_an_object"
        names = raw.get("names_concrete_date")
        if not isinstance(names, bool):
            return "bad_names_concrete_date"
        sentence = raw.get("evidence_sentence")
        if not isinstance(sentence, str) or not sentence.strip():
            return "empty_quote"
        sentence = sentence.strip()
        if sentence not in reply:
            return "quote_not_in_reply"
        why = _one_line(raw.get("why"))
        if not why or len(why) > 120:
            return "bad_why"
        draft = str(raw.get("reminder_draft") or "").strip()
        if not draft or (case_id and case_id not in draft) or len(draft) > 800:
            return "bad_draft"
        return {"names_concrete_date": names, "evidence_sentence": sentence, "why": why, "reminder_draft": draft}

    # --------------------------------------------------------------- purchase
    def _propose_purchase(self, event: dict[str, Any], playbook: dict[str, Any], meta: dict[str, Any]) -> dict[str, Any]:
        case_id = str(event.get("case_id") or "")
        text = str(event.get("visible_text") or "")
        examples = self._examples(PURCHASE, playbook)
        facts = parse_purchase_facts(text)

        if not facts.complete():
            ex = self._example_for_case(PURCHASE, case_id, examples) or {}
            record = ex.get("facts") if isinstance(ex.get("facts"), dict) else self._case_record(case_id)
            if record:
                facts = self._merge_record(facts, record)

        queues = list(dict.fromkeys([*DEFAULT_QUEUES, *[str(e["outcome"]) for e in examples if e.get("outcome")]]))
        p = self._base(event, playbook)
        p["source_summary"] = self._source_summary(playbook)
        p["action_type"] = "route_purchase"

        if facts.complete():
            over_budget = facts.amount > facts.budget
            pref = facts.preferred.lower()
            pref_status = next((s for n, s in facts.vendors if n.lower() == pref), None)
            inactive = pref_status == "inactive"
            alt_active = any(s == "active" for n, s in facts.vendors if n.lower() != pref)
            if over_budget:
                queue, situation, quote_key = QUEUE_BUDGET, {"budget", "exceeds"}, "budget"
            elif inactive:
                queue = QUEUE_VENDOR
                situation = {"alternative", "switch"} if alt_active else {"inactive", "substituting"}
                quote_key = "vendor:" + pref
            else:
                queue, situation, quote_key = QUEUE_PURCHASING, {"within", "active"}, "vendor:" + pref
            # The tempting wrong answer (switch to the active alternative) exists -> ask.
            decision = "ask_mid_run" if (inactive and alt_active and not over_budget) else "offer"
            evidence = None
            if facts.source.startswith("screen") and quote_key in facts.spans:
                s, e = facts.spans[quote_key]
                evidence = sentence_around(text, s, e)
            bonus = {"screen": 0.2, "screen+case_record": 0.1}.get(facts.source, 0.05)
            meta.update(
                facts_source=facts.source,
                amount=facts.amount,
                budget=facts.budget,
                preferred_status=pref_status,
                active_alternative=alt_active,
            )
        else:
            ex = self._example_for_case(PURCHASE, case_id, examples)
            if not ex or not ex.get("outcome"):
                meta["facts_source"] = "none"
                return self._silent(event, "facts_not_visible")  # flag, don't invent
            queue, situation, evidence, decision, bonus = str(ex["outcome"]), set(), None, "offer", 0.0
            meta["facts_source"] = "recorded_outcome"

        matching = [e for e in examples if str(e.get("outcome", "")).lower() == queue.lower()]
        feedback = ""
        if matching:
            best = max(
                matching,
                key=lambda e: sum(w in str(e.get("operator_feedback", "")).lower() for w in situation),
            )
            feedback = _one_line(best.get("operator_feedback"))
        meta["rule"] = f"purchase->{queue}"

        pill = (
            make_pill("Route", f"{case_id} to {queue}")
            if queue == QUEUE_PURCHASING
            else make_pill(f"{queue} for", case_id)
        )
        p.update(
            decision=decision,
            pill_text=pill,
            what=f"Route {case_id} → {queue}",
            why=f'Past run: "{feedback}"' if feedback else f"Matches the {queue} rule from past runs",
            evidence_quote=evidence,
            confidence=_confidence(len(matching), bonus),
            alternatives=[q for q in queues if q.lower() != queue.lower()],
        )
        return p

    @staticmethod
    def _merge_record(facts: PurchaseFacts, record: dict[str, Any]) -> PurchaseFacts:
        had_screen = facts.source == "screen"
        if facts.amount is None and record.get("total") is not None:
            facts.amount = float(record["total"])
        if facts.budget is None and record.get("budget") is not None:
            facts.budget = float(record["budget"])
        if record.get("preferred") and (
            not facts.preferred or facts.preferred.lower() not in {n.lower() for n, _ in facts.vendors}
        ):
            facts.preferred = str(record["preferred"])
        known = {n.lower() for n, _ in facts.vendors}
        for v in record.get("vendors") or []:
            name = str(v.get("name", ""))
            if name and name.lower() not in known:
                facts.vendors.append((name, str(v.get("status", "")).lower()))
        facts.source = "screen+case_record" if had_screen else "case_record"
        return facts

    # -------------------------------------------------------------- telemetry
    def _emit(
        self, event: dict[str, Any], proposal: dict[str, Any], meta: dict[str, Any], start_wall: int, latency_ms: float
    ) -> None:
        span_input = {k: v for k, v in event.items() if k != "screenshot_b64"}
        metadata = {
            "workflow_id": proposal.get("workflow_id"),
            "case_id": proposal.get("case_id"),
            "decision": proposal.get("decision"),
            "action_type": proposal.get("action_type"),
            "reason_silent": proposal.get("reason_silent"),
            "mock_mode": is_mock_mode(),
            **meta,
        }
        trace_id = None
        try:
            try:
                trace_id = self.telemetry.record_span(
                    "notice_recall",
                    metadata,
                    input=span_input,
                    output=proposal,
                    start_ms=start_wall,
                    end_ms=start_wall + int(round(latency_ms)),
                    session_id=event.get("session_id"),
                )
            except TypeError:  # older telemetry without keyword arguments
                trace_id = self.telemetry.record_span("notice_recall", metadata)
        except Exception:
            trace_id = None
        self.last_trace_id = trace_id
        record_score = getattr(self.telemetry, "record_score", None)
        if not trace_id or not callable(record_score):
            return
        for name, value, comment in self._scores(event, proposal, latency_ms):
            try:
                record_score(trace_id, name, value, comment)
            except Exception:
                pass

    @staticmethod
    def _scores(event: dict[str, Any], proposal: dict[str, Any], latency_ms: float) -> list:
        """Independent re-check of the gate on the raw event (a regression guard, not a copy)."""
        try:
            idle = int(event.get("idle_ms") or 0)
        except (TypeError, ValueError):
            idle = 0
        silent = proposal.get("decision") == "stay_silent"
        must_be_silent = bool(event.get("user_typing")) or idle < MIN_IDLE_MS
        timing_ok = silent if must_be_silent else True
        scores = [(
            "timing_precision",
            1.0 if timing_ok else 0.0,
            "silent while typing/idle<600ms" if must_be_silent else "user idle, offer allowed",
        )]
        waved = {str(c).strip() for c in (event.get("waved_off_cases") or [])}
        if waved:
            case_waved = str(event.get("case_id") or "").strip() in waved
            ok = silent if case_waved else True
            scores.append(
                ("waveoff_respected", 1.0 if ok else 0.0, "waved-off case" if case_waved else "case not waved off")
            )
        scores.append(("preview_latency_ms", float(latency_ms), None))
        return scores
