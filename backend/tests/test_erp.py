"""The ERP step: formats, one yes, read-back, Stop, Undo, and what happens when somebody or something interferes."""
from __future__ import annotations

import http.client
import json
import tempfile
import unittest
from pathlib import Path

from backend.erp.ledger import Ledger, LedgerError
from backend.erp.poster import HttpERP, Poster, erp_amount, erp_period
from backend.erp.runs import SAMPLE, commission_rows, load
from backend.erp.server import start


class Formats(unittest.TestCase):
    def test_period(self):
        for text in ("Nov 2026", "November 2026", "11/2026", "2026-11", "Nov. 2026"):
            self.assertEqual(erp_period(text), "11/2026", text)
        self.assertEqual(erp_period("März 2026"), "03/2026")
        for text in ("", "2026", "Q4 2026", "13/2026", "Nov", "Oct-Nov 2026"):
            self.assertIsNone(erp_period(text), text)

    def test_amount(self):
        for text in ("€1,240.00", "1.240,00 €", "1240.00", "1240", "EUR 1,240.00"):
            self.assertEqual(erp_amount(text), "1240.00", text)
        for text in ("", "$1,240.00", "-5.00", "1,240", "12.4", "1.24,00", "abc"):     # 1,240 can be two numbers
            self.assertIsNone(erp_amount(text), text)


class Posting(unittest.TestCase):
    def setUp(self):
        self.ledger = Ledger()
        self.poster = Poster(self.ledger)

    def postings(self):
        return self.ledger.state()["postings"]

    def test_one_yes_posts_all_four_and_reads_them_back(self):
        plan = self.poster.plan(SAMPLE)
        self.assertEqual(self.postings(), [], "a plan writes nothing")
        result = self.poster.run(plan, approved=plan.id)
        self.assertEqual((result.outcome, result.message), ("done", "4 posted, each one read back."))
        self.assertEqual([(p["statement"], p["period"], p["amount"]) for p in self.postings()],
                         [("COM-1101", "11/2026", "1240.00"), ("COM-1102", "11/2026", "860.50"),
                          ("COM-1103", "11/2026", "2315.00"), ("COM-1104", "11/2026", "640.00")])

    def test_no_yes_or_a_used_yes_posts_nothing(self):
        plan = self.poster.plan(SAMPLE)
        self.assertEqual(self.poster.run(plan, approved="").outcome, "failed")
        self.assertEqual(self.postings(), [])
        self.poster.run(plan, approved=plan.id)
        self.assertEqual(self.poster.run(plan, approved=plan.id).outcome, "failed")
        self.assertEqual(len(self.postings()), 4)

    def test_what_is_there_or_unclear_is_left_to_the_person(self):
        first = self.poster.plan(SAMPLE[:2])
        self.poster.run(first, approved=first.id)
        rows = [SAMPLE[0], {**SAMPLE[1], "amount": "€1.00"}, {**SAMPLE[2], "period": "autumn"}, SAMPLE[3], SAMPLE[3]]
        plan = self.poster.plan(rows)
        self.assertEqual([x.values["statement"] for x in plan.lines], ["COM-1104"])
        self.assertEqual(plan.left_out, [("COM-1101", "posted already"),
                                         ("COM-1102", "posted already with other values, please check"),
                                         ("COM-1103", "unclear: Period"), ("COM-1104", "twice in the list")])

    def test_stop_in_the_middle_leaves_a_clean_form_and_can_be_undone(self):
        poster = Poster(self.ledger, tell=lambda line: poster.stop() if "3 of 4" in line else None)
        plan = poster.plan(SAMPLE)
        result = poster.run(plan, approved=plan.id)
        self.assertEqual((result.outcome, result.message), ("stopped", "Stopped. 2 of 4 posted."))
        self.assertFalse(any(self.ledger.state()["draft"].values()))
        self.assertEqual(poster.undo(result).message, "2 reversed.")
        self.assertEqual([p["reverses"] for p in self.postings()], [None, None, 5002, 5001], "a ledger never deletes")
        again = poster.plan(SAMPLE)
        self.assertEqual(len(again.lines), 4)

    def test_a_person_in_the_form_wins(self):
        self.ledger.type("partner", "Mine")
        plan = self.poster.plan(SAMPLE)
        self.assertEqual(self.poster.run(plan, approved=plan.id).outcome, "failed")
        self.assertEqual(self.ledger.state()["draft"]["partner"], "Mine")

        class Interrupted(Ledger):
            def type(self, field, text):
                super().type(field, text)
                return super().type("partner", "Mine") if field == "period" else None
        ledger = Interrupted()
        poster = Poster(ledger)
        plan = poster.plan(SAMPLE)
        result = poster.run(plan, approved=plan.id)
        self.assertEqual(result.message, "Someone changed the form, so I left it. 0 of 4 posted.")
        self.assertEqual(ledger.state()["postings"], [])
        self.assertEqual(ledger.state()["draft"]["partner"], "Mine")

    def test_a_lost_answer_is_looked_up_and_never_posted_twice(self):
        class Lost(Ledger):
            def post(self):
                super().post()
                raise TimeoutError
        ledger = Lost()
        poster = Poster(ledger)
        plan = poster.plan(SAMPLE)
        self.assertEqual(poster.run(plan, approved=plan.id).outcome, "done")
        self.assertEqual(len(ledger.state()["postings"]), 4)

    def test_a_posting_that_reads_back_wrong_ends_the_run(self):
        class Rounds(Ledger):
            def post(self):
                self._draft["amount"] = "860.00" if self._draft["amount"] == "860.50" else self._draft["amount"]
                return super().post()
        ledger = Rounds()
        poster = Poster(ledger)
        plan = poster.plan(SAMPLE)
        result = poster.run(plan, approved=plan.id)
        self.assertEqual(result.outcome, "failed")
        self.assertIn("COM-1102 does not read back", result.message)
        self.assertEqual([x.state for x in result.lines], ["posted", "unsure", "pending", "pending"])

    def test_undo_touches_nothing_when_one_posting_was_changed(self):
        plan = self.poster.plan(SAMPLE)
        result = self.poster.run(plan, approved=plan.id)
        self.ledger.reverse(5002)
        self.assertEqual(self.poster.undo(result).outcome, "failed")
        self.assertEqual(len(self.postings()), 5)

    def test_the_ledger_refuses_the_wrong_format(self):
        for field, text in (("statement", "X"), ("partner", "Y"), ("period", "Nov 2026"), ("amount", "1.00")):
            self.ledger.type(field, text)
        with self.assertRaises(LedgerError):
            self.ledger.post()


