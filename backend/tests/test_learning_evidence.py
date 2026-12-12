"""An example is a distinct case, even if several observers report it."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile
import unittest

from backend.recall.learning import LearningOverlay


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.db = LearningOverlay(":memory:")
        self.option = {"id": "date", "label": "Follow up", "action": {"type": "schedule_followup"}}

    def report(self, kind, case, key="friday"):
        args = ("invoice", self.option)
        if kind == "decline":
            return self.db.observe_decline(*args, key, key, case)
        if kind == "edit":
            return self.db.observe_note(*args, key, key, {"days": 1}, case)
        return self.db.observe(*args, "Please pay this Friday", case, watched=kind == "watch")

    def test_replays_are_not_votes(self):
        for kind in ("edit", "decline", "answer", "watch"):
            with self.subTest(kind=kind):
                self.db = LearningOverlay(":memory:")
                with ThreadPoolExecutor(4) as pool:
                    results = list(pool.map(lambda _: self.report(kind, "INV-A"), range(12)))
                self.assertEqual({i["count"] for i in results}, {1})
                self.assertEqual(self.db.revision, 1)
                self.assertFalse(self.db.pending())
                pending = self.report(kind, "INV-B")
                self.assertEqual((pending["count"], pending["status"]), (2, "pending"))
                self.assertEqual(self.db.confirm(pending["id"])["status"], "active")
                self.assertTrue(self.db.undo(pending["id"]))

    def test_ignored_input_cannot_promote(self):
        for kind in ("edit", "decline", "answer", "watch"):
            self.report(kind, "")
            self.report(kind, "  ")
        for case in ("A", "B"):
            self.db.observe("invoice", self.option, "password: fictional", case, watched=True)
        self.assertFalse(self.db.list(include_observed=True))
        self.assertEqual(self.db.revision, 0)

    def test_reopen_and_distinct_preference(self):
        with tempfile.TemporaryDirectory() as folder:
            path = str(Path(folder) / "learning.json")
            self.db = LearningOverlay(path)
            self.report("decline", "A")
            before = Path(path).read_bytes()
            self.db = LearningOverlay(path)
            self.report("decline", "A")
            self.assertEqual(Path(path).read_bytes(), before)
            self.report("decline", "A", key="tuesday")
            self.report("decline", "B")
            self.assertEqual([(i["key"], i["learned_from"]) for i in self.db.pending()],
                             [("friday", ["A", "B"])])
