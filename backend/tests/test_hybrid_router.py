"""Tests for the Hybrid Action Router (#165): Tier-1 Document APIs (#150) + Tier-2 UI Clicks (#160).

Pure stdlib, fictional fixtures only; runs identically on macOS, Windows, and Linux.
"""
from __future__ import annotations

import json
import tempfile
import unittest
import zipfile
from pathlib import Path
from typing import Sequence

from backend.executor.controller import scripted_model
from backend.executor.doc_adapters import DocumentAdapterRegistry, _extract_pdf_text_stdlib
from backend.executor.drivers import MacOSUIDriver, MockUIDriver
from backend.executor.hybrid_router import (
    TIER_DOCUMENT_API,
    TIER_UI_CLICK,
    ActionRequest,
    HybridActionRouter,
)
from backend.telemetry.langfuse_client import TelemetryClient


def _make_sample_xlsx(path: Path) -> None:
    content_types = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>'
    )
    workbook = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheets><sheet name="Invoices" sheetId="1" r:id="rId1" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"/></sheets>'
        '</workbook>'
    )
    sheet1 = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheetData>'
        '<row r="1">'
        '<c r="A1" t="inlineStr"><is><t>Invoice</t></is></c>'
        '<c r="B1" t="inlineStr"><is><t>Customer</t></is></c>'
        '<c r="C1" t="inlineStr"><is><t>Amount</t></is></c>'
        '</row>'
        '<row r="2">'
        '<c r="A2" t="inlineStr"><is><t>INV-201</t></is></c>'
        '<c r="B2" t="inlineStr"><is><t>Birch &amp; Co</t></is></c>'
        '<c r="C2"><v>120.00</v></c>'
        '</row>'
        '</sheetData>'
        '</worksheet>'
    )
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", content_types)
        zf.writestr("xl/workbook.xml", workbook)
        zf.writestr("xl/worksheets/sheet1.xml", sheet1)


def _make_sample_docx(path: Path) -> None:
    doc_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:body>'
        '<w:p><w:r><w:t>Customer: ____</w:t></w:r></w:p>'
        '<w:tbl>'
        '<w:tr>'
        '<w:tc><w:p><w:r><w:t>Invoice</w:t></w:r></w:p></w:tc>'
        '<w:tc><w:p><w:r><w:t>Amount</w:t></w:r></w:p></w:tc>'
        '</w:tr>'
        '<w:tr>'
        '<w:tc><w:p><w:r><w:t>INV-201</w:t></w:r></w:p></w:tc>'
        '<w:tc><w:p><w:r><w:t>120.00</w:t></w:r></w:p></w:tc>'
        '</w:tr>'
        '</w:tbl>'
        '</w:body>'
        '</w:document>'
    )
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("word/document.xml", doc_xml)


def _make_sample_pdf(path: Path, lines: Sequence[str]) -> None:
    ops = "\n".join(f"({ln}) Tj 0 -18 Td" for ln in lines)
    stream = f"BT /F1 12 Tf 72 720 Td {ops} ET".encode("latin-1")
    pdf = (
        b"%PDF-1.4\n"
        b"1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n"
        b"2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n"
        b"3 0 obj << /Type /Page /Parent 2 0 R /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >> endobj\n"
        b"4 0 obj << /Length " + str(len(stream)).encode("ascii") + b" >>\nstream\n"
        + stream + b"\nendstream endobj\n"
        b"5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n"
        b"%%EOF\n"
    )
    path.write_bytes(pdf)


