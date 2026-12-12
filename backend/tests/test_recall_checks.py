"""#101 Recall 4: model-only wording (item 0), mistake-catcher, hand-over, share a routine.

Keyless: MOCK_MODE=true, stubbed model, in-memory diary and overlay.
"""
from __future__ import annotations

import json
import os
import re
import unittest
from datetime import date
from typing import Any
from unittest import mock

from backend.recall import diary as diary_mod
from backend.recall import learning as learning_mod
from backend.recall.dates import find_all_dates, find_payment_date
from backend.recall.diary import SessionDiary
from backend.recall.engine import RecallEngine
from backend.recall.learning import LearningOverlay
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient
from test_recall import CLEAN_ENV, SCHEMAS, Clock, FakeClassifier, validate

TODAY = date(2026, 12, 11)
DEC7 = date(2026, 12, 7)
SQUEEZE = "We are in a cash squeeze. Earliest we can do is the 22nd of December."


class Base(unittest.TestCase):
    def setUp(self) -> None:
        patcher = mock.patch.dict(os.environ, CLEAN_ENV)
        patcher.start()
        self.addCleanup(patcher.stop)
        diary_mod.reset_shared()
        learning_mod.reset_shared()
        self.addCleanup(diary_mod.reset_shared)
        self.addCleanup(learning_mod.reset_shared)
        self.telemetry = TelemetryClient()
        self.clock = Clock()

    def engine(self, today: date = TODAY, **kw: Any) -> RecallEngine:
        kw.setdefault("clock", self.clock)
        kw.setdefault("popup_budget", 50)
        return RecallEngine(PlaybookStore(), self.telemetry, today=lambda: today, diary=SessionDiary(":memory:"),
                            learning=LearningOverlay(":memory:"), **kw)

    def ev(self, case_id: str, text: str, session: str = "s1", **kw: Any) -> dict:
        e = {"session_id": session, "surface": "browser", "workflow_hint": "invoice-follow-up", "case_id": case_id,
             "case_title": "Customer", "visible_text": text, "reply_visible": True, "idle_ms": 900,
             "user_typing": False}
        e.update(kw)
        return e

    def run_ev(self, engine: RecallEngine, event: dict) -> dict:
        p = engine.evaluate_notice(event)
        self.assertEqual(validate(p, SCHEMAS["Proposal"]), [], p)
        return p

    def spans(self, name: str) -> list:
        return [s for s in self.telemetry.local_spans if s.get("name") == name]


