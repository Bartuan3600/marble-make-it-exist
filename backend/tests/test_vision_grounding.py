"""Tests for the Set-of-Mark vision grounding fallback (#164). Fixtures are synthetic (fictional invoice)."""

import json
import unittest

from backend.executor.controller import LLMClickController, scripted_model
from backend.executor.drivers import MockUIDriver, resolve_target
from backend.executor.models import RiskLevel, UIAction, UIElement, UISnapshot
from backend.executor.safety import SafetyGate
from backend.executor.vision_grounding import (Detection, LocalOmniParserDetector, Screenshot, StaticDetector,
                                               VisionFallbackDriver, clip_rect, detections_to_elements,
                                               ground_snapshot, iou, needs_grounding, normalize_box,
                                               omniparser_items_to_detections, reading_order, to_screen_rect,
                                               vision_opted_in)

SCREEN_W, SCREEN_H = 1280, 800
FULL = Screenshot(SCREEN_W, SCREEN_H, (0, 0, SCREEN_W, SCREEN_H), b"\x89PNG-fake")


def _norm(x, y, w, h, iw=SCREEN_W, ih=SCREEN_H):
    return (x / iw, y / ih, (x + w) / iw, (y + h) / ih)


# What a parser would see on MockUIDriver's invoice window (same pixels as its hidden layout).
INVOICE_DETECTIONS = [
    Detection(_norm(550, 300, 96, 32), "button", "Pay now", 0.91),
    Detection(_norm(120, 300, 96, 32), "button", "Save", 0.95),
    Detection(_norm(230, 300, 150, 32), "button", "Send to customer", 0.93),
    Detection(_norm(120, 170, 240, 28), "input", "Due date", 0.88),
    Detection(_norm(120, 120, 240, 28), "text", "INV-204", 0.97, interactable=False),
    Detection(_norm(400, 300, 130, 32), "button", "Delete invoice", 0.9),
]


class BlindInvoiceDriver(MockUIDriver):
    """The invoice window, but accessibility returns nothing (scanned PDF / canvas UI)."""

    def observe(self):
        snap = super().observe()
        return UISnapshot(snap.window_title, snap.app_name, snap.width, snap.height, ())


def _vision_driver(detections=INVOICE_DETECTIONS, enabled=True, base=None, capture=None):
    det = StaticDetector(detections)
    drv = VisionFallbackDriver(base or BlindInvoiceDriver(), capture or (lambda: FULL), det, enabled=enabled)
    return drv, det


class GeometryTests(unittest.TestCase):
    def test_all_box_formats_normalize_to_the_same_box(self):
        want = (0.25, 0.5, 0.5, 0.75)
        self.assertEqual(normalize_box((0.25, 0.5, 0.5, 0.75), "xyxy_norm", 800, 400), want)
        self.assertEqual(normalize_box((200, 200, 400, 300), "xyxy_px", 800, 400), want)
        self.assertEqual(normalize_box((200, 200, 200, 100), "xywh_px", 800, 400), want)
        self.assertEqual(normalize_box((0.375, 0.625, 0.25, 0.25), "cxcywh_norm", 800, 400), want)

    def test_normalize_clamps_and_orders(self):
        self.assertEqual(normalize_box((1.2, 0.9, -0.1, 0.1), "xyxy_norm", 10, 10), (0.0, 0.1, 1.0, 0.9))

    def test_normalize_rejects_bad_input(self):
        with self.assertRaises(ValueError):
            normalize_box((0, 0, 1, 1), "polygon", 10, 10)
        with self.assertRaises(ValueError):
            normalize_box((0, 0, 1), "xyxy_norm", 10, 10)
        with self.assertRaises(ValueError):
            normalize_box((0, 0, 1, 1), "xyxy_norm", 0, 10)

    def test_window_offset_and_hidpi_scale_map_to_screen_pixels(self):
        # 2x Retina capture of a 400x300 window at screen (100, 50): image is 800x600.
        shot = Screenshot(800, 600, (100, 50, 400, 300))
        norm = normalize_box((200, 100, 400, 160), "xyxy_px", shot.width, shot.height)
        self.assertEqual(to_screen_rect(norm, shot.region), (200, 100, 100, 30))

    def test_clip_rect(self):
        self.assertEqual(clip_rect((-10, 790, 30, 30), SCREEN_W, SCREEN_H), (0, 790, 20, 10))
        self.assertIsNone(clip_rect((1300, 10, 20, 20), SCREEN_W, SCREEN_H))

    def test_iou_and_reading_order(self):
        self.assertAlmostEqual(iou((0, 0, 10, 10), (5, 0, 10, 10)), 50 / 150)
        self.assertEqual(iou((0, 0, 10, 10), (20, 20, 5, 5)), 0.0)
        rects = [(300, 102, 50, 20), (10, 200, 50, 20), (10, 100, 50, 20)]  # same row despite a 2px jitter
        self.assertEqual(reading_order(rects), [2, 0, 1])


