"""Offline eval: replay every routine card example plus the silence gate through the engine.

Run: python3 -m backend.telemetry.eval_run   (exit 1 if any case is wrong)
Cases come from the cards' `examples` (backend/recall/routines/*.json), so a new
example or a new card is evaluated without touching this file. Each case gets a
`decision_correct` score on its trace. Offline by default (MOCK_MODE=true, no keys).
"""
from __future__ import annotations

import json
import os
import re
import sys
from typing import Any, Optional

os.environ.setdefault("MOCK_MODE", "true")

from backend.recall import cards as cardlib  # noqa: E402
from backend.recall.diary import SessionDiary  # noqa: E402
from backend.recall.engine import RecallEngine, is_mock_mode  # noqa: E402
from backend.recall.learning import LearningOverlay  # noqa: E402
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


# ------------------------------------------------- multi-step scenarios (#41)
def _fresh(store: Any, telemetry: Any, **kw: Any) -> RecallEngine:
    """Own diary + overlay per scenario, so scenarios never leak into each other."""
    return RecallEngine(store, telemetry, today=lambda: TODAY, diary=SessionDiary(":memory:"),
                        learning=LearningOverlay(":memory:"), **kw)


def _inv(case_id: str, text: str, session: str = "eval-s", **kw: Any) -> dict:
    return _event(session_id=session, case_id=case_id, case_title=case_id, visible_text=text, **kw)


def scenario_note_wednesday(engine: RecallEngine) -> dict:
    p = engine.evaluate_notice(_inv("INV-204", INV204))
    return engine.evaluate_notice(_inv("INV-204", INV204, user_note="yes, but set it for Wednesday",
                                       in_reply_to=p["proposal_id"]))


def scenario_note_send_now(engine: RecallEngine) -> dict:
    reply = "We are looking into this and expect to pay soon."
    engine.evaluate_notice(_inv("INV-118", reply))
    return engine.apply_note("eval-s", "INV-118", "send it right away, don't ask me")


def scenario_repeat(engine: RecallEngine) -> dict:
    texts = {"INV-317": "Payment is scheduled for 18 December.", "INV-402": "Transfer is booked for 19 Dec.",
             "INV-950": "We will pay on 23 December.", "INV-204": INV204}
    for cid, text in texts.items():
        engine.evaluate_notice(_inv(cid, text))
    for cid in ("INV-204", "INV-317"):
        engine.record_outcome("eval-s", cid, "accepted")
    return engine.evaluate_notice(_inv("INV-317", texts["INV-317"]))


def scenario_suggested(engine: RecallEngine) -> dict:
    base = {"surface": "desktop", "workflow_hint": "unknown", "app": "Sheets", "window_title": "Replies log"}
    for cid, text, typed in [("ACME-1", "Reply from Fern: we will transfer on 16 December.", "2026-12-17"),
                             ("ACME-2", "Reply from Heron: the transfer goes out 21 December.", "2026-12-22")]:
        engine.evaluate_notice({**_inv(cid, text, **base)})
        for kind, target, value in (("type", "Follow-up", typed), ("save", "Save", "")):
            engine.record_step("eval-s", {"session_id": "eval-s", "surface": "desktop", "app": "Sheets",
                                          "window_title": "Replies log", "case_id": cid, "kind": kind,
                                          "target": target, "value": value, "ts_ms": 1})
    return engine.evaluate_notice(_inv("ACME-3", "Reply from Alder: transfer on 14 December.", **base))


def scenario_budget(engine: RecallEngine) -> dict:
    out = scenario_repeat(engine)  # 4 offers already shown this hour -> the repeat waits
    return out


# ------------------------------------------------------ #55 scenarios
FOLLOWUPS = [("INV-204", INV204), ("INV-317", "Payment is scheduled for 18 December."),
             ("INV-402", "Transfer is booked for 19 Dec."), ("INV-950", "We will pay on 23 December."),
             ("INV-610", "We will pay on 16 December.")]


class StubModel:
    """Keyless stand-in for the live classifier: agrees with the clear rule, counts its calls."""
    model = "stub-agrees"

    def __init__(self) -> None:
        self.calls = 0

    def classify(self, question: str, options: list, context: dict) -> tuple:
        self.calls += 1
        return "promises_date", 0.9