# --------------------------------------------------------------- item 0
class ModelOnlyWordingTests(Base):
    def test_dates_parse_ordinals_and_implied_month(self) -> None:
        for text in ("the 22nd of December", "22nd December", "Dec 22nd", "the 22nd"):
            with self.subTest(text=text):
                self.assertEqual(find_payment_date(f"We pay on {text}.", DEC7).value, date(2026, 12, 22))
        self.assertEqual(find_payment_date("Payment will reach you on the 19th.", DEC7).value, date(2026, 12, 19))
        # Nov 1: "the 1st" could be 1 Nov or 1 Dec within 31 days -> unclear, no day
        self.assertIsNone(find_payment_date("We pay on the 1st.", date(2026, 11, 1)))
        # Feb 1: no 30th between 1 Feb and 3 Mar -> no day
        self.assertIsNone(find_payment_date("We pay on the 30th.", date(2027, 2, 1)))
        self.assertEqual(len({m.value for m in find_all_dates("We pay Friday, 11 December.", DEC7)}), 1)
        self.assertEqual(len({m.value for m in find_all_dates("Not 11 December but the 18th.", DEC7)}), 2)

    def test_model_right_without_cue_becomes_a_question(self) -> None:
        for today in (DEC7, TODAY):
            with self.subTest(today=today):
                fake = FakeClassifier("promises_date", 0.69)
                engine = self.engine(today, llm=fake)
                p = self.run_ev(engine, self.ev("INV-9301", SQUEEZE))
                self.assertEqual((p["decision"], p["kind"], p["action_type"]),
                                 ("offer", "question", "schedule_followup"))
                self.assertEqual(p["ghost_fields"][0]["value"], "2026-12-23")
                self.assertEqual(p["evidence_quote"], "Earliest we can do is the 22nd of December.")
                meta = self.spans("notice_recall")[-1]["metadata"]
                self.assertEqual((meta["model_rescue"], meta["agreement"], meta["auto_run_allowed"]),
                                 ("no_cue_in_quote", "model_only_no_cue", False))
                self.assertNotIn("model_overruled", meta)

    def test_question_accept_is_not_a_clean_trust_accept(self) -> None:
        engine = self.engine(llm=FakeClassifier("promises_date", 0.69))
        p = self.run_ev(engine, self.ev("INV-9301", SQUEEZE))
        out = engine.record_outcome("s1", "INV-9301", "accepted", proposal_id=p["proposal_id"])
        self.assertTrue(out["recorded"])
        self.assertNotIn("trust", out)
        self.assertEqual(engine.trust_states("invoice-follow-up")[0]["streak"], 0)

    def test_model_right_but_never_if_or_conflict_stays_silent(self) -> None:
        fake = FakeClassifier("promises_date", 0.69)
        for text in ("We will not pay on 18 December. The invoice is disputed.",
                     "Our payment cleared on 8 December.",
                     "Earliest we can do is the 22nd of December, maybe.",          # unclear_if of the option
                     "Earliest is the 22nd of December, if the board agrees.",       # unclear_if of the option
                     "Earliest we can do is the 22nd of December or 4 January.",     # two different days
                     "Earliest we can do is the 2nd of December.",                   # a past day
                     "Earliest we can do is the 22nd of December. Can you resend it?"):  # another option's cue
            for today in (DEC7, TODAY):
                with self.subTest(text=text, today=today):
                    p = self.run_ev(self.engine(today, llm=fake), self.ev("INV-9302", text))
                    self.assertEqual(p["decision"], "stay_silent", p)
                    self.assertFalse(p["ghost_fields"])

    def test_model_picks_date_option_but_no_date_parsed_stays_silent(self) -> None:
        fake = FakeClassifier("promises_date", 0.8)
        p = self.run_ev(self.engine(llm=fake), self.ev("INV-9303", "We are in a cash squeeze, give us time."))
        self.assertEqual(p["decision"], "stay_silent")
        self.assertEqual(self.spans("notice_recall")[-1]["metadata"]["model_overruled"], "code_check:fact:payment_date")

    def test_ordinal_with_cue_is_a_normal_offer(self) -> None:
        p = self.run_ev(self.engine(DEC7), self.ev("INV-9304", "Payment will reach you on the 19th."))
        self.assertEqual((p["decision"], p["kind"], p["ghost_fields"][0]["value"]), ("offer", "offer", "2026-12-21"))



# ------------------------------------------------------- 1. mistake-catcher
INV118 = "We are looking into this and expect to pay soon."
PIP_DRAFT_118 = ("Hi Alder Studio,\n\nThanks for your reply about INV-118. Could you let us know the exact date the "
                 "payment will be made, so we can note it on our side?\n\nBest regards")
