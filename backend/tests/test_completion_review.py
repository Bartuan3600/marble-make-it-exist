import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock

from backend.executor.controller import scripted_model
from backend.executor.drivers import MacOSUIDriver, MockUIDriver
from backend.executor.hybrid_router import ActionRequest, HybridActionRouter
from backend.executor.review import ExpectedState


def yes(*args):
    return True


class Desktop(MockUIDriver):
    requires_approval = True

    def __init__(self, ignored=0):
        super().__init__()
        self.ignored = ignored
        self.frames = 0

    def screenshot(self):
        self.frames += 1
        return b"fictional pixels"

    def type_text(self, text, clear_first=False, submit=False):
        if self.ignored:
            self.ignored -= 1
            return
        super().type_text(text, clear_first, submit)


def setup(driver, calls=()):
    return HybridActionRouter(driver=driver, model_fn=scripted_model([
        *calls, ("ui_done", {"success": True, "message": "done"})]))


def expected(driver):
    return ExpectedState.from_step(
        {"app": driver.app_name, "anchor": {"label": "Amount", "role": "Edit"},
         "expected": {"value": "{{slot_1}}"}},
        window=driver.title, slots={"{{slot_1}}": "125.00"})


class ReviewTest(unittest.TestCase):
    def test_native_press_does_not_double_click_on_failure(self):
        driver = MacOSUIDriver(app_name="Desk", settle_s=0)
        driver.identity = (12, 4, "Desk")
        driver.snapshot = Desktop().observe()
        driver.targets = {"e4": "save"}
        driver._guard = Mock()
        driver._secure = Mock(return_value=False)
        driver.ax, driver.q = Mock(), Mock()
        driver.ax.AXUIElementCopyElementAtPosition.return_value = (0, "save")
        driver.ax.AXUIElementGetPid.return_value = (0, 12)
        driver.ax.AXUIElementPerformAction.return_value = 0
        point = driver.snapshot.element("e4").center
        driver.click(*point)
        driver.ax.AXUIElementPerformAction.assert_called_once_with("save", "AXPress")
        driver.ax.AXUIElementPerformAction.return_value = -25204
        with self.assertRaises(RuntimeError):
            driver.click(*point)
        driver.q.CGEventPost.assert_not_called()
        driver.ax.AXUIElementPerformAction.return_value = driver.ax.kAXErrorActionUnsupported
        driver.click(*point)
        self.assertEqual(driver.q.CGEventPost.call_count, 2)
        driver.ax.AXUIElementGetPid.return_value = (0, 14)
        with self.assertRaises(PermissionError):
            driver.click(*point)

    def test_instant_write_review_and_real_undo(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "Orders.csv"
            path.write_bytes(b"ID,Amount\n1,20\n")
            driver = Desktop()
            router = setup(driver)
            req = ActionRequest("Add order", file_path=str(path), rows=({"ID": "2", "Amount": "42"},),
                                expected=ExpectedState(document_hash="different"))
            trace = router.run(req, doc_approve_fn=yes)
            self.assertEqual(trace.tier, "document_api")
            self.assertEqual(trace.status, "review_required")
            self.assertFalse(trace.verified)
            self.assertTrue(trace.undo_token)
            self.assertEqual(driver.frames, 1)
            self.assertEqual(driver.log, [])
            self.assertEqual(router.undo(trace.undo_token).status, "undone")
            self.assertEqual(path.read_bytes(), b"ID,Amount\n1,20\n")

    def test_gate_then_live_dialog_and_final_frame(self):
        driver = Desktop()
        clicks = [("ui_click", {"target_id": "e4"})]
        req = ActionRequest("Save", requires_live_ui=True,
                            expected=ExpectedState(driver.app_name, driver.title, "Status", "Saved"))
        self.assertEqual(setup(driver, clicks).run(req).status, "needs_approval")
        self.assertEqual(driver.log, [])
        trace = setup(driver, clicks).run(req, approve_fn=yes)
        self.assertEqual(trace.tier, "ui_click")
        self.assertTrue(trace.verified)
        self.assertEqual(trace.corrections, 0)
        self.assertEqual(driver.frames, 3)
        self.assertEqual(trace.final_frame_hash, hashlib.sha256(b"fictional pixels").hexdigest())
        self.assertNotIn("fictional pixels", json.dumps(trace.to_dict()))

    def test_single_target_rechecked_after_each_pass(self):
        for ignored, attempts, success in [(0, 1, True), (1, 2, True), (3, 2, False)]:
            driver = Desktop(ignored)
            router = setup(driver)
            events = []
            router.on_review = events.append
            trace = router.run(ActionRequest("Fill amount", expected=expected(driver)), approve_fn=yes)
            self.assertEqual(events, trace.review_events)
            self.assertEqual(events[0]["phase"], "checking")
            self.assertEqual(events[1]["max_attempts"], 2)
            self.assertEqual(events[-1]["phase"], "verified" if success else "needs_undo")
            if success:
                self.assertEqual(events[-1]["healed_count"], 1)
            self.assertEqual(trace.verified, success)
            self.assertEqual(trace.corrections, attempts)
            self.assertEqual(driver.values["e3"], "125.00" if success else "")
            self.assertEqual(driver.values["e2"], "")
            self.assertEqual(driver.outbox, [])
            self.assertEqual(router.telemetry.local_scores[-1]["value"], float(success))
            if not success:
                self.assertIn("Undo", trace.final_message)
                self.assertIsNone(trace.undo_token)

    def test_missing_approval_changed_focus_and_dry_run_never_repair(self):
        def switch(action, decision, snapshot):
            driver.title = "Another window"
            return True

        for approve in (None, lambda *args: False, switch):
            driver = Desktop()
            trace = setup(driver).run(ActionRequest("Fill", expected=expected(driver)), approve_fn=approve)
            self.assertFalse(trace.verified)
            self.assertEqual(driver.log, [])
        driver = Desktop()
        setup(driver).run(ActionRequest("Plan", dry_run=True, expected=expected(driver)), approve_fn=yes)
        self.assertEqual(driver.frames, 0)
        self.assertEqual(driver.log, [])

    def test_model_done_without_evidence_and_unexpected_frame_fail_closed(self):
        for state in (None, ExpectedState(frame_hash="different"), ExpectedState("Other", "Window", "Amount", "5")):
            driver = Desktop()
            trace = setup(driver).run(ActionRequest("Check", expected=state), approve_fn=yes)
            self.assertFalse(trace.verified)
            self.assertEqual(driver.log, [])
