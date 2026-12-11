"""Offline eval: replay every routine card example plus the silence gate through the engine.

Run: python3 -m backend.telemetry.eval_run   (exit 1 if any case is wrong)
Cases come from the cards' `examples` (backend/recall/routines/*.json), so a new
example or a new card is evaluated without touching this file. Each case gets a
`decision_correct` score on its trace. Offline by default (MOCK_MODE=true, no keys).
"""
from __future__ import annotations

import os
import sys
from typing import Any, Optional

os.environ.setdefault("MOCK_MODE", "true")

from backend.recall import cards as cardlib  # noqa: E402
from backend.recall.engine import RecallEngine  # noqa: E402
from backend.store.playbooks import PlaybookStore  # noqa: E402
from backend.telemetry.langfuse_client import TelemetryClient  # noqa: E402

TODAY = cardlib.EXAMPLE_TODAY
INV204 = "Thanks for checking. We will pay this Friday, 11 December."


def _event(**kw: Any) -> dict:
    ev = {
        "session_id": "eval-gate", "surface": "browser", "workflow_hint": "invoice-follow-up",
        "case_id": "INV-204", "case_title": "Fern Workshop", "visible_text": INV204,
        "reply_visible": True, "idle_ms": 900, "user_typing": False,
    }
    ev.update(kw)
    return ev


def build_cases(engine: RecallEngine) -> list:
    """(name, event, today, expected: dict, is_silence_case)."""
    cases: list = []
    for card, opt, ex, i in cardlib.iter_examples(engine.cards):
        want = cardlib.expected_outcome(card, ex)
        name = f"{card['id']}:{opt['id']} {ex.get('case_id') or i}"
        cases.append((name, cardlib.example_event(card, ex, i), cardlib.example_today(ex), want,
                      want["decision"] == "stay_silent"))
    silent = {"decision": "stay_silent"}
    cases += [
        ("gate: user typing", _event(user_typing=True), TODAY, {**silent, "reason": "user_typing"}, True),
        ("gate: idle 300 ms", _event(idle_ms=300), TODAY, {**silent, "reason": "idle_below_threshold"}, True),
        ("gate: waved-off case", _event(waved_off_cases=["INV-204"]), TODAY, {**silent, "reason": "case_waved_off"},
         True),
        ("gate: reply not visible", _event(reply_visible=False), TODAY, {**silent, "reason": "reply_not_visible"},
         True),
        ("gate: desktop screenshot only", _event(surface="desktop", workflow_hint="unknown", visible_text="",
                                                 screenshot_b64="AAAA"), TODAY,
         {**silent, "reason": "no_readable_text"}, True),
    ]
    return cases


def _got(p: dict, meta: dict) -> str:
    if p["decision"] == "stay_silent":
        return f"stay_silent ({p['reason_silent']})"
    extra = ""
    if p["action_type"] == "route_purchase":
        extra = " / " + p["what"].split("→")[-1].strip()
    elif p["ghost_fields"] and p["ghost_fields"][0]["field_id"] == "followup-date":
        extra = " / " + p["ghost_fields"][0]["value"]
    elif p["requires_send_confirmation"]:
        extra = " / confirm"
    if meta.get("tier") == "unsure":
        extra += " (question)"
    return f"{p['decision']} / {p['action_type']}{extra}"


def _want(e: dict) -> str:
    if e["decision"] == "stay_silent":
        return f"stay_silent ({e.get('reason') or 'any'})"
    extra = ""
    if "queue" in e:
        extra = " / " + e["queue"]
    elif "followup" in e:
        extra = " / " + e["followup"]
    elif e.get("confirm"):
        extra = " / confirm"
    if e.get("tier") == "unsure":
        extra += " (question)"
    return f"{e['decision']} / {e['action_type']}{extra}"


def matches(p: dict, meta: dict, e: dict) -> bool:
    if p["decision"] != e["decision"]:
        return False
    if "option" in e and meta.get("option_id") != e["option"]:
        return False
    if e["decision"] == "stay_silent":
        return not e.get("reason") or p["reason_silent"] == e["reason"]
    if p["action_type"] != e["action_type"]:
        return False
    if "queue" in e and p["what"].split("→")[-1].strip() != e["queue"]:
        return False
    if "followup" in e:
        if not any(g["field_id"] == "followup-date" and g["value"] == e["followup"] for g in p["ghost_fields"]):
            return False
    if "confirm" in e and p["requires_send_confirmation"] is not e["confirm"]:
        return False
    if "tier" in e and meta.get("tier") != e["tier"]:
        return False
    return True


def main(argv: Optional[list] = None) -> int:
    store = PlaybookStore()
    telemetry = TelemetryClient()
    engine = RecallEngine(store, telemetry, today=lambda: TODAY)
    rows, correct, sil_ok, sil_total = [], 0, 0, 0
    for name, event, today, expected, is_silence in build_cases(engine):
        proposal = engine.evaluate_notice(event, today)
        meta = engine.last_meta
        ok = matches(proposal, meta, expected)
        want, got = _want(expected), _got(proposal, meta)
        if engine.last_trace_id:
            telemetry.record_score(engine.last_trace_id, "decision_correct", 1.0 if ok else 0.0,
                                   f"expected {want} | got {got}")
        correct += ok
        if is_silence:
            sil_total += 1
            sil_ok += ok
        rows.append((name, want, got, "yes" if ok else "NO", f"{float(meta.get('latency_ms') or 0.0):.1f}"))
    head = ("case", "expected", "got", "ok", "ms")
    widths = [max(len(str(r[i])) for r in rows + [head]) for i in range(5)]
    for r in [head] + rows:
        print("  ".join(str(c).ljust(w) for c, w in zip(r, widths)))
    print(f"{correct}/{len(rows)} correct, silence precision {sil_ok}/{sil_total}")
    if engine.card_errors:
        print("card errors (skipped):", *engine.card_errors, sep="\n  ")
    telemetry.flush()
    return 0 if correct == len(rows) and not engine.card_errors else 1


if __name__ == "__main__":
    sys.exit(main())