# (event overrides, expected kind or None). The None rows are the clean cases (false-warning count).
CLEAN = [
    dict(case_id="INV-118", case_title="Alder Studio", visible_text=INV118, action="send", draft_text=PIP_DRAFT_118),
    dict(case_id="INV-204", case_title="Fern Workshop", visible_text="We will pay this Friday, 11 December.",
         action="save", values={"followup-date": "2026-12-14"}),
    dict(case_id="INV-388", case_title="Heron Print", visible_text="We have not yet paid the invoice. We will pay on "
         "18 December.", action="save", values={"followup-date": "2026-12-21"}),
    dict(case_id="INV-301", case_title="Birch Lane", visible_text="We'll settle this after our board meeting next week.",
         action="send", draft_text=PIP_DRAFT_118.replace("Alder Studio", "Birch Lane").replace("INV-118", "INV-301")),
    dict(case_id="INV-500", case_title="Oak Ltd", visible_text="Invoice INV-500, total €1,240. We pay soon.",
         action="send", draft_text="Hi Anna,\n\nAbout INV-500 (€1,240): when can you pay?\n\nBest regards"),
    dict(case_id="P-104", workflow_hint="purchase-routing", case_title="P-104",
         visible_text="€310 requested from Copper Fern. Budget €900 · Copper Fern: Inactive / Lunar Birch: Active",
         action="save", action_type="route_purchase", values={"queue": "Vendor review"}),
    dict(case_id="O-1043", workflow_hint="unknown", surface="desktop", app="Numbers", window_title="Orders",
         case_title="O-1043", visible_text="Order O-1043 | Customer: Heron Print | Item: Desk lamp | Qty: 1 | "
         "Amount: | Status: new", action="send", draft_text="Hello,\n\nOrder O-1043 in our order log is missing some "
         "details. Could you send them so we can log the order?\n\nThanks"),
    dict(case_id="INV-610", case_title="Moss Kite", visible_text="We will pay on 16 December.", action="save",
         values={"followup-date": "2026-12-17"}),
]
CAUGHT = [
    (dict(case_id="INV-118", case_title="Alder Studio", visible_text=INV118, action="send",
          draft_text=PIP_DRAFT_118.replace("Alder Studio", "Fern Workshop")), "wrong_customer"),
    (dict(case_id="INV-118", case_title="Alder Studio", visible_text=INV118, action="send",
          draft_text=PIP_DRAFT_118.replace("INV-118", "INV-204")), "wrong_case"),
    (dict(case_id="INV-204", case_title="Fern Workshop", visible_text="We will pay this Friday, 18 December.",
          action="save", values={"followup-date": "2026-12-16"}), "date_mismatch"),
    (dict(case_id="INV-204", case_title="Fern Workshop", visible_text="We will pay this Friday, 18 December.",
          action="save", values={"followup-date": "2026-12-19"}), "date_mismatch"),
    (dict(case_id="INV-204", case_title="Fern Workshop", visible_text="We will pay soon.", action="save",
          values={"followup-date": "2026-12-01"}), "date_mismatch"),
    (dict(case_id="INV-342", case_title="Linden Supply", visible_text="We paid this on Tuesday, can you check?",
          action="send", draft_text="Hi Linden Supply, about INV-342: please pay."), "reply_rules_out"),
    (dict(case_id="INV-322", case_title="Saltmarsh Co", visible_text="Can you resend the invoice? We can't find it.",
          action="send", draft_text="Hi Saltmarsh Co, about INV-322: when will you pay?"), "reply_rules_out"),
    (dict(case_id="INV-9223", case_title="Synthetic Co", visible_text="We will not pay on 18 December. The invoice is "
          "disputed.", action="save", values={"followup-date": "2026-12-21"}), "reply_rules_out"),
    (dict(case_id="INV-209", case_title="Fern Workshop", visible_text="Invoice INV-209 total €1,240. We pay soon.",
          action="send", draft_text="Hi Fern Workshop, about INV-209 for €1,300."), "amount_mismatch"),
    (dict(case_id="INV-118", case_title="Alder Studio", visible_text=INV118, action="send",
          draft_text="Hi Alder Studio, when will you pay?"), "missing_piece"),
]


class FakePointer:
    def __init__(self, answer: Any) -> None:
        self.answer, self.calls, self.context = answer, 0, None

    def point(self, context: dict) -> dict:
        self.calls += 1
        self.context = context
        return self.answer