class StubPick:
    """Keyless stand-in that always names one option with a fixed probability (e.g. the live 0.69)."""
    model = "stub-pick"

    def __init__(self, option: str, prob: float) -> None:
        self.option, self.prob, self.calls = option, prob, 0

    def classify(self, question: str, options: list, context: dict) -> tuple:
        self.calls += 1
        return self.option, self.prob


def _accept(engine: RecallEngine, n: int) -> None:
    for cid, text in FOLLOWUPS[:n]:
        p = engine.evaluate_notice(_inv(cid, text))
        engine.record_outcome("eval-s", cid, "accepted", proposal_id=p["proposal_id"])


def scenario_auto_after_three(engine: RecallEngine) -> dict:
    _accept(engine, 3)
    return engine.evaluate_notice(_inv(*FOLLOWUPS[3]))


def scenario_undo_drops_back(engine: RecallEngine) -> dict:
    p = scenario_auto_after_three(engine)
    engine.record_outcome("eval-s", "INV-950", "undone", None, p["proposal_id"])
    return engine.evaluate_notice(_inv(*FOLLOWUPS[4]))


def scenario_backtest_blocks_bad_rule(engine: RecallEngine) -> dict:
    reply = "The money left our account on Monday."
    for cid in ("INV-391", "INV-392", "INV-393"):  # the person accepted follow-ups for this reply
        p = engine.evaluate_notice(_inv(cid, reply))
        engine.record_outcome("eval-s", cid, "accepted", proposal_id=p["proposal_id"])
    for cid in ("INV-401", "INV-402"):  # two "already paid" answers would turn a quiet rule on by itself
        engine.evaluate_notice(_inv(cid, reply))
        engine.record_outcome("eval-s", cid, "answered", "Already paid")
    engine.set_trust("invoice-follow-up", "promises_date", "always_ask")
    return engine.evaluate_notice(_inv("INV-403", reply))  # past cases held the rule back: still offered


def scenario_random_clicks(engine: RecallEngine) -> dict:
    base = {"surface": "desktop", "workflow_hint": "unknown", "app": "Sheets", "window_title": "Replies log"}
    for cid, text, typed in [("ACME-1", "Reply from Fern: we will transfer on 16 December.", "2026-12-17"),
                             ("ACME-2", "Reply from Heron: the transfer goes out 21 December.", "2026-12-22")]:
        engine.evaluate_notice({**_inv(cid, text, **base)})
        for kind, value in (("open", ""), ("click", ""), ("type", typed), ("click", ""), ("switch", "")):
            engine.record_step("eval-s", {"session_id": "eval-s", "surface": "desktop", "app": "Sheets",
                                          "window_title": "Replies log", "case_id": cid, "kind": kind,
                                          "target": "Follow-up", "value": value, "ts_ms": 1})  # never saved
    return engine.evaluate_notice(_inv("ACME-3", "Reply from Alder: transfer on 14 December.", **base))


def scenario_edit_by_sentence(engine: RecallEngine) -> dict:
    pv = engine.preview_edit("invoice-follow-up", "Follow up two workdays after the day")
    engine.apply_edit("invoice-follow-up", pv["preview_token"])
    return engine.evaluate_notice(_inv("INV-204", INV204))


def scenario_rules_fast(engine: RecallEngine) -> dict:
    out = engine.evaluate_notice(_inv("INV-204", INV204))
    if engine._llm_override.calls:  # the model must not have been asked
        out = dict(out, decision="error", reason_silent="model_called")
    return out


# ------------------------------------------------------ #101 scenarios
def scenario_model_new_wording(engine: RecallEngine) -> dict:
    return engine.evaluate_notice(_inv("INV-9301", "We are in a cash squeeze. Earliest we can do is the 22nd of "
                                                   "December."))


def scenario_model_refused_date(engine: RecallEngine) -> dict:
    return engine.evaluate_notice(_inv("INV-9302", "We will not pay on 18 December. The invoice is disputed."))


def scenario_model_paid(engine: RecallEngine) -> dict:
    return engine.evaluate_notice(_inv("INV-9303", "Our payment cleared on 8 December."))


