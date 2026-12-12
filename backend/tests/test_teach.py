import json
import os
import unittest
from pathlib import Path
from unittest.mock import patch

from backend.teach import Observation, Recorder, WorkflowBlueprint, compile_workflow
from backend.watch.teach_mac import record


class TeachTest(unittest.TestCase):
    def test_swift_recording_payload(self):
        feed = []
        recorder = Recorder(on_session=feed.append, name="Orders")
        recorder.start(["A", "B"])
        recorder.capture(Observation("A", "Source", "copy"))
        recorder.capture(Observation("B", "Target", "click", role="visual", crop="private.tiff"))
        recorder.stop()
        self.assertEqual([s["isRecording"] for s in feed], [True, True, True, False])
        self.assertEqual(feed[-1]["activeApps"], ["B", "A"])
        self.assertEqual(feed[-1]["capturedSteps"][1]["anchorKind"], "screenshot_crop")
        self.assertNotIn("private.tiff", json.dumps(feed))

    def test_scoped_recording_and_roundtrip(self):
        session = Recorder()
        source = Observation("Preview", "Order 42.pdf", "copy", "AXTextField", "Order ID",
                             clipboard_revision=7, after="1.jpg")
        self.assertFalse(session.capture(source))
        session.start(["Preview", "Excel"])
        self.assertFalse(session.capture(Observation("Mail", "Inbox", "click")))
        self.assertFalse(session.capture(Observation("Excel", "Secret", "type", secure=True)))
        self.assertTrue(session.capture(source))
        session.capture(Observation("Excel", "Book 3.xlsx", "paste", "AXCell", "C4", column="ID",
                                    clipboard_revision=7))
        session.capture(Observation("Excel", "Book 3.xlsx", "click", "AXButton", "Save",
                                    before="2.jpg", after="3.jpg", crop="tile.tiff"))
        result = session.stop()
        self.assertFalse(session.capture(source))
        data = result.to_json()
        self.assertEqual(result, WorkflowBlueprint.from_json(data))
        self.assertEqual(result.apps, ["Preview", "Excel"])
        self.assertEqual(result.executionMode, "hybrid")
        copy, paste, click = result.steps
        self.assertEqual(copy["anchor"]["document"], "field")
        self.assertEqual(copy["slot"], "{{slot_1}}")
        self.assertEqual(paste["expected"]["value"], copy["slot"])
        self.assertEqual(paste["anchor"]["row"], "nextEmpty")
        self.assertNotIn("C4", data)
        self.assertEqual(click["anchor"]["window"]["title"], "Book {number}.xlsx")
        self.assertEqual(click["anchor"]["crop"], "tile.tiff")
        self.assertEqual(click["expected"], {"frame": "3.jpg"})
        self.assertNotIn("Order ID", json.dumps(session.telemetry.local_spans))

    def test_changed_clipboard_and_new_inputs_are_independent(self):
        plan = compile_workflow([
            Observation("A", "A.md", "copy", clipboard_revision=1),
            Observation("B", "B.csv", "paste", column="Total", id_column="ID", clipboard_revision=2),
            Observation("C", "C.docx", "type")])
        self.assertEqual(len({s["slot"] for s in plan.steps}), 3)
        self.assertEqual(plan.steps[0]["anchor"]["document"], "listItem")
        self.assertEqual(plan.steps[1]["anchor"]["row"], "matchingID")
        self.assertEqual(plan.steps[2]["anchor"]["document"], "paragraph")

    def test_off_by_default_and_no_empty_replays(self):
        with patch.dict(os.environ, {"MOCK_MODE": "true"}), self.assertRaises(RuntimeError):
            record(Path("unused"), ["Excel"])
        session = Recorder()
        session.start(["Excel"])
        with self.assertRaises(ValueError):
            session.stop()
        self.assertFalse(session.active)
        with self.assertRaises(ValueError):
            session.stop()