class MistakeCatcherTests(Base):
    def setup_session(self, engine: RecallEngine, session: str = "s1") -> None:
        """Two open cases in this session, so 'Fern Workshop' is a known other customer."""
        self.run_ev(engine, self.ev("INV-204", "We will pay this Friday, 11 December.", session=session,
                                    case_title="Fern Workshop"))
        self.run_ev(engine, self.ev("INV-118", INV118, session=session, case_title="Alder Studio"))

    def check(self, engine: RecallEngine, session: str = "s1", **kw: Any) -> Any:
        ev = {"session_id": session, "workflow_hint": "invoice-follow-up", "surface": "browser"}
        ev.update(kw)
        return engine.check_before(ev)

    def test_clean_drafts_and_saves_stay_silent(self) -> None:
        engine = self.engine()
        self.setup_session(engine)
        false_warnings = [(c["case_id"], w) for c in CLEAN for w in [self.check(engine, **c)] if w is not None]
        self.assertEqual(false_warnings, [])
        meta = self.spans("mistake_check")[-1]["metadata"]
        self.assertEqual((meta["check_result"], meta["kind"]), ("clean", "check_before"))

    def test_each_mistake_is_caught_with_a_short_plain_warning(self) -> None:
        for i, (case, kind) in enumerate(CAUGHT):
            with self.subTest(kind=kind, case=case["case_id"]):
                engine = self.engine()
                self.setup_session(engine, session=f"s{i}")
                w = self.check(engine, session=f"s{i}", **case)
                self.assertIsNotNone(w, case)
                self.assertEqual(w["kind"], kind, w)
                self.assertEqual(set(w), {"kind", "message", "evidence_quote", "suggestion", "severity"})
                self.assertTrue(w["message"].endswith("."))
                self.assertLessEqual(len(w["message"]), 120)
                self.assertNotIn("_", w["message"])
                if w["evidence_quote"]:
                    self.assertLessEqual(len(w["evidence_quote"]), 160)
                    self.assertTrue(w["evidence_quote"] in case["visible_text"] or
                                    w["evidence_quote"] in case.get("draft_text", ""), w)
        engine = self.engine()
        self.setup_session(engine)
        w = self.check(engine, **CAUGHT[2][0])
        self.assertEqual((w["suggestion"], w["evidence_quote"]), ("2026-12-21", "We will pay this Friday, 18 December."))
        self.assertIn("too early", w["message"])
        w = self.check(engine, **dict(CAUGHT[3][0], case_id="INV-205"))
        self.assertEqual((w["message"], w["suggestion"]), ("Sat 19 Dec is a weekend day.", "2026-12-21"))

    def test_check_amount_preserves_currency_and_evidence(self) -> None:
        for shown, outgoing, conflict in (
            ("€1,240", "$1,240", True), ("€1,240", "1,240 USD", True),
            ("£1,240", "EUR 1,240", True), ("USD 125.50", "GBP 125.50", True),
            ("$1,240", "$1,300", True), ("£12", "£12.99", True),
            ("EUR 1,240", "1,240 €", False), ("1,240 USD", "$1,240", False),
            ("£1,240", "GBP 1240.00", False), ("€1.240,50", "€1,240.50", False),
            ("−€12.62", "€12.62", True), ("€-12,62", "-12.62 EUR", False),
        ):
            for field in ("draft", "values"):
                with self.subTest(shown=shown, outgoing=outgoing, field=field):
                    source = f"Invoice INV-209 total {shown}. We will pay soon."
                    args = dict(visible_text=source, case_id="INV-209", action="send")
                    if field == "draft":
                        args["draft_text"] = f"Following up about INV-209 for {outgoing}."
                    else:
                        args["values"] = {"amount": outgoing}
                    result = self.check(self.engine(), **args)
                    if conflict:
                        self.assertIsNotNone(result)
                        self.assertEqual(result["kind"], "amount_mismatch")
                        self.assertIn(shown, result["evidence_quote"])
                        self.assertEqual(result["suggestion"], shown)
                    else:
                        self.assertIsNone(result)

    def test_invoice_numbers_and_dates_cannot_become_amounts(self):
        for prefix in ("INV-209 ", "2026-12-11 ", "12 Dec 2026 "):
            with self.subTest(prefix=prefix):
                args = dict(visible_text=prefix + "€1,240.50", case_id="INV-209", action="save")
                self.assertIsNone(self.check(self.engine(), values={"amount": "EUR 1.240,50"}, **args))
                warning = self.check(self.engine(), values={"amount": "$1,240.50"}, **args)
                self.assertEqual(warning["suggestion"], "€1,240.50")

    def test_ambiguous_currency_does_not_guess_a_correction(self):
        self.assertIsNone(self.check(self.engine(), case_id="INV-209", action="save",
                                     visible_text="Total €1,240 or $1,240", values={"amount": "£1,240"}))

    def test_once_per_case_and_kind_and_dismissed_stays_away(self) -> None:
        engine = self.engine()
        self.setup_session(engine)
        wrong_customer = CAUGHT[0][0]
        self.assertEqual(self.check(engine, **wrong_customer)["kind"], "wrong_customer")
        self.assertIsNone(self.check(engine, **wrong_customer))  # shown once for this case
        self.assertIsNone(self.check(engine, session="s2", **wrong_customer))  # no other customer known there
        both = dict(wrong_customer, draft_text=wrong_customer["draft_text"].replace("INV-118", "INV-204"))
        self.assertEqual(self.check(engine, **both)["kind"], "wrong_case")  # another kind still shows
        self.assertEqual(engine.dismiss_warning("s1", "INV-204", "date_mismatch"), {"recorded": True})
        self.assertIsNone(self.check(engine, **CAUGHT[2][0]))  # dismissed kind: not shown
        self.assertEqual(self.spans("mistake_check")[-1]["metadata"]["check_result"], "already_shown")

    def test_send_ignores_the_quiet_budget_save_respects_it(self) -> None:
        engine = self.engine(popup_budget=0)
        w = self.check(engine, **CAUGHT[2][0])  # a save while the budget is used up: held, written down
        self.assertIsNone(w)
        self.assertIn("quiet_budget (warning date_mismatch)", [e["text"] for e in engine.diary.entries("s1")])
        before = engine.popups_last_hour("s1")
        w = self.check(engine, **dict(CAUGHT[1][0]))  # a send always shows and costs no pop-up
        self.assertEqual(w["kind"], "wrong_case")
        self.assertEqual(engine.popups_last_hour("s1"), before)
        engine = self.engine(popup_budget=3)
        self.check(engine, **CAUGHT[2][0])
        self.assertEqual(engine.popups_last_hour("s1"), 1)  # a warning on save is a pop-up

    def test_model_may_only_point_code_confirms(self) -> None:
        clean = dict(CLEAN[0], draft_text=PIP_DRAFT_118.replace("Hi Alder Studio", "Hi Pine & Co"),
                     visible_text="Customer: Alder Studio. " + INV118)
        # pointer names a name that is in the draft and not on the case -> confirmed
        pointer = FakePointer({"kind": "wrong_customer", "quote": "Pine & Co"})
        engine = self.engine(mistake_pointer=pointer)
        w = self.check(engine, **clean)
        self.assertEqual((w["kind"], w["suggestion"]), ("wrong_customer", "Alder Studio"))
        self.assertEqual(self.spans("mistake_check")[-1]["metadata"]["decided_by"], "model+code")
        self.assertEqual(pointer.context["case_id"], "INV-118")
        for answer in ({"kind": "wrong_customer", "quote": "Hi Pine & Co, please pay us"},  # not exact text
                       {"kind": "amount_mismatch", "quote": "INV-118"},                       # no amount in it
                       {"kind": "reply_rules_out", "quote": "Pine & Co"},                     # code-only kind
                       {"kind": "delete_everything", "quote": "x"}, "garbage"):
            with self.subTest(answer=answer):
                engine = self.engine(mistake_pointer=FakePointer(answer))
                self.assertIsNone(self.check(engine, **clean))
                self.assertEqual(self.spans("mistake_check")[-1]["metadata"].get("pointer", "not_confirmed"),
                                 "not_confirmed")
        engine = self.engine(mistake_pointer=FakePointer(RuntimeError("down")))
        self.assertIsNone(self.check(engine, **CLEAN[1]))

    def test_spans_carry_no_text_and_score_mistake_caught(self) -> None:
        engine = self.engine()
        self.setup_session(engine)
        self.check(engine, **CAUGHT[0][0])
        span = self.spans("mistake_check")[-1]
        blob = json.dumps(span, ensure_ascii=False)
        for secret in ("Fern Workshop", "Alder Studio", "looking into", "Thanks for your reply"):
            self.assertNotIn(secret, blob)
        scores = [s for s in self.telemetry.local_scores if s.get("name") == "mistake_caught"]
        self.assertEqual((scores[-1]["value"], scores[-1]["comment"]), (1.0, "wrong_customer"))

    def test_never_raises_and_works_without_a_routine(self) -> None:
        engine = self.engine()
        self.assertIsNone(engine.check_before({}))
        self.assertIsNone(engine.check_before({"session_id": "s", "values": "nonsense", "action": "explode"}))
        w = engine.check_before({"session_id": "s", "case_id": "AB-12", "surface": "desktop", "workflow_hint": "unknown",
                                 "visible_text": "Ticket AB-12 total €40", "action": "send",
                                 "draft_text": "About AB-99, the total is €40."})
        self.assertEqual(w["kind"], "wrong_case")

    def test_falls_back_to_the_case_text_pip_judged(self) -> None:
        engine = self.engine()
        self.setup_session(engine)
        w = engine.check_before({"session_id": "s1", "case_id": "INV-204", "action": "save",
                                 "values": {"followup-date": "2026-12-10"}})
        self.assertEqual((w["kind"], w["suggestion"]), ("date_mismatch", "2026-12-14"))