class ElementTests(unittest.TestCase):
    def test_elements_are_numbered_v1_in_reading_order_with_centers(self):
        els = detections_to_elements(INVOICE_DETECTIONS, FULL, SCREEN_W, SCREEN_H)
        self.assertEqual([e.id for e in els], ["v1", "v2", "v3", "v4", "v5", "v6"])
        self.assertEqual([e.name for e in els],
                         ["INV-204", "Due date", "Save", "Send to customer", "Delete invoice", "Pay now"])
        save = next(e for e in els if e.name == "Save")
        self.assertEqual((save.role, save.bounds, save.center), ("Button", (120, 300, 96, 32), (168, 316)))
        self.assertEqual(els[1].role, "Edit")

    def test_filters_low_confidence_tiny_offscreen_unlabelled_static_and_duplicates(self):
        dets = [
            Detection(_norm(10, 10, 100, 30), "button", "OK", 0.9),
            Detection(_norm(12, 11, 100, 30), "button", "OK dup", 0.5),          # duplicate, less confident
            Detection(_norm(300, 10, 100, 30), "button", "Ghost", 0.1),          # low confidence
            Detection(_norm(500, 10, 2, 2), "icon", "dot", 0.9),                 # tiny
            Detection((1.1, 0.1, 1.3, 0.2), "button", "Offscreen", 0.9),        # clamps to a zero-width edge
            Detection(_norm(700, 10, 100, 30), "image", "", 0.9, interactable=False),  # static, no label
        ]
        els = detections_to_elements(dets, FULL, SCREEN_W, SCREEN_H)
        self.assertEqual([e.name for e in els], ["OK"])

    def test_labels_are_untrusted_data_control_chars_and_length_stripped(self):
        dets = [Detection(_norm(10, 10, 100, 30), "text", "Total\x00\n\tdue " + "x" * 300, 0.9)]
        el = detections_to_elements(dets, FULL, SCREEN_W, SCREEN_H)[0]
        self.assertTrue(el.name.startswith("Total due x"))
        self.assertLessEqual(len(el.name), 120)
        self.assertNotIn("\n", el.name)

    def test_max_elements_cap(self):
        dets = [Detection(_norm(10 + 40 * i, 10, 30, 30), "icon", f"i{i}", 0.9) for i in range(20)]
        self.assertEqual(len(detections_to_elements(dets, FULL, SCREEN_W, SCREEN_H, max_elements=5)), 5)

    def test_ground_snapshot_keeps_uia_elements_and_fills_only_gaps(self):
        uia = UIElement("e1", "Button", "Open", (10, 10, 100, 30))
        base = UISnapshot("Scan.pdf - Viewer", "Viewer", SCREEN_W, SCREEN_H,
                          (uia, UIElement("e2", "Document", "", (0, 60, SCREEN_W, 700))))
        dets = [Detection(_norm(10, 10, 100, 30), "button", "Open", 0.9),       # already known from UIA
                Detection(_norm(200, 400, 200, 24), "text", "IBAN DE00 0000", 0.8)]
        snap = ground_snapshot(base, FULL, dets)
        self.assertEqual([(e.id, e.name) for e in snap.elements], [("e1", "Open"), ("v1", "IBAN DE00 0000")])
        self.assertEqual((snap.window_title, snap.width, snap.height), ("Scan.pdf - Viewer", SCREEN_W, SCREEN_H))

    def test_needs_grounding(self):
        empty = UISnapshot("w", "a", 10, 10, ())
        unnamed = UISnapshot("w", "a", 10, 10, (UIElement("e1", "Document", "", (0, 0, 5, 5)),))
        named = UISnapshot("w", "a", 10, 10, (UIElement("e1", "Button", "OK", (0, 0, 5, 5)),))
        self.assertTrue(needs_grounding(empty))
        self.assertTrue(needs_grounding(unnamed))
        self.assertFalse(needs_grounding(named))


class OmniParserFormatTests(unittest.TestCase):
    def test_parses_parsed_content_list_and_skips_garbage(self):
        items = [{"type": "text", "bbox": [0.1, 0.2, 0.3, 0.25], "interactivity": False, "content": "Total"},
                 {"type": "icon", "bbox": [0.5, 0.5, 0.55, 0.56], "interactivity": True, "content": "Print"},
                 {"type": "icon", "bbox": [0.1, "x", 0.2, 0.3]}, {"bbox": [0, 0, 1]}, "junk", None]
        dets = omniparser_items_to_detections(items)
        self.assertEqual([(d.kind, d.label, d.interactable) for d in dets],
                         [("text", "Total", False), ("icon", "Print", True)])
        self.assertEqual(omniparser_items_to_detections({"not": "a list"}), [])

    def test_local_detector_refuses_non_loopback_urls(self):
        for url in ("https://parser.example.com/parse/", "http://10.0.0.5:8000/parse/", "http://user:pw@127.0.0.1/"):
            with self.assertRaises(ValueError):
                LocalOmniParserDetector(url)
        LocalOmniParserDetector("http://127.0.0.1:8000/parse/")