class Tier1DocumentRoutingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.telemetry = TelemetryClient()
        self.driver = MockUIDriver()
        self.router = HybridActionRouter(
            documents=DocumentAdapterRegistry(),
            driver=self.driver,
            model_fn=scripted_model([("ui_done", {"success": True, "message": "ui ok"})]),
            telemetry=self.telemetry,
        )

    def tearDown(self):
        self.tmp.cleanup()

    def test_xlsx_tier1_write_verify_and_byte_exact_undo(self):
        xlsx = self.root / "Invoices_Fictional.xlsx"
        _make_sample_xlsx(xlsx)
        original_bytes = xlsx.read_bytes()

        req = ActionRequest(
            goal="Append invoice INV-204 to Excel workbook",
            file_path=str(xlsx),
            rows=({"Invoice": "INV-204", "Customer": "Maple Studio", "Amount": "240.50"},),
            sheet_or_section="Invoices",
        )
        # 1. Refused without explicit approval
        no_approval = self.router.run(req)
        self.assertEqual(no_approval.tier, TIER_DOCUMENT_API)
        self.assertEqual(no_approval.status, "needs_approval")
        self.assertEqual(xlsx.read_bytes(), original_bytes)
        self.assertEqual(self.driver.log, [])  # Tier-2 never touched

        # 2. Approved Tier-1 write + read-back verification
        trace = self.router.run(req, doc_approve_fn=lambda _r, _d: True)
        self.assertEqual(trace.tier, TIER_DOCUMENT_API)
        self.assertEqual(trace.status, "done")
        self.assertTrue(trace.verified)
        self.assertIsNotNone(trace.undo_token)
        self.assertNotEqual(trace.before_hash, trace.after_hash)
        self.assertEqual(self.driver.log, [])

        read_after = self.router.documents.read(str(xlsx), "Invoices")
        self.assertEqual(len(read_after.rows), 2)
        self.assertEqual(read_after.rows[-1], {"Invoice": "INV-204", "Customer": "Maple Studio", "Amount": "240.50"})

        # 3. Byte-for-byte Undo restores original file and appends undo phase to timeline
        undone = self.router.undo(trace.undo_token)
        self.assertEqual(undone.status, "undone")
        self.assertEqual(xlsx.read_bytes(), original_bytes)
        self.assertEqual([e.phase for e in undone.timeline],
                         ["notice", "recall", "ask", "verify", "review", "review", "undo"])
        json.dumps(undone.to_dict())

    def test_docx_tier1_table_and_field_write_verify_and_undo(self):
        docx = self.root / "Summary_Fictional.docx"
        _make_sample_docx(docx)
        original_bytes = docx.read_bytes()

        req = ActionRequest(
            goal="Fill customer field and add invoice row to Word file",
            file_path=str(docx),
            rows=({"Invoice": "INV-205", "Amount": "310.00"},),
            fields={"Customer": "Cedar Labs"},
        )
        trace = self.router.run(req, doc_approve_fn=lambda _r, _d: True)
        self.assertEqual(trace.tier, TIER_DOCUMENT_API)
        self.assertEqual(trace.status, "done")
        self.assertTrue(trace.verified)
        read_after = self.router.documents.read(str(docx))
        self.assertEqual(read_after.fields.get("Customer"), "Cedar Labs")
        self.assertEqual(read_after.rows[-1], {"Invoice": "INV-205", "Amount": "310.00"})

        undone = self.router.undo(trace.undo_token)
        self.assertEqual(undone.status, "undone")
        self.assertEqual(docx.read_bytes(), original_bytes)

    def test_csv_and_markdown_tier1_roundtrip_and_dry_run(self):
        csv_file = self.root / "log.csv"
        csv_file.write_text("Invoice,Amount\nINV-101,95.00\n", encoding="utf-8")
        md_file = self.root / "notes.md"
        md_file.write_text("| Invoice | Amount |\n| --- | --- |\n| INV-101 | 95.00 |\n", encoding="utf-8")

        dry = self.router.run(
            ActionRequest(goal="Dry-run add CSV row", file_path=str(csv_file),
                          rows=({"Invoice": "INV-102", "Amount": "150.00"},), dry_run=True),
            doc_approve_fn=lambda _r, _d: True,
        )
        self.assertEqual(dry.status, "done")
        self.assertIsNone(dry.undo_token)
        self.assertNotIn("INV-102", csv_file.read_text(encoding="utf-8"))

        md_trace = self.router.run(
            ActionRequest(goal="Append row to Markdown table", file_path=str(md_file),
                          rows=({"Invoice": "INV-102", "Amount": "150.00"},)),
            doc_approve_fn=lambda _r, _d: True,
        )
        self.assertEqual(md_trace.status, "done")
        self.assertTrue(md_trace.verified)
        self.assertIn("| INV-102 | 150.00 |", md_file.read_text(encoding="utf-8"))

    def test_pdf_extract_uses_tier1_and_pdf_write_falls_back_to_tier2(self):
        pdf = self.root / "INV-204_Fictional.pdf"
        _make_sample_pdf(pdf, ["Invoice: INV-204", "Customer: Linden Works", "Amount: 420.00"])

        extract_trace = self.router.run(ActionRequest(goal="Read invoice fields from PDF", file_path=str(pdf)))
        self.assertEqual(extract_trace.tier, TIER_DOCUMENT_API)
        self.assertEqual(extract_trace.status, "done")
        self.assertEqual(extract_trace.extracted_data["fields"]["Invoice"], "INV-204")
        self.assertEqual(extract_trace.extracted_data["fields"]["Amount"], "420.00")
        # Also verify pure-stdlib extractor works on machines without pymupdf (e.g. stock macOS/Linux)
        stdlib_text = _extract_pdf_text_stdlib(pdf.read_bytes())
        self.assertIn("Invoice: INV-204", stdlib_text)
        self.assertIn("Amount: 420.00", stdlib_text)

        # Writing to a PDF falls back to Tier-2 UI click executor
        driver = MockUIDriver()
        router = HybridActionRouter(
            driver=driver,
            model_fn=scripted_model([
                ("ui_click", {"target_id": "e4", "reason": "save via UI"}),
                ("ui_done", {"success": True, "message": "saved in PDF viewer"}),
            ]),
        )
        write_pdf = router.run(ActionRequest(
            goal="Update PDF form field",
            file_path=str(pdf),
            fields={"Amount": "420.00"},
        ))
        self.assertEqual(write_pdf.tier, TIER_UI_CLICK)
        self.assertTrue(write_pdf.fallback_from_tier1)
        self.assertEqual(write_pdf.status, "done")
        self.assertEqual(driver.status, "Saved")

    def test_locked_office_file_falls_back_to_tier2_or_blocks_when_fallback_disabled(self):
        xlsx = self.root / "Budget_Fictional.xlsx"
        _make_sample_xlsx(xlsx)
        (self.root / "~$Budget_Fictional.xlsx").write_text("lock", encoding="utf-8")

        req = ActionRequest(
            goal="Append row to open Excel file",
            file_path=str(xlsx),
            rows=({"Invoice": "INV-206", "Customer": "Oak Co", "Amount": "88.00"},),
            allow_ui_fallback=True,
        )
        decision = self.router.decide_route(req)
        self.assertEqual(decision.tier, TIER_UI_CLICK)
        self.assertTrue(decision.fallback_from_tier1)

        no_fallback = ActionRequest(
            goal="Append row to open Excel file",
            file_path=str(xlsx),
            rows=({"Invoice": "INV-206", "Customer": "Oak Co", "Amount": "88.00"},),
            allow_ui_fallback=False,
        )
        blocked = self.router.run(no_fallback, doc_approve_fn=lambda _r, _d: True)
        self.assertEqual(blocked.tier, TIER_DOCUMENT_API)
        self.assertEqual(blocked.status, "blocked")
        self.assertIn("lock", blocked.final_message.lower())

    def test_formula_injection_refused_in_xlsx_write(self):
        xlsx = self.root / "Safe_Fictional.xlsx"
        _make_sample_xlsx(xlsx)
        original = xlsx.read_bytes()
        trace = self.router.run(
            ActionRequest(goal="Append formula row", file_path=str(xlsx),
                          rows=({"Invoice": "=CMD()", "Customer": "Test", "Amount": "10"},)),
            doc_approve_fn=lambda _r, _d: True,
        )
        self.assertEqual(trace.status, "failed")
        self.assertIn("Formula", trace.final_message)
        self.assertEqual(xlsx.read_bytes(), original)


