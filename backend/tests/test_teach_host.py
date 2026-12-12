"""Fictional files only. No desktop services, prompts or user directories."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

from backend.watch.teach_host import capture, eligible
from backend.watch.teach_kit import folder, plan, write_document


class TeachHost(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def cli(self, action, case, **kwargs):
        arg = dict(action=action, case=case, root=str(self.root), files=[], **kwargs)
        return json.loads(subprocess.check_output(
            [sys.executable, "-B", "-s", "-m", "backend.watch.teach_host", json.dumps(arg)],
            cwd=Path(__file__).resolve().parents[2]))

    def test_digest_required_and_verified_invoice_copy(self):
        template = folder(1) / "Invoice_Log.xlsx"
        before = template.read_bytes()
        offer = self.cli("plan", 1)["plan"]
        self.assertIn("error", self.cli("run", 1, digest="old"))
        self.assertFalse(list(self.root.iterdir()))
        dest = self.cli("run", 1, digest=offer["digest"])["output"]
        with ZipFile(dest) as book:
            sheet = book.read("xl/worksheets/sheet1.xml").decode()
            self.assertIn('r="C9" s="4" t="n"><v>2075.00</v>', sheet)
            self.assertIn("Moor &amp; Co. Advisory", sheet)
            self.assertIn("INV-904", sheet)
        self.assertEqual(template.read_bytes(), before)
        self.assertEqual([r[2] for r in offer["rows"]], ["1240.00", "318.50", "2075.00", "640.00", "1490.00"])

    def test_meeting_notes_drop_fills_each_briefing_once(self):
        files = sorted(folder(2).glob("*.txt"))[1:]
        offer = plan(files, 0, self.root)
        self.assertEqual(len(offer["rows"]), 3)
        dest = write_document(offer, self.root)
        with ZipFile(dest) as doc:
            xml = doc.read("word/document.xml").decode()
            for word in ["Isar Coffee Roasters", "Nordlicht Logistics", "Alpenbau Consulting", "Sabine Aigner"]:
                self.assertEqual(xml.count(word), 1)
            self.assertIn("Confirm access to the tracking dashboard", xml)

    def test_modified_mixed_or_duplicate_inputs_are_refused(self):
        pdf = sorted(folder(1).glob("*.pdf"))[0]
        fake = self.root / pdf.name
        fake.write_bytes(b"not an invoice")
        for paths in [[pdf, pdf], [pdf, next(folder(4).glob("*.eml"))], [fake]]:
            with self.assertRaises(ValueError):
                plan(paths, 1, self.root)

    def test_expenses_and_paid_conflict(self):
        form = self.cli("plan", 3)["plan"]
        self.assertEqual(form["confidence"]["executionMode"], "local_form")
        # Byte-identical bundled files are not a computed match: no percentage may appear.
        self.assertEqual(form["confidence"]["label"], "Bundled example · exact files")
        self.assertNotIn("percent", form["confidence"])
        self.assertEqual(sum(int(r[3].replace(",", "")) for r in form["rows"]) + 6249 + 6800, 37894)
        mail = self.cli("plan", 4)["plan"]["rows"]
        self.assertEqual(mail[0][1], "2026-12-15 14:00")
        self.assertEqual(mail[1][1], "2026-12-16 11:00")
        self.assertEqual(mail[2][:2], ["Conflict", "INV-897"])
        self.assertIn("error", self.cli("run", 3, digest=form["digest"]))

    def test_only_explicit_save_retains_a_capture(self):
        events = []

        def fake(path, apps, seconds, stop, on_session):
            self.assertEqual(apps, ["Numbers"])
            path.mkdir()
            on_session({"isRecording": True})
            self.assertTrue(stop())
            (path / "workflow.json").write_text(json.dumps({
                "version": 1, "apps": ["Numbers"], "steps": [{"kind": "paste", "app": "Numbers"}]}))

        def send(**event):
            events.append(event)

        capture(self.root, ["Numbers"], lambda: {}, send, fake)
        self.assertFalse(list(self.root.iterdir()))
        capture(self.root, ["Numbers"], lambda: {"save": "../Invoices"}, send, fake)
        self.assertEqual(events[-1], {"saved": "../Invoices"})
        self.assertEqual(len(list(self.root.glob("*/workflow.json"))), 1)
        self.assertEqual(eligible(self.root, ["Mail"]), {})
        self.assertEqual(len(eligible(self.root, ["Numbers"])), 1)
        self.assertNotIn("../Invoices", str(plan([], 1, self.root)))
        capture(self.root, ["Numbers"], lambda: {"save": "Another"}, send, fake)
        self.assertEqual(len(plan([], 1, self.root)["confidence"]["matchedSignals"]), 2)

    def test_no_capture_in_mock_mode(self):
        with patch.dict("os.environ", {"MOCK_MODE": "true"}), self.assertRaises(RuntimeError):
            capture(self.root, ["Numbers"], lambda: {})
        self.assertFalse(list(self.root.iterdir()))