# ---------------------------------------------------------------- 2. hand-over
class HandoverTests(Base):
    def test_hand_over_after_a_failed_run(self) -> None:
        engine = self.engine()
        text = "Thanks for checking. Our CFO Dana Kim says we will pay this Friday, 11 December."
        p = self.run_ev(engine, self.ev("INV-204", text))
        engine.record_outcome("s1", "INV-204", "accepted", proposal_id=p["proposal_id"])
        out = engine.record_outcome("s1", "INV-204", "failed", "selector #date not found", p["proposal_id"])
        self.assertEqual((out["recorded"], out["reason"]), (True, "run_failed"))
        h = out["handover"]
        self.assertEqual(h["done"], ["✓ Open overdue account", "✓ Read latest customer reply"])
        self.assertEqual(h["left"], ["Schedule follow-up"])
        self.assertEqual(h["value_text"], "I would have set the follow-up to Mon 14 Dec.")
        self.assertEqual(h["reason_text"], "The run broke off before the end.")
        self.assertEqual(h["evidence_quote"], p["evidence_quote"])
        blob = " ".join(h["sentences"] + h["next"])
        self.assertNotIn("selector", blob)  # the executor's detail is never echoed
        self.assertNotIn("Dana Kim", blob.replace(h["evidence_quote"] or "", ""))
        self.assertNotRegex(blob, r"prop-|learn-|trust:")
        self.assertEqual(engine.handover("s1", "INV-204"), h)
        meta = self.spans("handover")[-1]["metadata"]
        self.assertEqual((meta["handover_reason"], meta["kind"]), ("run_failed", "record_stop"))
        self.assertNotIn("Dana", json.dumps(self.spans("handover")[-1]))

    def test_stop_enum_stays_out_of_the_contract_and_run_is_not_done(self) -> None:
        self.assertNotIn("failed", SCHEMAS["OutcomeEvent"]["properties"]["kind"]["enum"])
        self.assertNotIn("stopped", SCHEMAS["OutcomeEvent"]["properties"]["kind"]["enum"])
        engine = self.engine()
        p = self.run_ev(engine, self.ev("INV-204", "We will pay this Friday, 11 December."))
        engine.record_outcome("s1", "INV-204", "accepted", proposal_id=p["proposal_id"])
        self.assertEqual(engine.trust_states("invoice-follow-up")[0]["streak"], 1)
        out = engine.record_stop("s1", "INV-204", p["proposal_id"], "user_stopped", step_index=2)
        self.assertEqual((out["handover"]["reason"], out["handover"]["stopped_at_step"]), ("user_stopped", 2))
        self.assertEqual(engine.trust_states("invoice-follow-up")[0]["streak"], 0)  # a stop drops the streak
        self.assertEqual(engine.stats("s1")["tasks_done"], 0)
        self.assertEqual(engine.stats("s1")["stopped"], 1)
        again = self.run_ev(engine, self.ev("INV-204", "We will pay this Friday, 11 December."))
        self.assertEqual(again["decision"], "offer")  # not "already done": Pip may offer it again
        engine.record_outcome("s1", "INV-204", "stopped", None, again["proposal_id"])
        self.assertEqual(sum(1 for e in engine.diary.entries("s1") if e["kind"] == "stopped"), 2)
        engine.record_stop("s1", "INV-204", again["proposal_id"], "user_stopped")  # same proposal: logged once
        self.assertEqual(sum(1 for e in engine.diary.entries("s1") if e["kind"] == "stopped"), 2)

    def test_hand_over_when_unsure_draft_waiting_or_nothing(self) -> None:
        engine = self.engine(llm=FakeClassifier("promises_date", 0.69))
        self.run_ev(engine, self.ev("INV-9301", SQUEEZE))
        h = engine.handover("s1", "INV-9301")
        self.assertEqual((h["reason"], h["left"]), ("unsure", ["Schedule follow-up"]))
        self.assertEqual(h["value_text"], "I would have set the follow-up to Wed 23 Dec.")
        engine = self.engine()
        p = self.run_ev(engine, self.ev("INV-118", INV118))
        engine.record_outcome("s1", "INV-118", "accepted", proposal_id=p["proposal_id"])
        h = engine.handover("s1", "INV-118")
        self.assertEqual(h["reason"], "send_waiting")
        self.assertEqual(h["value_text"], "I would have used the reminder draft I showed you.")
        self.assertNotIn("Alder", " ".join(h["sentences"]))
        engine.record_outcome("s1", "INV-118", "finished", "sent", p["proposal_id"])
        h = engine.handover("s1", "INV-118")
        self.assertEqual((h["reason"], h["left"], h["finished"]), ("finished", [], True))
        self.assertEqual(engine.handover("s1", "INV-999")["sentences"], ["I have nothing started for INV-999."])
        self.assertEqual(engine.record_stop("s1", "INV-999", None, "x")["recorded"], False)

    def test_purchase_hand_over_names_the_queue(self) -> None:
        engine = self.engine()
        p = self.run_ev(engine, {"session_id": "s1", "surface": "browser", "workflow_hint": "purchase-routing",
                                 "case_id": "P-901", "case_title": "P-901", "facts_visible": True,
                                 "visible_text": "€120 requested from Moss Kite. Budget €700. Moss Kite: Active",
                                 "idle_ms": 900, "user_typing": False})
        engine.record_outcome("s1", "P-901", "accepted", proposal_id=p["proposal_id"])
        h = engine.record_stop("s1", "P-901", p["proposal_id"], "screen_changed")["handover"]
        self.assertEqual(h["value_text"], "I would have sent it to Purchasing.")
        self.assertEqual(h["reason_text"], "The screen changed while I was working.")
        self.assertIn("Read back the saved draft route", h["left"])



