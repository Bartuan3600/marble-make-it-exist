"""Replay actual Recorder output with synthetic apps and fresh documents."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from backend.executor.drivers import MockUIDriver
from backend.teach import Observation, compile_workflow
from backend.watch.teach_replay import describe, eligible, run


class LiveMock(MockUIDriver):
    requires_approval = True

    def screenshot(self):
        return self.observe().state_hash().encode()


class Replay(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.key = "a" * 32
        self.folder = self.root / self.key
        self.folder.mkdir()
        (self.folder / "name.txt").write_text("Tracking", encoding="utf-8")
        self.driver = LiveMock()
        self.driver.app_name = "Custom Desk"
        self.prompts, self.events = [], []

    def step(self, kind, label, revision=None):
        return Observation("Custom Desk", "Invoice INV-981 - Practice Desk", kind,
                           "Edit" if label in ("Due date", "Amount") else "Button", label,
                           clipboard_revision=revision)

    def prepare(self, events, matched=False):
        bp = compile_workflow(events)
        self.apps = bp.apps
        (self.folder / "workflow.json").write_text(bp.to_json(), encoding="utf-8")
        return describe(self.key, eligible(self.root, self.apps), {"percent": 85} if matched else None)

    def execute(self, desc, *args, allowed=None, approve=None, stopped=lambda: False):
        def confirm(title, detail):
            self.prompts.append((title, detail))
            return True if not approve else approve()
        return run(self.root, self.apps if allowed is None else allowed, desc,
                   dict(zip((i["id"] for i in desc["inputs"]), args)), confirm, lambda **e: self.events.append(e),
                   stopped, driver_factory=lambda **kw: self.driver, wait=lambda *a: None)

    def test_two_runs_with_unseen_values_in_a_non_demo_app(self):
        desc = self.prepare([self.step("click", "Amount"), self.step("type", "Amount"),
                             self.step("type", "Due date"), self.step("click", "Save")])
        for amount, date in [("577.92", "2027-01-15"), ("643.15", "2027-12-11")]:
            self.driver.status = "Draft"
            result = self.execute(desc, amount, date)
            self.assertEqual(self.driver.saved["e3"], amount)
            self.assertEqual(self.driver.saved["e2"], date)
            self.assertIn("3 actions", result["summary"])
        self.assertEqual(len(self.prompts), 6)

    def test_cross_app_copy_reuses_one_slot_without_reading_clipboard(self):
        desc = self.prepare([Observation("Source", "Case 35", "copy", "AXTextArea", "Text", clipboard_revision=15),
                             self.step("paste", "Due date", 15), self.step("paste", "Amount", 15)], True)
        self.assertEqual(len(desc["inputs"]), 1)
        self.assertEqual(desc["trigger"], 0)
        self.execute(desc, "new value")
        self.assertEqual([self.driver.values[i] for i in ("e2", "e3")], ["new value"] * 2)

    def test_matched_click_is_not_replayed(self):
        desc = self.prepare([self.step("click", "Save"), self.step("type", "Amount")], True)
        self.execute(desc, "22")
        self.assertFalse(self.driver.saved)
        self.assertEqual(len(self.prompts), 1)

    def test_fail_closed_before_first_action(self):
        desc = self.prepare([self.step("type", "Due date"), self.step("type", "Amount")])
        for args in [("missing",), ("ok", "line\nbreak")]:
            with self.assertRaises(ValueError):
                self.execute(desc, *args)
        with self.assertRaises(ValueError):
            self.execute(desc, "a", "b", allowed=[])
        with self.assertRaises(ValueError):
            self.execute(desc, "a", "b", stopped=lambda: True)
        with self.assertRaises(ValueError):
            self.execute(dict(desc, digest="stale"), "a", "b")
        self.assertEqual(self.driver.log, [])

    def test_deny_external_click_and_stop_before_next_field(self):
        desc = self.prepare([self.step("click", "Send to customer"), self.step("type", "Amount")])
        with self.assertRaises(ValueError):
            self.execute(desc, "50", approve=lambda: False)
        self.assertFalse(self.driver.log)
        self.assertFalse(self.driver.outbox)
        self.assertIn("Send to customer", self.prompts[0][0])

    def test_moved_window_ambiguous_control_and_focus_change(self):
        desc = self.prepare([self.step("type", "Amount")])
        title = self.driver.title
        self.driver.title = "Wrong desk"
        with self.assertRaises(ValueError):
            self.execute(desc, "30")
        self.driver.title = title
        self.driver._layout.append(("duplicate", "Edit", "Amount", (10, 10, 50, 20)))
        with self.assertRaises(ValueError):
            self.execute(desc, "30")
        self.driver._layout.pop()
        def move():
            self.driver.title = "Another window"
            return True
        with self.assertRaises(ValueError):
            self.execute(desc, "30", approve=move)
        self.assertFalse(self.driver.log)

    def test_interrupted_sequence_preserves_confirmed_step_only(self):
        desc = self.prepare([self.step("type", "Amount"), self.step("click", "Save")])
        with self.assertRaises(ValueError):
            self.execute(desc, "35", stopped=lambda: bool(self.events))
        self.assertEqual(self.driver.values["e3"], "35")
        self.assertFalse(self.driver.saved)

    def test_targeted_fix_requires_second_approval(self):
        desc = self.prepare([self.step("type", "Amount")])
        original = self.driver.type_text
        def damaged(*args, **kwargs):
            self.driver.type_text = original
            original("wrong")
        self.driver.type_text = damaged
        result = self.execute(desc, "31")
        self.assertEqual(result["fixes"], 1)
        self.assertEqual(len(self.prompts), 2)
        self.assertEqual(self.driver.values["e3"], "31")

    def table(self):
        return self.prepare([Observation("Ledger", "Orders.csv", "type", "AXCell", "A8", column="Client"),
                             Observation("Ledger", "Orders.csv", "type", "AXCell", "B8", column="Units")])

    def test_new_headers_order_and_multiple_fresh_files(self):
        desc = self.table()
        for i in range(2):
            file = self.root / f"orders{i}.csv"
            file.write_text("Units,Client\n1,Old\n", encoding="utf-8")
            output = self.execute(dict(desc, document=str(file)), "Fictional", str(i+3))
            self.assertEqual(Path(output["output"]).read_text().splitlines()[-1], f"{i+3},Fictional")
            self.assertEqual(file.read_text(), "Units,Client\n1,Old\n")
        self.assertFalse(self.driver.log)

    def test_table_refuses_wrong_headers_formulas_decline_and_changed_original(self):
        file = self.root / "source.csv"
        desc = dict(self.table(), document=str(file))
        file.write_text("Wrong,Client\n")
        with self.assertRaises(ValueError):
            self.execute(desc, "A", "3")
        file.write_text("Units,Client\n")
        for value, confirm in [("=1+1", None), ("A", lambda: False), ("A", lambda: file.write_text("changed"))]:
            with self.assertRaises(ValueError):
                self.execute(desc, value, "3", approve=confirm)
        self.assertFalse(list(self.root.glob("Result-*")))

    def test_host_prepares_and_routes_text_over_private_pipe(self):
        desc = self.prepare([Observation("NotesPad", "Today.txt", "type", "AXTextArea", "")])
        file = self.root / "next.txt"
        file.write_text("Notes\n")
        payload = dict(root=str(self.root), apps=self.apps, id=self.key, action="prepare")
        cmd = [sys.executable, "-B", "-m", "backend.watch.teach_host"]
        reply = json.loads(subprocess.check_output(cmd + [json.dumps(payload)]))
        self.assertEqual(reply["recording"], desc)
        payload.update(action="replay", trigger=-1, digest=desc["digest"], document=str(file))
        with subprocess.Popen(cmd + [json.dumps(payload)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              text=True, encoding="utf-8") as proc:
            proc.stdin.write(json.dumps({"values": {"{{slot_1}}": "New note"}}) + "\n")
            proc.stdin.flush()
            prompt = json.loads(proc.stdout.readline())["approval"]
            proc.stdin.write(json.dumps({"approve": prompt["id"]}) + "\n")
            proc.stdin.flush()
            answer = json.loads(proc.stdout.readline())
            self.assertIn("New note", Path(answer["output"]).read_text())
            self.assertEqual(file.read_text(), "Notes\n")
            self.assertEqual(proc.wait(timeout=10), 0)
