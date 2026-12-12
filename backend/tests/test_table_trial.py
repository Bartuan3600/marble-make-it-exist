"""Offline export checks. The Swift trial checks file contents independently."""
import io
import json
import os
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

from backend.telemetry import table_trial as trial
from backend.telemetry.langfuse_client import TelemetryClient

KEYS = {"LANGFUSE_PUBLIC_KEY": "test", "LANGFUSE_SECRET_KEY": "test", "MOCK_MODE": "false"}
EVENTS = [
    (1001, "offered", {"examples": 1, "sourceColumns": [1, 3, 2], "rows": 3}),
    (1002, "approved", {"rows": 3}),
    (1003, "verified", {"row": 1}),
    (1004, "readbackMismatch", {"row": 2}),
    (1005, "undone", {"rows": 1}),
]


class TableTrialTests(unittest.TestCase):
    def test_explicit_export_requires_live_mode_and_keys(self):
        for env in ({}, {"MOCK_MODE": "false"}, dict(KEYS, MOCK_MODE="true"), dict(KEYS, PIP_EXECUTOR="mock")):
            with patch.dict(os.environ, env, clear=True), self.assertRaises(SystemExit):
                trial.publish(TelemetryClient(environment=trial.ENVIRONMENT), {"mismatch": EVENTS})

    @patch.dict(os.environ, KEYS, clear=True)
    def test_default_command_never_exports_even_with_keys(self):
        with patch.object(trial, "run_swift", return_value=self.output()), \
             patch.object(trial, "publish") as publish, patch("sys.argv", ["trial"]), redirect_stdout(io.StringIO()):
            trial.main()
            publish.assert_not_called()

    @staticmethod
    def output():
        return "".join(f'trial {case}\netc.table opaque-{case} 1797073200000 {{"ambiguousColumns":{{}}}}\n'
                       for case in trial.CASES)

    def test_rejects_text_extra_fields_booleans_and_incomplete_runs(self):
        self.assertNotIn("opaque", repr(trial.parse(self.output())))
        for payload in ({"ambiguousColumns": {"text": "Private"}},
                        {"verified": {"row": True}}, {"verified": {"row": "Private"}},
                        {"offered": {"examples": 1, "sourceColumns": [1, "Private"], "rows": 1}},
                        {"unknown": {}}):
            with self.assertRaises(ValueError):
                trial.parse(self.output().replace('{"ambiguousColumns":{}}', json.dumps(payload)))
        with self.assertRaises(ValueError):
            trial.parse(self.output().split("trial edited")[0])
        with self.assertRaises(ValueError):
            trial.parse(self.output().replace("opaque-edited", "opaque-stopped"))

    def test_domain_scores_fail_if_quiet_or_reapproval_guards_break(self):
        self.assertEqual(trial.scores("ambiguous", EVENTS)["etc_quiet_on_ambiguity"], 0)
        self.assertEqual(trial.scores("corrected", EVENTS)["etc_stale_approval_blocked"], 0)

    @patch.dict(os.environ, KEYS, clear=True)
    def test_verified_count_and_parent_links_come_from_actual_steps(self):
        client = TelemetryClient(environment=trial.ENVIRONMENT)
        with patch.object(client, "_post") as post, redirect_stdout(io.StringIO()):
            trial.publish(client, {"mismatch": EVENTS})
        spans, scores = [], []
        for (route, body), _ in post.call_args_list:
            if route.endswith("/scores"):
                scores.extend(body)
            else:
                spans.extend(body["resourceSpans"][0]["scopeSpans"][0]["spans"])
        self.assertEqual(len(spans), 6)
        root = spans[0]
        self.assertTrue(all(s["parentSpanId"] == root["spanId"] for s in spans[1:]))
        self.assertEqual({s["traceId"] for s in scores + spans}, {root["traceId"]})
        self.assertEqual({s["environment"] for s in scores}, {trial.ENVIRONMENT})
        for span in spans:
            attrs = {a["key"]: a["value"]["stringValue"] for a in span["attributes"]}
            self.assertEqual(attrs["langfuse.environment"], trial.ENVIRONMENT)
        self.assertEqual({s["name"]: s["value"] for s in scores}, {
            "etc_rows_approved": 3, "etc_rows_verified": 1,
            "etc_rows_undone": 1, "etc_readback_mismatch": 1,
        })