class Page(unittest.TestCase):
    def setUp(self):
        self.server = start()
        self.port = self.server.server_address[1]
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def ask(self, method, path, body=None, **headers):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        self.addCleanup(conn.close)
        conn.request(method, path, body, headers)
        reply = conn.getresponse()
        return reply.status, reply.read()

    def test_the_whole_job_over_http(self):
        poster = Poster(HttpERP(f"http://127.0.0.1:{self.port}"))
        plan = poster.plan(SAMPLE)
        result = poster.run(plan, approved=plan.id)
        self.assertEqual(result.outcome, "done", result.message)
        self.assertEqual(poster.undo(result).message, "4 reversed.")
        self.assertIn(b"Practice ERP", self.ask("GET", "/")[1])

    def test_other_websites_cannot_post(self):
        kind = {"Content-Type": "application/json"}
        self.assertEqual(self.ask("POST", "/api/clear", "{}", **kind)[0], 200)
        self.assertEqual(self.ask("POST", "/api/clear", "{}", **kind, Origin="https://example.com")[0], 403)
        self.assertEqual(self.ask("POST", "/api/clear", "{}", **{"Content-Type": "text/plain"})[0], 403)
        self.assertEqual(self.ask("GET", "/api/state", Host="example.com")[0], 403)
        with self.assertRaises(ValueError):
            HttpERP("https://example.com")


class Runs(unittest.TestCase):
    def run_of(self, at, outcome, *rows, headers=("Statement", "Insurer", "Period", "Commission")):
        return {"startedAt": at, "outcome": outcome, "columns": [{"source": h, "destination": h} for h in headers],
                "rows": [{"caseID": r[0], "values": r, "state": state} for r, state in rows]}

    def test_only_checked_rows_of_the_newest_run_that_still_stands(self):
        row = lambda n: [f"COM-{n}", "Nordlicht", "Nov 2026", "€5.00"]  # noqa: E731
        runs = [self.run_of("2026-12-01T10:00:00Z", "done", (row(1), "verified")),
                self.run_of("2026-12-03T10:00:00Z", "undone", (row(3), "verified")),
                self.run_of("2026-12-02T10:00:00Z", "done", (row(2), "verified"), (row(9), "unverified")),
                self.run_of("2026-12-04T10:00:00Z", "done", (row(4), "verified"), headers=("Invoice", "Vendor", "Date", "Amount"))]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "table-runs.json"
            self.assertEqual(load(path), [])
            path.write_text(json.dumps(runs), "utf-8")
            self.assertEqual([r["statement"] for r in commission_rows(load(path))], ["COM-2"])


if __name__ == "__main__":
    unittest.main()
