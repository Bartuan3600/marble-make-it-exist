import json
import unittest
from dataclasses import replace

from backend.watch.confidence import ConfidenceMatcher, Context, swift_payload


class MatchTest(unittest.TestCase):
    def setUp(self):
        self.plan = {"version": 1, "executionMode": "hybrid", "apps": ["Sheet", "Notes"],
                     "steps": [{"kind": "click", "app": "Sheet", "anchor": {
                         "role": "AXCell", "label": "ID", "column": "ID",
                         "window": {"title": "Orders {number}.xlsx", "extension": ".xlsx"}}}]}
        self.context = Context("Sheet", ("Sheet", "Notes"), "Orders 42.xlsx", "click", "AXCell", "ID", ("ID",))
        self.matcher = ConfidenceMatcher()

    def test_complete_match_and_json(self):
        result = self.matcher.match(json.loads(json.dumps(self.plan)), self.context)
        self.assertEqual(result["percent"], 100)
        self.assertEqual(result["executionMode"], "hybrid")
        self.assertEqual(len(result["matchedSignals"]), 4)
        self.assertNotIn("Orders", json.dumps(self.matcher.telemetry.local_spans))

    def test_swift_execution_path_preserves_engine_mode(self):
        for mode, raw in [("instantAPI", "instant_api"), ("mouseAndKeys", "mouse_and_keys"), ("hybrid", "hybrid")]:
            result = self.matcher.match(dict(self.plan, executionMode=mode), self.context)
            self.assertEqual(swift_payload(result)["executionMode"], raw)
            self.assertEqual(result["executionMode"], mode)

    def test_silent_without_trigger_wrong_app_or_missing_app(self):
        for changes in ({"label": "Name"}, {"kind": "copy"}, {"active": "Notes"}, {"open_apps": ("Sheet",)}):
            self.assertIsNone(self.matcher.match(self.plan, replace(self.context, **changes)))
        self.assertIsNone(ConfidenceMatcher(0).match(self.plan, replace(self.context, active="Elsewhere")))

    def test_inclusive_threshold_and_signal_weights(self):
        c = replace(self.context, headers=(), title="Other.xlsx")
        self.assertEqual(ConfidenceMatcher(85).match(self.plan, c)["percent"], 85)
        self.assertIsNone(ConfidenceMatcher(86).match(self.plan, c))
        self.assertEqual(self.matcher.match(self.plan, replace(self.context, title="Other"))["percent"], 75)
        self.assertIsNone(self.matcher.match(self.plan, replace(c, title="Other")))
        with self.assertRaises(ValueError):
            ConfidenceMatcher(101)

    def test_url_trigger_and_ties(self):
        step = self.plan["steps"][0]
        step["anchor"]["window"] = {"url": "https://example.test/items/{number}"}
        step["kind"] = "copy"
        c = replace(self.context, kind="copy", headers=(), url="https://example.test/items/123")
        result = self.matcher.best({"bad": {}, "order": self.plan}, c)
        self.assertEqual(result[0], "order")
        self.assertIsNone(self.matcher.best({"a": self.plan, "b": self.plan}, c))
        self.assertIsNone(self.matcher.match(self.plan, replace(c, url="https://exampleXtest/items/123")))
