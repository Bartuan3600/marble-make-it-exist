"""Discovery: what repeats is found, what only looks like it is not, no value gets in, and a no holds."""
from __future__ import annotations

import json
import os
import tempfile
import unittest
from datetime import date
from pathlib import Path

from backend.discover.book import Book
from backend.discover.find import find, rhythm
from backend.discover.sample import REPEATS, quarter
from backend.discover.steps import history, read_log, split


class Quarter(unittest.TestCase):
    def setUp(self):
        self.found = find(split(read_log(quarter())))

    def test_finds_exactly_the_jobs_that_repeat(self):
        self.assertEqual({p.title.split(" → ")[1]: p.rhythm for p in self.found}, REPEATS)

    def test_says_what_it_saw(self):
        job = next(p for p in self.found if "Commission" in p.title)
        self.assertEqual(job.title, "commission statement → Commission log")
        self.assertEqual(job.apps, ("Preview", "Numbers", "Mail"))
        self.assertEqual(job.reason, "You did this on 4 days, every month")

    def test_order_of_the_log_does_not_matter(self):
        self.assertEqual(find(split(read_log(reversed(quarter())))), self.found)


class Rules(unittest.TestCase):
    def test_a_step_with_anything_else_is_refused(self):
        good = {"t": "2026-12-01T09:00", "app": "Numbers", "verb": "fill", "what": "Log 12", "from": "Total", "to": "Amount"}
        self.assertEqual(read_log([json.dumps(good)])[0].what, "Log #")
        for bad in ({"value": "€5"}, {"keys": "abc"}, {"verb": "type"}):
            with self.assertRaises(ValueError):
                read_log([json.dumps({**good, **bad})])

    def test_other_columns_are_other_work(self):
        def log(day, *edges):
            return [json.dumps({"t": f"2026-12-{day:02d}T09:00", "app": "Numbers", "verb": "fill", "what": "Log",
                                "from": a, "to": b}) for a, b in edges]
        lines = log(1, ("A", "X"), ("B", "Y")) + log(2, ("C", "X"), ("D", "Y")) + log(3, ("E", "X"), ("F", "Y"))
        self.assertEqual(find(split(read_log(lines))), [])

    def test_rhythm_is_said_only_when_clear(self):
        self.assertIsNone(rhythm(["2026-09-01", "2026-10-01", "2026-11-01"]), "three times are too few")
        self.assertEqual(rhythm(["2026-08-31", "2026-09-30", "2026-10-30", "2026-11-30"]), "every month")
        self.assertEqual(rhythm(["2026-11-02", "2026-11-10", "2026-11-16", "2026-11-23", "2026-11-30"]), "every week")
        self.assertIsNone(rhythm(["2026-01-01", "2026-01-02", "2026-03-05", "2026-11-30"]))


class OnThisMac(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def runs(self, *runs):
        (self.folder / "table-runs.json").write_text(json.dumps([
            {"startedAt": day + "T10:00:00Z", "outcome": outcome, "sourceTable": "supplier invoices", "table": "Invoice log",
             "columns": [{"source": "Invoice", "destination": "Invoice"}],
             "rows": [{"caseID": "INV-1", "values": ["INV-1"], "state": "verified"}]} for day, outcome in runs]), "utf-8")

    def test_uses_finished_runs_and_work_done_by_hand(self):
        self.assertEqual(history(self.folder), [])
        self.runs(("2026-12-01", "done"), ("2026-12-02", "undone"), ("2026-12-03", "done"))
        (self.folder / "habits.json").write_text(json.dumps({"salt": "", "isOn": True, "habits": [
            {"title": "Delivery note", "table": "Delivery log", "days": ["2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23"],
             "fields": [{"header": "Note", "labels": ["Delivery note no."], "kind": "key", "isKey": True}]},
            {"table": "Not understood", "days": ["2026-11-02"]}]}), "utf-8")
        found = find(history(self.folder))
        self.assertEqual([(p.title, p.rhythm) for p in found], [("Delivery note → Delivery log", "every Monday")])
        self.assertNotIn("INV-1", repr(history(self.folder)))
        self.runs(("2026-12-01", "done"), ("2026-12-02", "done"), ("2026-12-03", "done"))
        self.assertEqual(len(find(history(self.folder))), 2)

    def test_a_no_holds_until_the_work_is_done_again(self):
        self.runs(("2026-12-01", "done"), ("2026-12-02", "done"), ("2026-12-03", "done"))
        job = find(history(self.folder))[0]
        book = Book(self.folder / "discovered.json")
        self.assertEqual(book.open([job], date(2026, 12, 3)), [job])
        self.assertEqual(book.approved([job]), [], "nothing is approved by itself")
        book.answer(job, False, date(2026, 12, 3))
        book = Book(self.folder / "discovered.json")
        self.assertEqual(book.open([job], date(2026, 12, 30)), [], "not done again")
        self.runs(("2026-12-01", "done"), ("2026-12-02", "done"), ("2026-12-03", "done"), ("2026-12-10", "done"))
        again = find(history(self.folder))[0]
        self.assertEqual(again.id, job.id)
        self.assertEqual(book.open([again], date(2026, 12, 10)), [], "still quiet")
        self.assertEqual(book.open([again], date(2026, 12, 17)), [again])
        book.answer(again, True, date(2026, 12, 17))
        self.assertEqual((book.open([again], date(2027, 2, 1)), book.approved([again])), ([], [again]))
        book.forget(again)
        self.assertEqual(book.approved([again]), [])
        if os.name == "posix":
            self.assertEqual((self.folder / "discovered.json").stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