class Tier2FallbackAndSafetyTests(unittest.TestCase):
    def test_live_ui_action_routes_to_tier2_and_enforces_safety_gate(self):
        driver = MockUIDriver()
        telemetry = TelemetryClient()
        router = HybridActionRouter(
            driver=driver,
            model_fn=scripted_model([
                ("ui_click", {"target_id": "e5", "reason": "click Send to customer"}),
                ("ui_done", {"success": True, "message": "sent"}),
            ]),
            telemetry=telemetry,
        )
        req = ActionRequest(goal="Click Send to customer in ribbon", requires_live_ui=True)

        # Without approval, SafetyGate refuses before touching the driver
        refused = router.run(req)
        self.assertEqual(refused.tier, TIER_UI_CLICK)
        self.assertEqual(refused.status, "needs_approval")
        self.assertEqual(driver.outbox, [])
        self.assertEqual([e.phase for e in refused.timeline], ["notice", "recall", "ask", "verify"])

        # With approval, executes and verifies
        router_ok = HybridActionRouter(
            driver=driver,
            model_fn=scripted_model([
                ("ui_click", {"target_id": "e5", "reason": "click Send to customer"}),
                ("ui_done", {"success": True, "message": "sent"}),
            ]),
            telemetry=telemetry,
        )
        approved = router_ok.run(req, approve_fn=lambda _a, _d, _s: True)
        self.assertEqual(approved.tier, TIER_UI_CLICK)
        self.assertEqual(approved.status, "done")
        self.assertEqual(driver.outbox, ["INV-204"])
        self.assertTrue(approved.verified)
        self.assertTrue(any(s["name"] == "hybrid.verify" for s in telemetry.local_spans))
        self.assertTrue(any(sc["name"] == "action_verified" and sc["value"] == 1.0 for sc in telemetry.local_scores))
        json.dumps(approved.to_dict())

    def test_macos_driver_without_explicit_target_is_unavailable(self):
        router = HybridActionRouter(
            driver=MacOSUIDriver(),
            model_fn=scripted_model([("ui_done", {"success": True, "message": "done"})]),
        )
        trace = router.run(ActionRequest(goal="Click ribbon button on macOS", requires_live_ui=True))
        self.assertEqual(trace.tier, TIER_UI_CLICK)
        self.assertEqual(trace.status, "blocked")
        self.assertIn("unavailable", trace.final_message.lower())
        json.dumps(trace.to_dict())

    def test_undo_conflict_guard_does_not_clobber_newer_edit(self):
        with tempfile.TemporaryDirectory() as td:
            csv_file = Path(td) / "sheet.csv"
            csv_file.write_text("Invoice,Amount\nINV-1,10\n", encoding="utf-8")
            router = HybridActionRouter()
            trace = router.run(
                ActionRequest(goal="Add row", file_path=str(csv_file),
                              rows=({"Invoice": "INV-2", "Amount": "20"},)),
                doc_approve_fn=lambda _r, _d: True,
            )
            self.assertEqual(trace.status, "done")
            # Simulate human making a newer edit
            csv_file.write_text("Invoice,Amount\nINV-1,10\nINV-2,20\nINV-3,30\n", encoding="utf-8")
            undone = router.undo(trace.undo_token)
            self.assertNotEqual(undone.status, "undone")
            self.assertIn("INV-3", csv_file.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
