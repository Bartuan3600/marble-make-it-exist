"""Offline checks for decide(): fallback path and return contract. No network.

    uv run --with openai python -m unittest agent/test_decide.py
"""
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import copilot  # noqa: E402

CASES = {c["id"]: c for c in json.loads((Path(__file__).parent / "cases.json").read_text())}
BASE_ROUTINES = json.loads((Path(__file__).parent / "routines.json").read_text())
ACTIONS = {"follow_up", "reminder", "ask"}


def fresh():
    copilot._CLASSIFY_CACHE.clear()


class FallbackPath(unittest.TestCase):
    def setUp(self):
        fresh()

    def test_no_key_uses_rules(self):
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": ""}), mock.patch.object(copilot, "classify_llm") as llm:
            d = copilot.decide(CASES["INV-204"], BASE_ROUTINES)
        llm.assert_not_called()
        self.assertEqual(d["source"], "rules")
        self.assertEqual((d["action"], d["date"]), ("follow_up", "2026-12-11"))

    def test_mock_mode_uses_rules(self):
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test", "MOCK_MODE": "true"}), \
                mock.patch.object(copilot, "classify_llm") as llm:
            d = copilot.decide(CASES["INV-118"], BASE_ROUTINES)
        llm.assert_not_called()
        self.assertEqual((d["source"], d["action"]), ("rules", "reminder"))

    def test_llm_error_falls_back(self):
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test", "MOCK_MODE": ""}), \
                mock.patch.object(copilot, "classify_llm", side_effect=TimeoutError):
            d = copilot.decide(CASES["INV-204"], BASE_ROUTINES)
        self.assertEqual((d["source"], d["date"]), ("rules", "2026-12-11"))

    def test_llm_result_used_and_cached(self):
        out = ("date", copilot.date(2026, 12, 18), "the Friday after next")
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test", "MOCK_MODE": ""}), \
                mock.patch.object(copilot, "classify_llm", return_value=out) as llm:
            a = copilot.decide(CASES["INV-335"], BASE_ROUTINES)
            b = copilot.decide(CASES["INV-335"], BASE_ROUTINES)
        self.assertEqual(llm.call_count, 1)
        self.assertEqual(a, b)
        self.assertEqual((a["source"], a["action"], a["date"]), ("llm", "follow_up", "2026-12-18"))
        self.assertIn("Friday after next", a["reason"])


class Contract(unittest.TestCase):
    def setUp(self):
        fresh()

    def test_every_case_has_contract_shape(self):
        with mock.patch.dict(os.environ, {"MOCK_MODE": "true"}):
            for c in CASES.values():
                d = copilot.decide(c, BASE_ROUTINES)
                self.assertIn(d["action"], ACTIONS, c)
                self.assertIsInstance(d["reason"], str)
                self.assertIn(d["source"], {"llm", "rules"})
                if d["action"] == "ask":
                    self.assertIn("question", d)
                    self.assertIn(d["match"], copilot.SITUATIONS)
                if "date" in d:
                    self.assertRegex(d["date"], r"^\d{4}-\d{2}-\d{2}$")

    def test_paid_and_request_always_ask_even_with_a_routine(self):
        greedy = [{**r, "match": k, "id": f"x-{k}"} for k in ("paid", "request") for r in BASE_ROUTINES[:1]]
        for kind in ("paid", "request"):
            fresh()
            with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test", "MOCK_MODE": ""}), \
                    mock.patch.object(copilot, "classify_llm", return_value=(kind, None, None)):
                d = copilot.decide(CASES["INV-342"], greedy + BASE_ROUTINES)
            self.assertEqual((d["action"], d["match"]), ("ask", kind))

    def test_rules_catch_paid(self):
        self.assertEqual(copilot.classify(CASES["INV-342"]["reply"])[0], "paid")

    def test_llm_date_without_date_becomes_vague(self):
        fake = mock.MagicMock()
        fake.chat.completions.create.return_value.choices = [
            mock.MagicMock(message=mock.MagicMock(content=json.dumps({"kind": "date", "date": None, "evidence": "made up"})))]
        with mock.patch("openai.OpenAI", return_value=fake):
            kind, d, ev = copilot.classify_llm("We'll pay soonish.")
        self.assertEqual((kind, d, ev), ("vague_timing", None, None))  # evidence not in reply is dropped


if __name__ == "__main__":
    unittest.main()
