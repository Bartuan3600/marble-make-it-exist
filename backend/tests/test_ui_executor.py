"""Tests for the LLM-steerable UI click executor (MockUIDriver, SafetyGate, controller loop)."""

import json
import sys
import unittest

from backend.executor.controller import (LLM_TOOLS_SCHEMA, LLMClickController, parse_tool_call, scripted_model,
                                         ToolCallError)
from backend.executor.drivers import MacOSUIDriver, MockUIDriver, WindowsUIDriver, resolve_target, utf16_units, vk_for
from backend.executor.models import RiskLevel, UIAction, UIElement, UISnapshot
from backend.executor.safety import SafetyGate


def _ctl(calls, driver=None, max_steps=8):
    driver = driver or MockUIDriver()
    return driver, LLMClickController(driver, scripted_model(calls), SafetyGate(max_steps=max_steps))


class ModelTests(unittest.TestCase):
    def test_prompt_text_is_numbered_and_compact(self):
        text = MockUIDriver().observe().to_prompt_text()
        self.assertIn('[e4] Button "Save" @(120,300,96,32)', text)
        self.assertIn('[e1] Edit "Invoice number" @(120,120,240,28) value="INV-204"', text)
        self.assertTrue(text.startswith('Window: "Invoice INV-204'))

    def test_state_hash_ignores_timestamp(self):
        a = UISnapshot("w", "a", 10, 10, (), timestamp_ms=1)
        b = UISnapshot("w", "a", 10, 10, (), timestamp_ms=2)
        self.assertEqual(a.state_hash(), b.state_hash())

    def test_unknown_kind_rejected(self):
        with self.assertRaises(ValueError):
            UIAction("drag")


class ResolveTests(unittest.TestCase):
    def test_target_id_resolves_to_center(self):
        snap = MockUIDriver().observe()
        self.assertEqual(resolve_target(UIAction("click", target_id="e4"), snap), (168, 316))
        self.assertEqual(resolve_target(UIAction("click", target_id="e2"), snap), (240, 184))

    def test_target_id_preferred_over_pixels(self):
        snap = MockUIDriver().observe()
        self.assertEqual(resolve_target(UIAction("click", target_id="e4", x=1, y=1), snap), (168, 316))

    def test_coordinates_fallback_and_unknown_id(self):
        snap = MockUIDriver().observe()
        self.assertEqual(resolve_target(UIAction("click", x=5, y=6), snap), (5, 6))
        self.assertIsNone(resolve_target(UIAction("click", target_id="e99"), snap))


class SafetyGateTests(unittest.TestCase):
    def setUp(self):
        self.gate = SafetyGate()
        self.snap = MockUIDriver().observe()

    def test_safe_click(self):
        d = self.gate.check(UIAction("click", target_id="e4"), self.snap, 0, self.snap.window_title)
        self.assertIs(d.risk, RiskLevel.SAFE)
        self.assertEqual(d.coords, (168, 316))

    def test_risky_labels_need_review(self):
        for eid in ("e5", "e6", "e7"):
            d = self.gate.check(UIAction("click", target_id=eid), self.snap, 0)
            self.assertIs(d.risk, RiskLevel.REVIEW, eid)

    def test_risky_label_by_coordinates_and_german_terms(self):
        d = self.gate.check(UIAction("click", x=600, y=310), self.snap, 0)  # inside "Pay now"
        self.assertIs(d.risk, RiskLevel.REVIEW)
        for label in ("Abschicken", "Löschen", "Jetzt bezahlen", "Senden", "Confirm transfer", "Submit"):
            self.assertIsNotNone(self.gate.risky_label(label), label)
        for label in ("Sender", "Paste", "Payload preview", "Save"):
            self.assertIsNone(self.gate.risky_label(label), label)

    def test_bounds(self):
        for x, y in ((1280, 10), (10, 800), (-1, 5)):
            d = self.gate.check(UIAction("click", x=x, y=y), self.snap, 0)
            self.assertIs(d.risk, RiskLevel.BLOCKED, (x, y))
        self.assertIs(self.gate.check(UIAction("click", x=1279, y=799), self.snap, 0).risk, RiskLevel.SAFE)

    def test_focus_guard_and_max_steps(self):
        self.assertIs(self.gate.check(UIAction("click", target_id="e4"), self.snap, 0, "Other").risk,
                      RiskLevel.BLOCKED)
        self.assertIs(self.gate.check(UIAction("click", target_id="e4"), self.snap, 8).risk, RiskLevel.BLOCKED)

    def test_hotkeys_and_submit(self):
        self.assertIs(self.gate.check(UIAction("hotkey", keys=("ctrl", "s")), self.snap, 0).risk, RiskLevel.SAFE)
        self.assertIs(self.gate.check(UIAction("hotkey", keys=("alt", "F4")), self.snap, 0).risk, RiskLevel.REVIEW)
        self.assertIs(self.gate.check(UIAction("type", text="x", submit=True), self.snap, 0).risk, RiskLevel.REVIEW)

    def test_unknown_or_disabled_target_blocked(self):
        self.assertIs(self.gate.check(UIAction("click", target_id="e42"), self.snap, 0).risk, RiskLevel.BLOCKED)
        snap = UISnapshot("w", "a", 100, 100, (UIElement("e1", "Button", "Save", (0, 0, 10, 10), enabled=False),))
        self.assertIs(self.gate.check(UIAction("click", target_id="e1"), snap, 0).risk, RiskLevel.BLOCKED)