class DriverTests(unittest.TestCase):
    def test_off_by_default_never_captures(self):
        captured = []
        drv = VisionFallbackDriver(BlindInvoiceDriver(), lambda: captured.append(1) or FULL,
                                   StaticDetector(INVOICE_DETECTIONS), enabled=None)  # env not set in tests
        self.assertEqual(drv.observe().elements, ())
        self.assertEqual(captured, [])
        self.assertEqual(drv.last_source, "accessibility")

    def test_opt_in_env_flag(self):
        self.assertTrue(vision_opted_in({"ETC_VISION_GROUNDING": "1"}))
        self.assertTrue(vision_opted_in({"ETC_VISION_GROUNDING": "true"}))
        self.assertFalse(vision_opted_in({"ETC_VISION_GROUNDING": "0"}))
        self.assertFalse(vision_opted_in({}))

    def test_skips_vision_when_accessibility_is_usable(self):
        drv, det = _vision_driver(base=MockUIDriver())
        snap = drv.observe()
        self.assertEqual(snap.elements[0].id, "e1")
        self.assertEqual(det.calls, 0)
        self.assertEqual(drv.last_source, "accessibility")

    def test_grounds_blind_window_and_resolves_v_ids(self):
        drv, det = _vision_driver()
        snap = drv.observe()
        self.assertEqual(det.calls, 1)
        self.assertEqual(drv.last_source, "vision")
        self.assertIn('[v3] Button "Save" @(120,300,96,32)', snap.to_prompt_text())
        self.assertEqual(resolve_target(UIAction("click", target_id="v3"), snap), (168, 316))

    def test_snapshot_and_trace_hold_no_pixels(self):
        drv, _ = _vision_driver()
        snap = drv.observe()
        self.assertFalse(any(isinstance(v, (bytes, Screenshot)) for v in vars(snap).values()))
        ctl = LLMClickController(drv, scripted_model([("ui_done", {"success": True, "message": "ok"})]))
        dumped = json.dumps(ctl.run("look").to_dict())
        self.assertNotIn("PNG", dumped)

    def test_missing_capture_or_crashing_parser_degrades_to_plain_snapshot(self):
        drv, _ = _vision_driver(capture=lambda: None)
        self.assertEqual((drv.observe().elements, drv.last_source), ((), "vision-unavailable"))

        def boom(_shot):
            raise RuntimeError("parser down")
        drv = VisionFallbackDriver(BlindInvoiceDriver(), lambda: FULL, boom, enabled=True)
        self.assertEqual((drv.observe().elements, drv.last_source), ((), "vision-unavailable"))

    def test_actions_pass_through_to_base_driver(self):
        drv, _ = _vision_driver()
        drv.click(168, 316)
        drv.type_text("x")
        drv.hotkey(["ctrl", "s"])
        drv.scroll("down", 2)
        self.assertEqual(drv.base.status, "Saved")
        self.assertEqual(drv.base.scroll_offset, 2)
        self.assertEqual(drv.foreground_title(), drv.base.title)


class GateAndLoopTests(unittest.TestCase):
    def test_gate_treats_vision_elements_like_uia(self):
        drv, _ = _vision_driver()
        snap, gate = drv.observe(), SafetyGate()
        by_name = {e.name: e.id for e in snap.elements}
        safe = gate.check(UIAction("click", target_id=by_name["Save"]), snap, 0, snap.window_title)
        self.assertEqual((safe.risk, safe.coords), (RiskLevel.SAFE, (168, 316)))
        for risky in ("Send to customer", "Delete invoice", "Pay now"):
            d = gate.check(UIAction("click", target_id=by_name[risky]), snap, 0, snap.window_title)
            self.assertIs(d.risk, RiskLevel.REVIEW, risky)
        self.assertIs(gate.check(UIAction("click", target_id="v99"), snap, 0).risk, RiskLevel.BLOCKED)
        # a raw x,y click landing on a vision box is gated by that box's label too
        self.assertIs(gate.check(UIAction("click", x=598, y=316), snap, 0).risk, RiskLevel.REVIEW)

    def test_llm_loop_clicks_save_on_a_blind_window(self):
        drv, _ = _vision_driver()
        model = scripted_model([("ui_click", {"target_id": "v2", "reason": "focus due date"}),
                                ("ui_type", {"text": "2026-12-19", "reason": "date"}),
                                ("ui_click", {"target_id": "v3", "reason": "save"}),
                                ("ui_done", {"success": True, "message": "saved"})])
        trace = LLMClickController(drv, model).run("Set the due date and save")
        self.assertEqual(trace.status, "done")
        self.assertEqual(drv.base.saved.get("e2"), "2026-12-19")
        self.assertEqual(trace.steps[2].resolved_coords, (168, 316))

    def test_llm_loop_stops_before_sending_without_approval(self):
        drv, _ = _vision_driver()
        model = scripted_model([("ui_click", {"target_id": "v4", "reason": "send it"})])
        trace = LLMClickController(drv, model).run("Send the invoice")
        self.assertEqual(trace.status, "needs_approval")
        self.assertEqual(drv.base.outbox, [])


if __name__ == "__main__":
    unittest.main()