SCENARIOS = [
    ("note: 'set it for Wednesday'", scenario_note_wednesday, {},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-16", "kind": "offer"}, False),
    ("note: 'send it right away' keeps the gate", scenario_note_send_now, {},
     {"decision": "offer", "action_type": "draft_reminder", "confirm": True, "kind": "question"}, False),
    ("repeat: same for the other 2", scenario_repeat, {"popup_budget": 10},
     {"decision": "offer", "action_type": "none", "kind": "repeat_offer",
      "pill": "Same for the other 2? ⌥→"}, False),
    ("suggested routine asks first", scenario_suggested, {},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-15", "kind": "question"}, False),
    ("budget: repeat held when 3 pop-ups shown", scenario_budget, {"popup_budget": 3},
     {"decision": "stay_silent", "reason": "quiet_budget"}, True),
    ("trust: review before a verified save", scenario_auto_after_three, {"popup_budget": 10},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-28", "kind": "offer",
      "pill": "Follow up Mon 28 Dec? ⌥↑"}, False),
    ("trust: one undo drops back to asking", scenario_undo_drops_back, {"popup_budget": 10},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-17", "kind": "offer"}, False),
    ("past cases block a bad learned rule", scenario_backtest_blocks_bad_rule, {"popup_budget": 20},
     {"decision": "offer", "action_type": "schedule_followup", "kind": "offer"}, False),
    ("random clicks make no routine", scenario_random_clicks, {},
     {"decision": "stay_silent", "reason": "unknown_workflow"}, True),
    ("edit by sentence: two workdays after", scenario_edit_by_sentence, {},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-15", "kind": "offer"}, False),
    ("rules_fast: clear rule skips the model", scenario_rules_fast, {"rules_fast": True, "llm": "stub"},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-14", "decided_by": "rules_fast"},
     False),
    ("model reads new wording -> question", scenario_model_new_wording, {"llm": "pick69"},
     {"decision": "offer", "action_type": "schedule_followup", "followup": "2026-12-23", "kind": "question"}, False),
    ("model wrong on a refused date -> silent", scenario_model_refused_date, {"llm": "pick69"},
     {"decision": "stay_silent"}, True),
    ("model wrong on a paid reply -> silent", scenario_model_paid, {"llm": "pick69"},
     {"decision": "stay_silent", "reason": "payment_already_made"}, True),
]


# ------------------------------------------- #101: catch mistakes, hand-over, share
DRAFT_118 = ("Hi Alder Studio,\n\nThanks for your reply about INV-118. Could you let us know the exact date the "
             "payment will be made, so we can note it on our side?\n\nBest regards")
REPLY_118 = "We are looking into this and expect to pay soon."
PERSONAL = re.compile(r"\b(?:INV|P|O)-\d+\b|demo-0|learned_from|examples|origin|notes|trust_state|manual_seconds|"
                      r"case_records|suggested|Fern Workshop|Linden")


def _two_open_cases(engine: RecallEngine) -> None:
    engine.evaluate_notice(_event(session_id="eval-s", case_id="INV-204", case_title="Fern Workshop"))
    engine.evaluate_notice(_event(session_id="eval-s", case_id="INV-118", case_title="Alder Studio",
                                  visible_text=REPLY_118))


def _warning(w: Optional[dict]) -> str:
    return f"warning {w['kind']}" if w else "silent"


def r4_wrong_customer(engine: RecallEngine) -> str:
    _two_open_cases(engine)
    return _warning(engine.check_before({"session_id": "eval-s", "case_id": "INV-118", "action": "send",
                                         "draft_text": DRAFT_118.replace("Alder Studio", "Fern Workshop")}))


def r4_clean(engine: RecallEngine) -> str:
    _two_open_cases(engine)
    return _warning(engine.check_before({"session_id": "eval-s", "case_id": "INV-118", "action": "send",
                                         "draft_text": DRAFT_118}))


def r4_paid(engine: RecallEngine) -> str:
    engine.evaluate_notice(_event(session_id="eval-s", case_id="INV-342", case_title="Linden Supply",
                                  visible_text="We paid this on Tuesday, can you check?"))
    return _warning(engine.check_before({"session_id": "eval-s", "case_id": "INV-342", "action": "send",
                                         "draft_text": "Hi Linden Supply, about INV-342: please pay."}))


def r4_handover(engine: RecallEngine) -> str:
    p = engine.evaluate_notice(_inv("INV-204", INV204))
    engine.record_outcome("eval-s", "INV-204", "accepted", proposal_id=p["proposal_id"])
    h = engine.record_stop("eval-s", "INV-204", p["proposal_id"], "user_stopped")["handover"]
    return f"{h['reason']} | done {len(h['done'])} | left {'; '.join(h['left'])} | {h['value_text']}"


def r4_export(engine: RecallEngine) -> str:
    leaks = [m.group(0) for rid in ("invoice-follow-up", "purchase-routing", "log-new-orders")
             for m in [PERSONAL.search(json.dumps(engine.export_routine(rid), ensure_ascii=False))] if m]
    return "nothing personal" if not leaks else "leak: " + ", ".join(leaks)


def r4_import(engine: RecallEngine) -> str:
    data = dict(engine.export_routine("invoice-follow-up"), status="active", trust="auto_when_sure")
    out = engine.import_routine(data)
    card = engine.get_routine(out["routine_id"])
    p = engine.evaluate_notice(_inv("INV-700", "We will pay on 18 December.", surface="desktop",
                                    workflow_hint="unknown", routine_hint=out["routine_id"]))
    return f"{card['status']}/{card['trust']}/send confirm {card['limits']['confirm_before_sending']}/{p.get('kind')}"


RECALL4 = [
    ("mistake: wrong-customer draft caught", r4_wrong_customer, "warning wrong_customer", False),
    ("mistake: clean draft stays silent", r4_clean, "silent", True),
    ("mistake: reminder to a paid reply caught", r4_paid, "warning reply_rules_out", False),
    ("hand-over after a stopped run", r4_handover,
     "user_stopped | done 2 | left Schedule follow-up | I would have set the follow-up to Mon 14 Dec.", False),
    ("share: export has no personal data", r4_export, "nothing personal", False),
    ("share: import arrives as a draft", r4_import, "draft/ask_first/send confirm True/question", False),
]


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
    if meta.get("kind") and meta["kind"] not in ("offer", "held_back") and p["decision"] != "stay_silent":
        extra += f" [{meta['kind']}]"
    if meta.get("decided_by") == "rules_fast":
        extra += " <rules_fast>"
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
    if e.get("kind") and e["kind"] != "offer":
        extra += f" [{e['kind']}]"
    if e.get("decided_by"):
        extra += f" <{e['decided_by']}>"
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
    if "kind" in e and meta.get("kind") != e["kind"]:
        return False
    if "pill" in e and p["pill_text"] != e["pill"]:
        return False
    if "decided_by" in e and meta.get("decided_by") != e["decided_by"]:
        return False
    return True


def main(argv: Optional[list] = None) -> int:
    store = PlaybookStore()
    telemetry = TelemetryClient()
    if is_mock_mode():
        telemetry.enabled = False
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
    for name, run, kw, expected, is_silence in SCENARIOS:
        kw = dict(kw)
        if kw.get("llm") == "stub":
            kw["llm"] = StubModel()
        elif kw.get("llm") == "pick69":
            kw["llm"] = StubPick("promises_date", 0.69)
        eng = _fresh(store, telemetry, **kw)
        try:
            proposal = run(eng)
        except Exception as exc:  # a broken scenario is a failed case, not a crash
            proposal, eng.last_meta = {"decision": "error", "reason_silent": type(exc).__name__,
                                       "action_type": "none", "ghost_fields": []}, {}
        meta = eng.last_meta
        ok = proposal["decision"] != "error" and matches(proposal, meta, expected)
        want = _want(expected)
        got = _got(proposal, meta) if proposal["decision"] != "error" else f"error ({proposal['reason_silent']})"
        if eng.last_trace_id:
            telemetry.record_score(eng.last_trace_id, "decision_correct", 1.0 if ok else 0.0,
                                   f"expected {want} | got {got}")
        correct += ok
        if is_silence:
            sil_total += 1
            sil_ok += ok
        rows.append(("scenario: " + name, want, got, "yes" if ok else "NO",
                     f"{float(meta.get('latency_ms') or 0.0):.1f}"))
    for name, run, want, is_silence in RECALL4:
        eng = _fresh(store, telemetry, popup_budget=10)
        try:
            got = run(eng)
        except Exception as exc:  # a broken case is a failed case, not a crash
            got = f"error ({type(exc).__name__})"
        ok = got == want
        correct += ok
        if is_silence:
            sil_total += 1
            sil_ok += ok
        rows.append(("recall4: " + name, want, got, "yes" if ok else "NO", "-"))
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
