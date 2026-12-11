"""Offline eval: replay labelled NoticeEvents through the recall engine.

Run: python3 -m backend.telemetry.eval_run   (exit 1 if any case is wrong)
Expected results come from Marble's traces; purchase queues are read from the
store's rollouts (expected_receipt), not hard-coded. Each case gets a
`decision_correct` score on its trace. Offline by default (MOCK_MODE=true).
"""
from __future__ import annotations

import os
import sys
from datetime import date
from typing import Any, Optional

os.environ.setdefault("MOCK_MODE", "true")

from backend.recall.engine import RecallEngine  # noqa: E402
from backend.store.playbooks import PlaybookStore  # noqa: E402
from backend.telemetry.langfuse_client import TelemetryClient  # noqa: E402

TODAY = date(2026, 12, 11)
INV204 = "Thanks for checking. We will pay this Friday, 11 December."
INV118 = "We are looking into this and expect to pay soon."
# Same facts (preferred vendor inactive + active alternative) -> ask before routing.
ASK_CASES = {"P-102", "P-104"}


def _event(**kw: Any) -> dict:
    ev = {
        "session_id": "eval", "surface": "browser", "workflow_hint": "invoice-follow-up",
        "case_id": "INV-204", "case_title": "Fern Workshop", "visible_text": INV204,
        "reply_visible": True, "idle_ms": 900, "user_typing": False,
    }
    ev.update(kw)
    return ev


def build_cases(store: Any) -> list:
    """(name, event, expected: dict, is_silence_case)."""
    cases: list = [
        ("INV-204 dated reply", _event(),
         {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-14"}, False),
        ("INV-118 vague reply",
         _event(case_id="INV-118", case_title="Alder Studio", visible_text=INV118),
         {"decision": "offer", "action_type": "draft_reminder", "confirm": True}, False),
    ]
    for ex in store.get_examples("purchase-routing"):
        cid = ex["rollout_id"]
        cases.append((
            cid + " purchase",
            _event(workflow_hint="purchase-routing", case_id=cid, case_title=cid, visible_text="",
                   reply_visible=False, facts_visible=True),
            {"decision": "ask_mid_run" if cid in ASK_CASES else "offer",
             "action_type": "route_purchase", "queue": ex["outcome"]},
            False,
        ))
    silent = {"decision": "stay_silent"}
    cases += [
        ("silent: user typing", _event(user_typing=True), silent, True),
        ("silent: idle 300 ms", _event(idle_ms=300), silent, True),
        ("silent: waved-off case", _event(waved_off_cases=["INV-204"]), silent, True),
        ("silent: reply not visible", _event(reply_visible=False), silent, True),
    ]
    return cases


def _got(p: dict) -> str:
    if p["decision"] == "stay_silent":
        return "stay_silent"
    extra = ""
    if p["action_type"] == "route_purchase":
        extra = " / " + p["what"].split("→")[-1].strip()
    elif p["ghost_fields"] and p["ghost_fields"][0]["field_id"] == "followup-date":
        extra = " / " + p["ghost_fields"][0]["value"]
    elif p["requires_send_confirmation"]:
        extra = " / confirm"
    return f"{p['decision']} / {p['action_type']}{extra}"


def _want(e: dict) -> str:
    if e["decision"] == "stay_silent":
        return "stay_silent"
    extra = ""
    if "queue" in e:
        extra = " / " + e["queue"]
    elif "followup" in e:
        extra = " / " + e["followup"]
    elif e.get("confirm"):
        extra = " / confirm"
    return f"{e['decision']} / {e['action_type']}{extra}"


def _matches(p: dict, e: dict) -> bool:
    if p["decision"] != e["decision"]:
        return False
    if e["decision"] == "stay_silent":
        return True
    if p["action_type"] != e["action_type"]:
        return False
    if "queue" in e and p["what"].split("→")[-1].strip() != e["queue"]:
        return False
    if "followup" in e:
        if not any(g["field_id"] == "followup-date" and g["value"] == e["followup"] for g in p["ghost_fields"]):
            return False
    if "confirm" in e and p["requires_send_confirmation"] is not e["confirm"]:
        return False
    return True


def main(argv: Optional[list] = None) -> int:
    store = PlaybookStore()
    telemetry = TelemetryClient()
    engine = RecallEngine(store, telemetry, today=lambda: TODAY)
    rows, correct, sil_ok, sil_total = [], 0, 0, 0
    for name, event, expected, is_silence in build_cases(store):
        proposal = engine.evaluate_notice(event)
        ok = _matches(proposal, expected)
        want, got = _want(expected), _got(proposal)
        if engine.last_trace_id:
            telemetry.record_score(engine.last_trace_id, "decision_correct", 1.0 if ok else 0.0,
                                   f"expected {want} | got {got}")
        span = next((s for s in reversed(telemetry.local_spans) if s.get("trace_id") == engine.last_trace_id), {})
        latency = (span.get("metadata") or {}).get("latency_ms")
        if latency is None:
            scores = [s for s in telemetry.local_scores
                      if s.get("trace_id") == engine.last_trace_id and s.get("name") == "preview_latency_ms"]
            latency = scores[-1]["value"] if scores else 0.0
        correct += ok
        if is_silence:
            sil_total += 1
            sil_ok += ok
        rows.append((name, want, got, "yes" if ok else "NO", f"{float(latency):.1f}"))
    head = ("case", "expected", "got", "ok", "ms")
    widths = [max(len(str(r[i])) for r in rows + [head]) for i in range(5)]
    for r in [head] + rows:
        print("  ".join(str(c).ljust(w) for c, w in zip(r, widths)))
    print(f"{correct}/{len(rows)} correct, silence precision {sil_ok}/{sil_total}")
    telemetry.flush()
    return 0 if correct == len(rows) else 1


if __name__ == "__main__":
    sys.exit(main())