class ControllerLoopTests(unittest.TestCase):
    def test_full_loop_click_type_verify_done(self):
        driver, ctl = _ctl([
            ("ui_click", {"target_id": "e2", "reason": "focus due date"}),
            ("ui_type", {"text": "2026-12-19", "reason": "enter date"}),
            ("ui_type", {"text": "120.00", "target_id": "e3", "clear_first": True, "reason": "amount"}),
            ("ui_click", {"target_id": "e4", "reason": "save"}),
            ("ui_done", {"success": True, "message": "saved"}),
        ])
        trace = ctl.run("Set due date and amount, then save")
        self.assertEqual(trace.status, "done")
        self.assertEqual(driver.saved, {"e1": "INV-204", "e2": "2026-12-19", "e3": "120.00"})
        self.assertEqual(driver.status, "Saved")
        self.assertEqual([s.tool_name for s in trace.steps], ["ui_click", "ui_type", "ui_type", "ui_click", "ui_done"])
        self.assertEqual(trace.steps[0].resolved_coords, (240, 184))
        self.assertTrue(all(s.changed for s in trace.steps[:4]))
        self.assertTrue(all(s.risk == "safe" for s in trace.steps))
        json.dumps(trace.to_dict())  # trace is serialisable for Langfuse/UI

    def test_model_sees_new_observation_after_each_action(self):
        seen = []
        inner = scripted_model([("ui_click", {"target_id": "e4", "reason": "save"}),
                                ("ui_done", {"success": True, "message": "ok"})])

        def model_fn(messages, tools):
            seen.append(messages[-1]["content"])
            return inner(messages, tools)

        LLMClickController(MockUIDriver(), model_fn).run("save")
        self.assertIn('value="Saved"', json.loads(seen[1])["observation"])

    def test_review_action_refused_without_approval(self):
        for eid, attr in (("e5", "outbox"), ("e6", "deleted"), ("e7", "payments")):
            driver, ctl = _ctl([("ui_click", {"target_id": eid, "reason": "x"})])
            trace = ctl.run("do it")
            self.assertEqual(trace.status, "needs_approval", eid)
            self.assertFalse(getattr(driver, attr), eid)
            self.assertEqual(driver.log, [])

    def test_review_action_declined_and_approved(self):
        driver, ctl = _ctl([("ui_click", {"target_id": "e5", "reason": "send"})])
        trace = ctl.run("send", approve_fn=lambda a, d, s: False)
        self.assertEqual(trace.status, "declined")
        self.assertEqual(driver.outbox, [])

        asked = []
        driver, ctl = _ctl([("ui_click", {"target_id": "e5", "reason": "send"}),
                            ("ui_done", {"success": True, "message": "sent"})])
        trace = ctl.run("send", approve_fn=lambda a, d, s: asked.append(d.reason) or True)
        self.assertEqual(trace.status, "done")
        self.assertEqual(driver.outbox, ["INV-204"])
        self.assertTrue(trace.steps[0].approved)
        self.assertIn("send", asked[0])

    def test_out_of_bounds_rejected_and_reported_to_model(self):
        driver, ctl = _ctl([("ui_click", {"x": 5000, "y": 10, "reason": "oops"}),
                            ("ui_done", {"success": False, "message": "gave up"})])
        trace = ctl.run("click")
        self.assertEqual(driver.log, [])
        self.assertEqual(trace.steps[0].risk, "blocked")
        self.assertIn("outside screen", trace.steps[0].message)
        self.assertEqual(trace.status, "failed")

    def test_focus_change_aborts(self):
        driver = MockUIDriver()
        inner = scripted_model([("ui_click", {"target_id": "e4", "reason": "save"})])

        def model_fn(messages, tools):
            driver.title = "Phishing - Bank Login"  # another window grabbed focus while the model thought
            return inner(messages, tools)

        trace = LLMClickController(driver, model_fn).run("save")
        self.assertEqual(trace.status, "blocked")
        self.assertIn("focus changed", trace.final_message)
        self.assertEqual(driver.log, [])

    def test_max_steps_guard(self):
        driver, ctl = _ctl([("ui_scroll", {"direction": "down", "reason": "look"})] * 50, max_steps=3)
        trace = ctl.run("scroll forever")
        self.assertEqual(trace.status, "max_steps")
        self.assertEqual(len(trace.steps), 3)
        self.assertEqual(driver.scroll_offset, 9)

    def test_default_max_steps_is_eight(self):
        driver = MockUIDriver()
        trace = LLMClickController(driver, scripted_model([("ui_observe", {})] * 50)).run("loop")
        self.assertEqual((trace.status, len(trace.steps)), ("max_steps", 8))

    def test_dry_run_plans_without_mutation(self):
        driver, ctl = _ctl([
            ("ui_click", {"target_id": "e2", "reason": "focus"}),
            ("ui_type", {"text": "2026-12-19", "reason": "date"}),
            ("ui_click", {"target_id": "e5", "reason": "send"}),
            ("ui_done", {"success": True, "message": "planned"}),
        ])
        trace = ctl.run("plan", dry_run=True, approve_fn=lambda *a: True)
        self.assertEqual(trace.status, "done")
        self.assertTrue(trace.dry_run)
        self.assertEqual(driver.log, [])
        self.assertEqual(driver.values["e2"], "")
        self.assertEqual(driver.outbox, [])
        self.assertEqual(trace.steps[0].resolved_coords, (240, 184))
        self.assertFalse(any(s.executed for s in trace.steps))

    def test_bad_model_output_never_reaches_driver(self):
        driver = MockUIDriver()
        trace = LLMClickController(driver, lambda m, t: {"content": "I would click Save"}).run("save")
        self.assertEqual(trace.status, "error")
        self.assertEqual(driver.log, [])
        with self.assertRaises(ToolCallError):
            parse_tool_call({"tool_calls": [{"function": {"name": "rm_rf", "arguments": "{}"}}]})
        with self.assertRaises(ToolCallError):
            parse_tool_call({"tool_calls": [{"function": {"name": "ui_click", "arguments": "{nope"}}]})


class SchemaAndDriverTests(unittest.TestCase):
    def test_tool_schema_is_openai_compatible(self):
        names = [t["function"]["name"] for t in LLM_TOOLS_SCHEMA]
        self.assertEqual(names, ["ui_observe", "ui_click", "ui_type", "ui_hotkey", "ui_scroll", "ui_done"])
        for t in LLM_TOOLS_SCHEMA:
            self.assertEqual(t["type"], "function")
            self.assertEqual(t["function"]["parameters"]["type"], "object")
        json.dumps(LLM_TOOLS_SCHEMA)

    def test_platform_drivers(self):
        with self.assertRaises(NotImplementedError):
            MacOSUIDriver().observe()
        if not sys.platform.startswith("win"):
            with self.assertRaises(RuntimeError):
                WindowsUIDriver()

    def test_key_helpers(self):
        self.assertEqual(vk_for("ctrl"), 0x11)
        self.assertEqual(vk_for("s"), ord("S"))
        self.assertEqual(vk_for("F4"), 0x73)
        self.assertEqual(utf16_units("€"), [0x20AC])
        self.assertEqual(len(utf16_units("😀")), 2)


if __name__ == "__main__":
    unittest.main()
