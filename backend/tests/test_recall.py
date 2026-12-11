"""Recall engine tests (MOCK_MODE=true, no network, no Langfuse keys)."""
from __future__ import annotations

import io
import json
import os
import unittest
import urllib.error
from datetime import date
from pathlib import Path
from typing import Any
from unittest import mock

from backend.recall import llm as llm_mod
from backend.recall.dates import find_payment_date, next_workday
from backend.recall.engine import RecallEngine
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient

REPO_ROOT = Path(__file__).resolve().parents[2]
SCHEMAS = json.loads((REPO_ROOT / "contracts" / "schemas.json").read_text(encoding="utf-8"))["$defs"]
TODAY = date(2026, 12, 11)  # a Friday
INV204_REPLY = "Thanks for checking on INV-204. We will pay this Friday, 11 December. Best, Fern Workshop"
INV118_REPLY = "Hi, we are looking into this and expect to pay soon. Regards, Alder Studio"
P104_TEXT = (
    "P-104 · Packing scales\n€310 requested from Copper Fern.\n"
    "Budget €900 · Copper Fern: Inactive / Lunar Birch: Active"
)
CLEAN_ENV = {
    "MOCK_MODE": "true",
    "LANGFUSE_PUBLIC_KEY": "",
    "LANGFUSE_SECRET_KEY": "",
    "OPENAI_API_KEY": "",
    "OPENAI_BASE_URL": "",
    "OPENAI_MODEL": "",
}


# ----------------------------------------------------------------- validator
def _type_ok(value: Any, typ: Any) -> bool:
    types = typ if isinstance(typ, list) else [typ]
    mapping = {
        "string": str, "boolean": bool, "object": dict, "array": list, "null": type(None),
    }
    for t in types:
        if t == "integer" and isinstance(value, int) and not isinstance(value, bool):
            return True
        if t == "number" and isinstance(value, (int, float)) and not isinstance(value, bool):
            return True
        if t in mapping and isinstance(value, mapping[t]):
            return True
    return False


def validate(instance: Any, schema: dict, path: str = "$") -> list:
    """Tiny stdlib subset of JSON Schema: $ref, type, required, enum, maxLength, min/max, items."""
    if "$ref" in schema:
        return validate(instance, SCHEMAS[schema["$ref"].split("/")[-1]], path)
    errors = []
    if "type" in schema and not _type_ok(instance, schema["type"]):
        return [f"{path}: expected {schema['type']}, got {type(instance).__name__}"]
    if "enum" in schema and instance not in schema["enum"]:
        errors.append(f"{path}: {instance!r} not in {schema['enum']}")
    if isinstance(instance, str) and "maxLength" in schema and len(instance) > schema["maxLength"]:
        errors.append(f"{path}: length {len(instance)} > {schema['maxLength']}")
    if isinstance(instance, (int, float)) and not isinstance(instance, bool):
        if "minimum" in schema and instance < schema["minimum"]:
            errors.append(f"{path}: {instance} < {schema['minimum']}")
        if "maximum" in schema and instance > schema["maximum"]:
            errors.append(f"{path}: {instance} > {schema['maximum']}")
    if isinstance(instance, dict):
        for key in schema.get("required", []):
            if key not in instance:
                errors.append(f"{path}: missing {key}")
        for key, sub in schema.get("properties", {}).items():
            if key in instance:
                errors.extend(validate(instance[key], sub, f"{path}.{key}"))
        if schema.get("additionalProperties") is False:
            extra = set(instance) - set(schema.get("properties", {}))
            if extra:
                errors.append(f"{path}: unexpected {sorted(extra)}")
    if isinstance(instance, list) and "items" in schema:
        for i, item in enumerate(instance):
            errors.extend(validate(item, schema["items"], f"{path}[{i}]"))
    return errors


# ------------------------------------------------------------------ fakes
class FakeLLM:
    def __init__(self, output: Any = None, exc: Exception = None) -> None:
        self.output, self.exc, self.calls = output, exc, 0
        self.model = "fake-model"

    def __call__(self, *, reply: str, case_id: str, case_title: str) -> dict:
        self.calls += 1
        if self.exc:
            raise self.exc
        return self.output


def _completion(content: dict) -> dict:
    return {"choices": [{"message": {"content": json.dumps(content)}}]}


