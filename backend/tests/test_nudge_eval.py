"""The speak-or-stay-quiet comparison: honest scoring, and no slide back on either error."""
import unittest

from backend.recall.dates import next_workday
from backend.telemetry import nudge_eval as ne

QUIET = {"expect": "quiet"}
PROMISE = {"expect": "follow_up", "followup": "2026-12-21"}


def got(decision="offer", action="schedule_followup", followup="2026-12-21"):
    return {"decision": decision, "action": action, "followup": followup}


class ScoringTests(unittest.TestCase):
    def test_each_mistake_has_its_own_name(self):
        silent = got("stay_silent", "none", None)
        self.assertEqual(ne.verdict(QUIET, silent), "ok")
        self.assertEqual(ne.verdict(QUIET, got()), "false_nudge")
        self.assertEqual(ne.verdict(QUIET, got(action="draft_reminder", followup=None)), "false_nudge")
        self.assertEqual(ne.verdict(PROMISE, got()), "ok")
        self.assertEqual(ne.verdict(PROMISE, silent), "missed_help")
        self.assertEqual(ne.verdict(PROMISE, got(followup="2026-12-18")), "wrong_offer")
        self.assertEqual(ne.verdict(PROMISE, got(action="draft_reminder", followup=None)), "wrong_offer")

    def test_an_engine_that_never_speaks_does_not_look_good(self):
        r = ne.rates([(QUIET, "ok"), (PROMISE, "missed_help"), (PROMISE, "missed_help")])
        self.assertEqual((r["false_nudges"], r["helped"], r["promises"]), (0, 0, 2))

    def test_cases_are_labelled_consistently(self):
        from datetime import date
        cases = ne.load()["cases"]
        self.assertEqual(len({c["id"] for c in cases}), len(cases))
        self.assertEqual(len({c["reply"] for c in cases}), len(cases))
        for c in cases:
            self.assertIn(c["split"], ne.SPLITS)
            self.assertEqual("followup" in c, c["expect"] == "follow_up", c["id"])
            if "followup" in c:
                day = date.fromisoformat(c["followup"])
                self.assertEqual(next_workday(day.replace(day=day.day - 1)), day, c["id"])


class RegressionTests(unittest.TestCase):
    """Floors from the measured run. Raise them when Pip improves; do not edit the cases to pass."""

    def test_pip_neither_nags_nor_goes_silent(self):
        data = ne.load()
        engine = ne.Engine(".", data["today"])
        try:
            pairs = [(c, ne.verdict(c, engine.decide(c["id"], c["reply"]))) for c in data["cases"]]
        finally:
            engine.close()
        self.assertEqual([c["reply"] for c, v in pairs if v == "false_nudge"], [])
        for split, floor in (("tuning", 9), ("held_out", 15), ("blind", 12)):
            self.assertGreaterEqual(ne.rates([p for p in pairs if p[0]["split"] == split])["helped"], floor, split)


if __name__ == "__main__":
    unittest.main()