# ------------------------------------------------------------ 3. share a routine
from backend.recall import share as sharelib  # noqa: E402
from backend.recall.privacy import has_secret  # noqa: E402

PERSONAL = re.compile(r"\b(?:INV|P|O|ACME)-\d+\b|demo-0|learned_from|examples|origin|notes|trust_state|manual_seconds|"
                      r"case_records|Mert|Fern Workshop|Linden|Saltmarsh|suggested|operator_feedback")


class ShareTests(Base):
    def test_export_has_nothing_personal(self) -> None:
        engine = self.engine()
        for rid in ("invoice-follow-up", "purchase-routing", "log-new-orders"):
            with self.subTest(rid=rid):
                data = engine.export_routine(rid)
                blob = json.dumps(data, ensure_ascii=False)
                self.assertIsNone(PERSONAL.search(blob), PERSONAL.search(blob))
                self.assertFalse(any(has_secret(s) for s in sharelib.strings(data)))
                self.assertEqual((data["format"], data["schema_version"]), ("pip-routine", 1))
                for key in ("name", "where", "options", "limits", "words"):
                    self.assertIn(key, data)
                self.assertTrue(all("cues" in o or o.get("catch_all") for o in data["options"]))
        self.assertNotIn("Past run", json.dumps(engine.export_routine("purchase-routing")))
        meta = self.spans("share_routine")[-1]["metadata"]
        self.assertEqual((meta["kind"], meta["share"]), ("export_routine", "exported"))
        with self.assertRaises(KeyError):
            engine.export_routine("nope")

    def test_export_refuses_secrets_and_watched_words(self) -> None:
        engine = self.engine()
        card = json.loads(json.dumps(engine.get_routine("invoice-follow-up")))
        card["options"][0]["cues"]["any"].append("password is hunter2")
        with self.assertRaises(sharelib.ShareError) as ctx:
            sharelib.export(card)
        self.assertIn("password or a key", str(ctx.exception))
        # a watched routine (date shape) shares without the words it saw; a constant-shape one is refused
        base = {"surface": "desktop", "workflow_hint": "unknown", "app": "Sheets", "window_title": "Replies log"}
        for cid, text, typed in [("ACME-1", "Reply from Fern: we will transfer on 16 December.", "2026-12-17"),
                                 ("ACME-2", "Reply from Heron: the transfer goes out 21 December.", "2026-12-22")]:
            engine.evaluate_notice(self.ev(cid, text, **base))
            for kind, target, value in (("type", "Follow-up", typed), ("save", "Save", "")):
                engine.record_step("s1", {"session_id": "s1", "surface": "desktop", "app": "Sheets",
                                          "window_title": "Replies log", "case_id": cid, "kind": kind,
                                          "target": target, "value": value, "ts_ms": 1})
        rid = next(r["id"] for r in engine.list_routines() if r["id"].startswith("suggested-"))
        data = engine.export_routine(rid)
        blob = json.dumps(data)
        self.assertNotIn("transfer", blob.lower())
        self.assertNotIn("ACME", blob)
        self.assertNotIn("text", data["where"].get("signals", {}))
        const = json.loads(json.dumps(engine.get_routine(rid)))
        const["options"][0]["cues"] = {"any": ["approved"]}
        with self.assertRaises(sharelib.ShareError):
            sharelib.export(const)

    def test_import_arrives_as_a_draft_that_asks_first(self) -> None:
        sender = self.engine()
        data = sender.export_routine("invoice-follow-up")
        data = json.loads(json.dumps(data))
        data["status"], data["trust"] = "active", "auto_when_sure"         # ignored: never arrives active
        data["limits"]["confirm_before_sending"] = False                    # ignored: send confirmation stays
        engine = self.engine()
        out = engine.import_routine(data)
        self.assertEqual((out["ok"], out["routine_id"], out["status"], out["name"]),
                         (True, "invoice-follow-up-shared", "draft", "Invoice follow-up (shared)"))
        self.assertEqual(out["summary"], "No past cases yet.")
        card = engine.get_routine(out["routine_id"])
        self.assertEqual((card["status"], card["trust"], card["confirmed_by_user"], card["suggested"]["origin"]),
                         ("draft", "ask_first", False, "shared"))
        self.assertTrue(card["limits"]["confirm_before_sending"])
        self.assertTrue(all(t["state"] == "ask_first" and t["streak"] == 0 for t in card["trust_state"].values()))
        self.assertFalse(engine.set_trust(out["routine_id"], "promises_date", "do_it_yourself")["ok"])
        listed = {r["id"]: r for r in engine.list_routines()}
        self.assertEqual(listed[out["routine_id"]]["suggested"]["origin"], "shared")
        self.assertEqual(engine.import_routine(data)["routine_id"], "invoice-follow-up-shared-2")
        p = self.run_ev(engine, self.ev("INV-700", "We will pay this Friday, 18 December.", surface="desktop",
                                        workflow_hint="unknown", routine_hint=out["routine_id"]))
        self.assertEqual((p["decision"], p["kind"], p["workflow_id"]), ("offer", "question", out["routine_id"]))
        self.assertIn("Shared routine · asks first", p["source_summary"])
        self.assertEqual(self.spans("notice_recall")[-1]["metadata"]["auto_run_allowed"], False)
        meta = self.spans("share_routine")[-1]["metadata"]
        self.assertEqual(meta["share"], "imported")
        self.assertEqual([s["value"] for s in self.telemetry.local_scores if s["name"] == "shared_arrives_as_draft"],
                         [1.0, 1.0])

    def test_import_validates_and_refuses(self) -> None:
        engine = self.engine()
        good = engine.export_routine("purchase-routing")
        bad = [None, "text", {}, dict(good, schema_version=9), dict(good, options=[]),
               dict(good, options=[dict(good["options"][0], action={"type": "pay_invoice"})] + good["options"][1:]),
               dict(good, question="Send the token sk-abcdefghijklmnop now"),
               dict(good, where=dict(good["where"], case_id_pattern="(unclosed"))]
        for data in bad:
            with self.subTest(data=str(data)[:60]):
                with self.assertRaises(sharelib.ShareError):
                    engine.import_routine(data)
        self.assertEqual([r for r in engine.list_routines() if r["id"].endswith("shared")], [])

    def test_past_case_test_on_my_own_cases_and_adaptation_preview(self) -> None:
        engine = self.engine()
        texts = [("INV-1", "We will pay on 16 December."), ("INV-2", "Transfer is booked for 17 Dec."),
                 ("INV-3", INV118), ("INV-4", "We paid this on Tuesday."), ("INV-5", "Hello there.")]
        for i in range(3):  # more than 10 own cases: only the last 10 count
            for cid, text in texts:
                p = self.run_ev(engine, self.ev(f"{cid}{i}", text))
                if p["decision"] == "offer":
                    engine.record_outcome("s1", f"{cid}{i}", "accepted", proposal_id=p["proposal_id"])
        data = self.engine().export_routine("invoice-follow-up")
        out = engine.import_routine(data, note="Follow up two workdays after the day")
        self.assertEqual(out["fit"]["cases"], 10)
        self.assertEqual(out["summary"], "Fits 8 of your last 10 cases.")
        ad = out["adaptation"]
        self.assertTrue(ad["needs_confirmation"])
        self.assertTrue(ad["preview_token"])
        rid = out["routine_id"]
        opt = next(o for o in engine.get_routine(rid)["options"] if o["id"] == "promises_date")
        self.assertNotIn("workdays_after", opt["action"]["date"])  # nothing applied without apply_edit
        self.assertTrue(engine.apply_edit(rid, ad["preview_token"])["applied"])
        card = engine.get_routine(rid)
        opt = next(o for o in card["options"] if o["id"] == "promises_date")
        self.assertEqual((opt["action"]["date"]["workdays_after"], card["status"]), (2, "draft"))
        unclear = engine.import_routine(data, note="like this, but always draft")["adaptation"]
        self.assertIn("question", unclear)
        self.assertFalse(unclear["needs_confirmation"])

    def test_reimport_after_delete_resets_trust_and_learning(self) -> None:
        engine = self.engine()
        data = self.engine().export_routine("purchase-routing")
        rid = engine.import_routine(data)["routine_id"]
        engine.learning.put_trust(rid, "within_budget_active", {"state": "auto", "streak": 5})
        engine.delete_routine(rid)
        again = engine.import_routine(data)
        self.assertEqual(again["routine_id"], rid)
        self.assertTrue(all(t["streak"] == 0 and t["state"] == "ask_first" for t in engine.trust_states(rid)))


if __name__ == "__main__":
    unittest.main()