class RecallEngineTests(unittest.TestCase):
    def setUp(self) -> None:
        patcher = mock.patch.dict(os.environ, CLEAN_ENV)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.store = PlaybookStore()
        self.telemetry = TelemetryClient()
        self.engine = RecallEngine(self.store, self.telemetry, today=lambda: TODAY)
        self.proposals: list = []

    # helpers ------------------------------------------------------------
    def notice(self, engine: RecallEngine = None, **overrides: Any) -> dict:
        event = {
            "session_id": "test-session",
            "surface": "browser",
            "workflow_hint": "invoice-follow-up",
            "case_id": "INV-204",
            "case_title": "Fern Workshop",
            "visible_text": INV204_REPLY,
            "reply_visible": True,
            "idle_ms": 900,
            "user_typing": False,
        }
        event.update(overrides)
        self.assertEqual(validate(event, SCHEMAS["NoticeEvent"]), [])
        proposal = (engine or self.engine).evaluate_notice(event)
        self.assertEqual(validate(proposal, SCHEMAS["Proposal"]), [], proposal)
        self.assertNotIn("trace_id", proposal)
        self.proposals.append(proposal)
        return proposal

    def purchase(self, case_id: str, text: str = "", **overrides: Any) -> dict:
        fields = {
            "workflow_hint": "purchase-routing", "case_id": case_id, "case_title": case_id,
            "visible_text": text, "reply_visible": False, "facts_visible": True,
        }
        fields.update(overrides)
        return self.notice(**fields)

    def last_span(self) -> dict:
        spans = [s for s in self.telemetry.local_spans if s.get("name") == "notice_recall"]
        self.assertTrue(spans, "no notice_recall span recorded")
        return spans[-1]

    def scores_for(self, trace_id: str) -> dict:
        return {s["name"]: s["value"] for s in self.telemetry.local_scores if s.get("trace_id") == trace_id}

    # store ----------------------------------------------------------------
    def test_both_workflows_seeded_with_examples(self) -> None:
        for wf in ("invoice-follow-up", "purchase-routing"):
            self.assertIsNotNone(self.store.get_playbook(wf))
            self.assertTrue(self.store.get_examples(wf))
        self.assertEqual(self.store.get_playbook("purchase-routing")["rollout_count"], 4)

    # silence gate -------------------------------------------------------
    def test_silence_rules_and_reason_strings(self) -> None:
        cases = [
            ({"user_typing": True}, "user_typing"),
            ({"idle_ms": 599}, "idle_below_threshold"),
            ({"waved_off_cases": ["INV-204"]}, "case_waved_off"),
            ({"workflow_hint": "unknown"}, "unknown_workflow"),
            ({"reply_visible": False}, "reply_not_visible"),
            ({"visible_text": ""}, "reply_not_visible"),  # never quote an invented reply
        ]
        for overrides, reason in cases:
            with self.subTest(reason=reason, overrides=overrides):
                p = self.notice(**overrides)
                self.assertEqual(p["decision"], "stay_silent")
                self.assertEqual(p["reason_silent"], reason)
                self.assertEqual(p["action_type"], "none")
                self.assertIsNone(p["evidence_quote"])
        p = self.purchase("P-104", P104_TEXT, facts_visible=False)
        self.assertEqual(p["reason_silent"], "facts_not_visible")

    def test_gate_order_typing_beats_waveoff(self) -> None:
        p = self.notice(user_typing=True, idle_ms=10, waved_off_cases=["INV-204"])
        self.assertEqual(p["reason_silent"], "user_typing")
        self.assertEqual(self.notice(idle_ms=600)["decision"], "offer")

    # invoice ------------------------------------------------------------
    def test_inv204_schedules_followup_next_workday(self) -> None:
        p = self.notice()
        self.assertEqual(p["decision"], "offer")
        self.assertEqual(p["action_type"], "schedule_followup")
        self.assertEqual(p["ghost_fields"], [
            {"field_id": "followup-date", "label": "Follow-up date", "value": "2026-12-14"}
        ])
        self.assertEqual(p["what"], "Schedule follow-up: Mon 14 Dec")
        self.assertEqual(p["evidence_quote"], "We will pay this Friday, 11 December.")
        self.assertIn(p["evidence_quote"], INV204_REPLY)
        self.assertEqual(p["pill_text"], "Follow up INV-204? ⌥↑")
        self.assertFalse(p["requires_send_confirmation"])
        self.assertEqual(p["source_summary"], "From 2 past runs")
        self.assertNotIn("\n", p["why"])

    def test_other_dates_give_other_correct_workdays(self) -> None:
        cases = [
            ("We will pay on Wednesday, 16 December.", "2026-12-17"),  # mid-week -> Thu
            ("Payment goes out December 18.", "2026-12-21"),  # Friday -> Monday
            ("Transfer is booked for 19 Dec.", "2026-12-21"),  # Saturday -> Monday
            ("We pay on 22nd December 2026, promise.", "2026-12-23"),
            ("Expect it 5 January.", "2027-01-06"),  # rolls into next year: Tue 5 Jan -> Wed 6
            ("We will pay on Tuesday.", "2026-12-16"),  # bare weekday -> Tue 15 -> Wed 16
        ]
        for reply, expected in cases:
            with self.subTest(reply=reply):
                p = self.notice(visible_text=f"Hello. {reply}")
                self.assertEqual(p["action_type"], "schedule_followup")
                self.assertEqual(p["ghost_fields"][0]["value"], expected)
                self.assertEqual(p["evidence_quote"], reply)

    def test_date_helpers(self) -> None:
        self.assertEqual(next_workday(date(2026, 12, 11)), date(2026, 12, 14))
        self.assertEqual(next_workday(date(2026, 12, 15)), date(2026, 12, 16))
        self.assertEqual(find_payment_date("on 3 June", TODAY).value, date(2027, 6, 3))
        self.assertEqual(find_payment_date("on 3 November", TODAY).value, date(2026, 11, 3))
        self.assertIsNone(find_payment_date("we will pay soon", TODAY))

    def test_inv118_vague_reply_drafts_reminder_with_send_gate(self) -> None:
        p = self.notice(case_id="INV-118", case_title="Alder Studio", visible_text=INV118_REPLY)
        self.assertEqual(p["decision"], "offer")
        self.assertEqual(p["action_type"], "draft_reminder")
        self.assertTrue(p["requires_send_confirmation"])
        self.assertEqual(p["pill_text"], "Draft reminder INV-118? ⌥↑")
        self.assertEqual(p["evidence_quote"], "Hi, we are looking into this and expect to pay soon.")
        self.assertIn(p["evidence_quote"], INV118_REPLY)
        field = p["ghost_fields"][0]
        self.assertEqual(field["field_id"], "reminder-draft")
        self.assertIn("INV-118", field["value"])
        self.assertIn("date", field["value"])
        self.assertIn("not sent", p["source_summary"])

    # purchase -----------------------------------------------------------
    def test_purchase_routing_from_case_records(self) -> None:
        expected = {
            "P-101": ("offer", "Purchasing"),
            "P-102": ("ask_mid_run", "Vendor review"),  # inactive preferred + active alternative
            "P-103": ("offer", "Budget review"),
            "P-104": ("ask_mid_run", "Vendor review"),
        }
        for case_id, (decision, queue) in expected.items():
            with self.subTest(case=case_id):
                p = self.purchase(case_id)
                self.assertEqual(p["action_type"], "route_purchase")
                self.assertEqual(p["decision"], decision)
                self.assertEqual(p["what"], f"Route {case_id} → {queue}")
                self.assertNotIn(queue, p["alternatives"])
                self.assertEqual(len(p["alternatives"]), 2)
                self.assertTrue(p["why"].startswith('Past run: "'))
                self.assertTrue(p["pill_text"].endswith(" ⌥→"))

    def test_p104_from_screen_quotes_feedback_and_evidence(self) -> None:
        p = self.purchase("P-104", P104_TEXT)
        self.assertEqual(p["decision"], "ask_mid_run")
        self.assertEqual(p["pill_text"], "Vendor review for P-104? ⌥→")
        self.assertIn("active alternative is not approval", p["why"])
        self.assertEqual(p["evidence_quote"], "Budget €900 · Copper Fern: Inactive / Lunar Birch: Active")
        screen_conf = p["confidence"]
        fallback_conf = self.purchase("P-104")["confidence"]
        self.assertGreater(screen_conf, fallback_conf)  # parsed facts beat the record fallback
        self.assertEqual(self.last_span()["metadata"]["facts_source"], "case_record")

    def test_unseen_case_routed_by_facts_not_ids(self) -> None:
        over = self.purchase("P-900", "€1,200 requested from Amber Finch. Budget €700. Amber Finch: Active")
        self.assertEqual(over["what"], "Route P-900 → Budget review")
        self.assertEqual(over["decision"], "offer")
        ok = self.purchase("P-901", "€120 requested from Moss Kite. Budget €700. Moss Kite: Active")
        self.assertEqual(ok["what"], "Route P-901 → Purchasing")
        lone = self.purchase("P-902", "€120 requested from Moss Kite. Budget €700. Moss Kite: Inactive")
        self.assertEqual((lone["decision"], lone["what"]), ("offer", "Route P-902 → Vendor review"))
        # Same facts as P-101's record, but labelled P-104: facts win, not the id.
        p = self.purchase("P-104", "€420 requested from Amber Finch. Budget €700. Amber Finch: Active")
        self.assertEqual(p["what"], "Route P-104 → Purchasing")

    def test_unknown_case_without_facts_stays_silent(self) -> None:
        p = self.purchase("P-999", "")
        self.assertEqual((p["decision"], p["reason_silent"]), ("stay_silent", "facts_not_visible"))

    # proposal text + confidence ----------------------------------------
    def test_pills_short_and_confidence_not_constant(self) -> None:
        self.notice()
        self.notice(case_id="INV-118", case_title="Alder Studio", visible_text=INV118_REPLY)
        self.notice(case_id="INV-" + "9" * 60, visible_text=INV204_REPLY)
        for cid in ("P-101", "P-102", "P-103", "P-104"):
            self.purchase(cid)
        for p in self.proposals:
            self.assertLessEqual(len(p["pill_text"]), 48)
            self.assertLessEqual(len(p["pill_text"].split()), 6)
            self.assertTrue(0.0 < p["confidence"] <= 1.0)
        self.assertGreater(len({p["confidence"] for p in self.proposals}), 1)

    # telemetry ----------------------------------------------------------
    def test_spans_and_scores_recorded_locally_without_keys(self) -> None:
        self.assertFalse(self.telemetry.enabled)
        p = self.notice(screenshot_b64="AAAA")
        span = self.last_span()
        meta = span["metadata"]
        for key in ("workflow_id", "case_id", "decision", "action_type", "reason_silent",
                    "mock_mode", "llm_used", "llm_fallback"):
            self.assertIn(key, meta)
        self.assertEqual(meta["decision"], "offer")
        self.assertTrue(meta["mock_mode"])
        self.assertFalse(meta["llm_used"])
        trace_id = self.engine.last_trace_id
        self.assertTrue(trace_id)
        span_blob = json.dumps(span, default=str)
        self.assertNotIn("AAAA", span_blob)  # screenshot never logged
        self.assertIn(p["proposal_id"], span_blob)  # output recorded
        scores = self.scores_for(trace_id)
        self.assertEqual(scores["timing_precision"], 1.0)
        self.assertGreaterEqual(scores["preview_latency_ms"], 0.0)
        self.assertNotIn("waveoff_respected", scores)

        self.notice(waved_off_cases=["INV-204"])
        scores = self.scores_for(self.engine.last_trace_id)
        self.assertEqual(scores["waveoff_respected"], 1.0)
        self.assertEqual(scores["timing_precision"], 1.0)
        self.notice(user_typing=True)
        self.assertEqual(self.scores_for(self.engine.last_trace_id)["timing_precision"], 1.0)

    # LLM path -----------------------------------------------------------
    def test_mock_mode_never_builds_network_client(self) -> None:
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test", "OPENAI_BASE_URL": "http://localhost:1/v1"}):
            self.assertIsNone(llm_mod.default_classifier(mock_mode=True))
            with mock.patch.object(llm_mod.OpenAIReplyClassifier, "_post", side_effect=AssertionError("network")):
                self.assertEqual(self.notice()["action_type"], "schedule_followup")

    def test_fake_llm_bad_quote_falls_back_to_deterministic(self) -> None:
        fake = FakeLLM({
            "names_concrete_date": True,
            "evidence_sentence": "We promise to pay on 20 December.",  # not in the reply
            "why": "Reply names a date",
            "reminder_draft": "Hi, about INV-204 ...",
        })
        engine = RecallEngine(self.store, self.telemetry, llm=fake, today=lambda: TODAY)
        p = self.notice(engine=engine)
        self.assertEqual(fake.calls, 1)
        self.assertEqual(p["ghost_fields"][0]["value"], "2026-12-14")
        self.assertEqual(p["evidence_quote"], "We will pay this Friday, 11 December.")
        meta = self.last_span()["metadata"]
        self.assertTrue(meta["llm_fallback"])
        self.assertFalse(meta["llm_used"])
        self.assertEqual(meta["llm_fallback_reason"], "quote_not_in_reply")

    def test_fake_llm_error_falls_back(self) -> None:
        engine = RecallEngine(self.store, self.telemetry, llm=FakeLLM(exc=TimeoutError()), today=lambda: TODAY)
        p = self.notice(engine=engine, case_id="INV-118", visible_text=INV118_REPLY)
        self.assertEqual(p["action_type"], "draft_reminder")
        self.assertEqual(self.last_span()["metadata"]["llm_fallback_reason"], "TimeoutError")

    def test_fake_llm_valid_output_used_but_code_owns_dates(self) -> None:
        fake = FakeLLM({
            "names_concrete_date": True,
            "evidence_sentence": "We will pay this Friday, 11 December.",
            "why": "Customer committed to Friday",
            "reminder_draft": "Hi Fern Workshop, about INV-204: could you confirm the date?",
        })
        engine = RecallEngine(self.store, self.telemetry, llm=fake, today=lambda: TODAY)
        p = self.notice(engine=engine)
        self.assertEqual(p["why"], "Customer committed to Friday")
        self.assertEqual(p["ghost_fields"][0]["value"], "2026-12-14")
        self.assertTrue(self.last_span()["metadata"]["llm_used"])

    def test_custom_base_url_without_key_activates_llm_path(self) -> None:
        sent: dict = {}

        def fake_post(self_: Any, url: str, body: dict, headers: dict) -> dict:
            sent.update(url=url, headers=dict(headers), model=body["model"])
            return _completion({
                "names_concrete_date": False,
                "evidence_sentence": "Hi, we are looking into this and expect to pay soon.",
                "why": "No firm date in the reply",
                "reminder_draft": "Hi Alder Studio, could you share the payment date for INV-118?",
            })

        env = {"MOCK_MODE": "false", "OPENAI_API_KEY": "", "OPENAI_BASE_URL": "http://localhost:11434/v1",
               "OPENAI_MODEL": "llama3.1"}
        with mock.patch.dict(os.environ, env), mock.patch.object(llm_mod.OpenAIReplyClassifier, "_post", fake_post):
            p = self.notice(case_id="INV-118", case_title="Alder Studio", visible_text=INV118_REPLY)
        self.assertEqual(sent["url"], "http://localhost:11434/v1/chat/completions")
        self.assertNotIn("Authorization", sent["headers"])
        self.assertEqual(sent["model"], "llama3.1")
        self.assertEqual(p["action_type"], "draft_reminder")
        self.assertTrue(p["requires_send_confirmation"])
        self.assertIn("INV-118", p["ghost_fields"][0]["value"])
        meta = self.last_span()["metadata"]
        self.assertTrue(meta["llm_used"])
        self.assertFalse(meta["llm_base_is_default"])
        self.assertEqual(meta["llm_model"], "llama3.1")
        self.assertFalse(meta["mock_mode"])

    def test_json_schema_400_retries_in_json_mode(self) -> None:
        formats: list = []

        def fake_post(self_: Any, url: str, body: dict, headers: dict) -> dict:
            formats.append(body["response_format"]["type"])
            if len(formats) == 1:
                raise urllib.error.HTTPError(url, 400, "bad response_format", {}, io.BytesIO(b"{}"))
            return _completion({
                "names_concrete_date": True,
                "evidence_sentence": "We will pay this Friday, 11 December.",
                "why": "Date named",
                "reminder_draft": "About INV-204: please confirm.",
            })

        clf = llm_mod.OpenAIReplyClassifier(api_key="", base_url="http://localhost:1234/v1", model="local")
        with mock.patch.object(llm_mod.OpenAIReplyClassifier, "_post", fake_post):
            out = clf(reply=INV204_REPLY, case_id="INV-204", case_title="Fern Workshop")
        self.assertEqual(formats, ["json_schema", "json_object"])
        self.assertTrue(out["names_concrete_date"])
        self.assertNotIn("sk-", repr(clf))

    def test_eval_run_all_cases_correct(self) -> None:
        from backend.telemetry import eval_run

        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            code = eval_run.main()
        self.assertEqual(code, 0, out.getvalue())
        self.assertIn("correct, silence precision", out.getvalue())


if __name__ == "__main__":
    unittest.main()
