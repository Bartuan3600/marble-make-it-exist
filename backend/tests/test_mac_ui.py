"""Tests for the macOS executor path (#164). Helper calls are faked; the live OCR test runs only on a Mac with
Xcode command line tools and needs no permission (it reads a generated, fictional PDF)."""

import shutil
import sys
import tempfile
import unittest
from pathlib import Path

from backend.executor.controller import LLMClickController, scripted_model
from backend.executor.mac_ui import (AppleVisionDetector, MacHelperError, MacSafetyGate, MacUIDriver,
                                     mac_vision_driver, ocr_file, parse_helper_output, snapshot_from_observe)
from backend.executor.models import RiskLevel, UIAction, UISnapshot
from backend.executor.vision_grounding import Screenshot, ground_snapshot

SCREEN = [1440, 900]
WINDOW = [100, 50, 800, 600]


class FakeHelper:
    """Stands in for the compiled Swift helper: records calls, answers like it."""

    def __init__(self, elements=(), items=(), title="Scan.pdf - Preview", errors=None):
        self.calls, self.elements, self.items, self.title = [], list(elements), list(items), title
        self.errors = errors or {}

    def __call__(self, args):
        self.calls.append(list(args))
        if args[0] in self.errors:
            raise MacHelperError("denied", self.errors[args[0]])
        if args[0] == "observe":
            return {"app": "Preview", "title": self.title, "screen": SCREEN, "window": WINDOW,
                    "ax_trusted": True, "elements": self.elements}
        if args[0] == "front":
            return {"app": "Preview", "title": self.title}
        if args[0] == "ocr-screen":
            return {"items": self.items}
        return {"ok": True}


def _ocr_item(x1, y1, x2, y2, text):  # normalized to the window region
    return {"type": "text", "bbox": [x1, y1, x2, y2], "content": text, "confidence": 1.0, "interactivity": True}


SCANNED_ITEMS = [_ocr_item(0.1, 0.1, 0.3, 0.14, "Invoice INV-2026-0042"),
                 _ocr_item(0.1, 0.5, 0.2, 0.55, "Save"),
                 _ocr_item(0.4, 0.5, 0.6, 0.55, "Send to customer")]


class ParseTests(unittest.TestCase):
    def test_helper_output_errors_carry_codes(self):
        self.assertEqual(parse_helper_output('{"ok": true}\n'), {"ok": True})
        with self.assertRaises(MacHelperError) as ctx:
            parse_helper_output('{"error": "no", "code": "accessibility-permission"}', 2)
        self.assertEqual(ctx.exception.code, "accessibility-permission")
        for bad in ("", "not json", "[1]"):
            with self.assertRaises(MacHelperError):
                parse_helper_output(bad)

    def test_observe_json_becomes_numbered_snapshot_and_drops_offscreen(self):
        data = {"app": "Numbers", "title": "Invoices", "screen": SCREEN, "window": WINDOW, "elements": [
            {"role": "Button", "name": "Save", "bounds": [120, 300, 96, 32], "enabled": True},
            {"role": "Edit", "name": "Amount", "bounds": [120, 200, 200, 28], "value": "199,00", "focused": True},
            {"role": "Button", "name": "Other display", "bounds": [-900, 100, 80, 30]},
            {"role": "Button", "name": "Zero", "bounds": [10, 10, 0, 30]}, "junk"]}
        snap, window = snapshot_from_observe(data)
        self.assertEqual(window, tuple(WINDOW))
        self.assertEqual((snap.width, snap.height, snap.app_name), (1440, 900, "Numbers"))
        self.assertEqual([(e.id, e.name) for e in snap.elements], [("e1", "Save"), ("e2", "Amount")])
        self.assertEqual((snap.elements[1].value, snap.elements[1].focused), ("199,00", True))


class DriverTests(unittest.TestCase):
    def test_actions_map_to_helper_commands(self):
        fake = FakeHelper()
        drv = MacUIDriver(fake)
        drv.click(10, 20)
        drv.click(10, 20, "right", double=True)
        drv.type_text("19.12.2026", clear_first=True, submit=True)
        drv.hotkey(["Command", "S"])
        drv.scroll("down", 2)
        self.assertEqual(fake.calls, [["click", "10", "20", "left", "1"], ["click", "10", "20", "right", "2"],
                                      ["type", "19.12.2026", "clear", "submit"], ["hotkey", "cmd+s"],
                                      ["scroll", "down", "2"]])
        self.assertEqual(drv.foreground_title(), "Scan.pdf - Preview")

    def test_vision_grounds_a_scanned_pdf_window_in_screen_points(self):
        fake = FakeHelper(items=SCANNED_ITEMS)
        drv = mac_vision_driver(enabled=True, run=fake)
        snap = drv.observe()
        self.assertEqual(drv.last_source, "vision")
        self.assertIn(["ocr-screen", "100", "50", "800", "600"], fake.calls)
        save = next(e for e in snap.elements if e.name == "Save")
        self.assertEqual(save.bounds, (180, 350, 80, 30))  # 100 + 0.1*800, 50 + 0.5*600
        self.assertEqual(save.center, (220, 365))

    def test_ax_elements_win_and_vision_stays_off(self):
        fake = FakeHelper(elements=[{"role": "Button", "name": "Save", "bounds": [120, 300, 96, 32]}],
                          items=SCANNED_ITEMS)
        drv = mac_vision_driver(enabled=True, run=fake)
        self.assertEqual([e.id for e in drv.observe().elements], ["e1"])
        self.assertNotIn("ocr-screen", [c[0] for c in fake.calls])

    def test_missing_screen_recording_degrades_to_ax_snapshot(self):
        fake = FakeHelper(items=SCANNED_ITEMS, errors={"ocr-screen": "screen-recording-permission"})
        drv = mac_vision_driver(enabled=True, run=fake)
        self.assertEqual((drv.observe().elements, drv.last_source), ((), "vision-unavailable"))

    def test_off_by_default(self):
        fake = FakeHelper(items=SCANNED_ITEMS)
        mac_vision_driver(enabled=False, run=fake).observe()
        self.assertNotIn("ocr-screen", [c[0] for c in fake.calls])

    def test_loop_needs_approval_before_send_on_mac(self):
        fake = FakeHelper(items=SCANNED_ITEMS)
        drv = mac_vision_driver(enabled=True, run=fake)
        send = next(e.id for e in drv.observe().elements if e.name == "Send to customer")
        trace = LLMClickController(drv, scripted_model([("ui_click", {"target_id": send, "reason": "send"})]),
                                   MacSafetyGate()).run("Send it")
        self.assertEqual(trace.status, "needs_approval")
        self.assertNotIn("click", [c[0] for c in fake.calls])

    def test_detector_uses_region(self):
        fake = FakeHelper(items=SCANNED_ITEMS)
        dets = AppleVisionDetector(fake)(Screenshot(10, 10, (1, 2, 3, 4)))
        self.assertEqual(fake.calls, [["ocr-screen", "1", "2", "3", "4"]])
        self.assertEqual(len(dets), 3)


class MacGateTests(unittest.TestCase):
    def test_mac_close_quit_delete_shortcuts_need_review(self):
        snap, gate = UISnapshot("w", "a", 100, 100, ()), MacSafetyGate()
        for keys in (("cmd", "w"), ("Command", "Q"), ("cmd", "backspace"), ("meta", "return")):
            self.assertIs(gate.check(UIAction("hotkey", keys=keys), snap, 0).risk, RiskLevel.REVIEW, keys)
        self.assertIs(gate.check(UIAction("hotkey", keys=("cmd", "s")), snap, 0).risk, RiskLevel.SAFE)
        self.assertIs(gate.check(UIAction("hotkey", keys=("alt", "f4")), snap, 0).risk, RiskLevel.REVIEW)


def _fictional_invoice_pdf(path: Path) -> None:
    lines = [(72, 80, "Invoice INV-2026-0042"), (72, 140, "Due date 19.12.2026"), (72, 200, "Save"),
             (300, 200, "Send to customer")]
    content = "BT /F1 18 Tf\n" + "".join(f"1 0 0 1 {x} {792 - y} Tm ({t}) Tj\n" for x, y, t in lines) + "ET"
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> "
            "/Contents 5 0 R >>", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            f"<< /Length {len(content)} >>\nstream\n{content}\nendstream"]
    out, offsets = b"%PDF-1.4\n", []
    for i, obj in enumerate(objs, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n{obj}\nendobj\n".encode()
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    out += "".join(f"{o:010d} 00000 n \n" for o in offsets).encode()
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    path.write_bytes(out)


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "needs macOS + Xcode command line tools")
class LiveAppleVisionTests(unittest.TestCase):
    def test_ocr_reads_a_scanned_invoice_and_grounds_clickable_boxes(self):
        with tempfile.TemporaryDirectory() as tmp:
            pdf = Path(tmp) / "invoice.pdf"
            _fictional_invoice_pdf(pdf)
            dets = ocr_file(str(pdf))
        labels = [d.label for d in dets]
        self.assertIn("Save", labels)
        self.assertIn("Send to customer", labels)
        self.assertTrue(any("INV-2026-0042" in t for t in labels), labels)
        # Pretend the page fills a 612x792 window at (0, 0): "Save" lands near its PDF position (72, ~190).
        base = UISnapshot("invoice.pdf - Preview", "Preview", 1440, 900, ())
        snap = ground_snapshot(base, Screenshot(612, 792, (0, 0, 612, 792)), dets)
        save = next(e for e in snap.elements if e.name == "Save")
        self.assertLess(abs(save.bounds[0] - 72), 6)
        self.assertLess(abs(save.center[1] - 194), 10)
        send = next(e for e in snap.elements if e.name == "Send to customer")
        gate = MacSafetyGate()
        self.assertIs(gate.check(UIAction("click", target_id=send.id), snap, 0).risk, RiskLevel.REVIEW)
        self.assertIs(gate.check(UIAction("click", target_id=save.id), snap, 0).risk, RiskLevel.SAFE)


if __name__ == "__main__":
    unittest.main()
