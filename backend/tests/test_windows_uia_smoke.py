"""Windows UIA integration tests and repeatable live Windows smoke check (#163).

Cross-platform unit tests run everywhere (macOS, Linux, Windows). The live Windows smoke check opens
a fictional local WinForms window titled like an Excel/Word/PDF document, observes it via live
Windows UIA, verifies SafetyGate + verified SendInput click/type + state_hash change, and closes it.

Run the live smoke check on Windows with:
    ETC_LIVE_WIN_UIA=1 python -m pytest -q backend/tests/test_windows_uia_smoke.py
or:
    python -m backend.tests.test_windows_uia_smoke --live
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from typing import Dict, List, Optional, Sequence

from backend.executor.controller import LLMClickController, scripted_model
from backend.executor.drivers import (
    WindowsUIDriver,
    classify_windows_app,
    normalize_uia_nodes,
    normalize_uia_role,
    parse_native_uia_payload,
)
from backend.executor.models import RiskLevel, UIAction, UISnapshot
from backend.executor.safety import SafetyGate


class _ScriptedSnapshotDriver:
    """In-memory UIDriver backed by normalized UIA node lists (cross-platform test harness)."""

    def __init__(self, title: str, app_name: str, nodes: Sequence[Dict], width: int = 1920, height: int = 1080) -> None:
        self.title = title
        self.app_name = app_name
        self.width = width
        self.height = height
        self.nodes = [dict(n) for n in nodes]
        self.focused_idx: Optional[int] = None
        self.log: List[str] = []

    def foreground_title(self) -> str:
        return self.title

    def observe(self) -> UISnapshot:
        els = normalize_uia_nodes(self.nodes, self.width, self.height)
        return UISnapshot(self.title, self.app_name, self.width, self.height, tuple(els))

    def _hit_node(self, x: int, y: int) -> Optional[int]:
        snap = self.observe()
        for idx, el in enumerate(snap.elements):
            bx, by, bw, bh = el.bounds
            if bx <= x < bx + bw and by <= y < by + bh:
                return idx
        return None

    def click(self, x: int, y: int, button: str = "left", double: bool = False) -> None:
        self.log.append(f"click {button} @({x},{y})")
        snap = self.observe()
        hit = None
        for el in snap.elements:
            bx, by, bw, bh = el.bounds
            if bx <= x < bx + bw and by <= y < by + bh:
                hit = el
                break
        if hit is None:
            return
        for idx, node in enumerate(self.nodes):
            name = node.get("name") or node.get("automation_id") or ""
            if name == hit.name and normalize_uia_role(node.get("role", "")) == hit.role:
                for other in self.nodes:
                    other["focused"] = False
                node["focused"] = True
                self.focused_idx = idx
                if hit.name == "Save":
                    for status_node in self.nodes:
                        if status_node.get("name") == "Status":
                            status_node["value"] = "Saved"
                return

    def type_text(self, text: str, clear_first: bool = False, submit: bool = False) -> None:
        self.log.append(f"type {text!r}")
        if self.focused_idx is None:
            return
        node = self.nodes[self.focused_idx]
        cur = str(node.get("value") or "")
        node["value"] = text if clear_first else cur + text

    def hotkey(self, keys: Sequence[str]) -> None:
        self.log.append("hotkey " + "+".join(keys))

    def scroll(self, direction: str, amount: int = 3) -> None:
        self.log.append(f"scroll {direction} {amount}")


class UIANormalizationTests(unittest.TestCase):
    def test_role_normalization_across_backends(self):
        self.assertEqual(normalize_uia_role("ButtonControl"), "Button")
        self.assertEqual(normalize_uia_role("ControlType.DataItem"), "DataItem")
        self.assertEqual(normalize_uia_role("ControlType.Edit"), "Edit")
        self.assertEqual(normalize_uia_role("Document"), "Document")

    def test_classify_excel_word_pdf_windows(self):
        self.assertEqual(classify_windows_app("EXCEL.EXE", "Invoices_Q4.xlsx - Excel", "XLMAIN"), "Excel")
        self.assertEqual(classify_windows_app("WINWORD.EXE", "Client_Brief.docx - Word", "OpusApp"), "Word")
        self.assertEqual(classify_windows_app("Acrobat.exe", "INV-204.pdf - Adobe Acrobat"), "PDF")
        self.assertEqual(classify_windows_app("msedge.exe", "INV-204.pdf - Microsoft Edge"), "PDF")
        self.assertEqual(classify_windows_app("", "Invoices_Fictional.xlsx - Excel (Smoke)", "WindowsForms10"), "Excel")
        self.assertEqual(classify_windows_app("", "Report_Fictional.docx - Word (Smoke)", ""), "Word")

    def test_excel_word_pdf_nodes_are_filtered_clamped_deduped_and_stable(self):
        raw_nodes = [
            # Out-of-order nodes (bottom button listed before top formula bar)
            {"role": "ControlType.Button", "name": "Save", "bounds": (100, 420, 96, 32), "enabled": True},
            {"role": "ControlType.Button", "name": "Save", "bounds": (100, 420, 96, 32), "enabled": True},  # duplicate
            {"role": "ControlType.Edit", "name": "Formula Bar", "bounds": (120, 80, 600, 26), "value": "=SUM(B2:B4)"},
            {"role": "DataItemControl", "name": "B2", "bounds": (220, 180, 120, 24), "value": "120.00"},
            {"role": "TabItemControl", "name": "Invoices", "bounds": (60, 760, 90, 24)},
            {"role": "PaneControl", "name": "Ribbon", "bounds": (0, 0, 1920, 120)},  # non-interactive container
            {"role": "ButtonControl", "name": "Hidden", "bounds": (10, 10, 80, 20), "is_offscreen": True},
            {"role": "EditControl", "name": "Zero", "bounds": (10, 10, 0, 20)},
            {"role": "ButtonControl", "name": "Clipped", "bounds": (-10, 20, 60, 30)},
            {"role": "TextControl", "name": "", "bounds": (50, 50, 40, 20)},  # empty decorative text dropped
            {"role": "EditControl", "name": "", "automation_id": "txtDueDate", "bounds": (120, 240, 200, 28)},
        ]
        els_a = normalize_uia_nodes(raw_nodes, 1920, 1080)
        els_b = normalize_uia_nodes(list(reversed(raw_nodes)), 1920, 1080)
        self.assertEqual(els_a, els_b)
        self.assertEqual([e.id for e in els_a], [f"e{i}" for i in range(1, len(els_a) + 1)])
        names = [e.name for e in els_a]
        self.assertEqual(names, ["Clipped", "Formula Bar", "B2", "txtDueDate", "Save", "Invoices"])
        self.assertEqual(els_a[0].bounds, (0, 20, 50, 30))
        self.assertEqual(els_a[1].value, "=SUM(B2:B4)")
        self.assertEqual(els_a[2].value, "120.00")

    def test_parse_native_uia_payload_handles_list_and_single_node(self):
        single = json.dumps({
            "class_name": "OpusApp",
            "nodes": {"role": "ControlType.Document", "name": "Brief.docx", "bounds": [40, 100, 800, 600],
                      "enabled": True, "value": "Draft text", "focused": True, "is_offscreen": False},
        })
        cls, els = parse_native_uia_payload(single, 1920, 1080)
        self.assertEqual(cls, "OpusApp")
        self.assertEqual(len(els), 1)
        self.assertEqual((els[0].id, els[0].role, els[0].name, els[0].focused), ("e1", "Document", "Brief.docx", True))

        bad_bounds = json.dumps({
            "class_name": "XLMAIN",
            "nodes": [
                {"role": "ControlType.Button", "name": "Bad", "bounds": [float("inf"), 0, 10, 10]},
                {"role": "ControlType.Button", "name": "Zoom in", "bounds": [100, 100, 40, 24]},
            ],
        })
        _cls, els2 = parse_native_uia_payload(bad_bounds, 1920, 1080)
        self.assertEqual([e.name for e in els2], ["Zoom in"])


class ExcelWordPdfControllerTests(unittest.TestCase):
    def test_excel_uia_click_type_verify_and_safety_gate(self):
        nodes = [
            {"role": "ControlType.Edit", "name": "Due date", "bounds": (100, 120, 220, 28), "value": ""},
            {"role": "ControlType.DataItem", "name": "B2", "bounds": (100, 170, 140, 24), "value": "120.00"},
            {"role": "ControlType.Button", "name": "Save", "bounds": (100, 240, 96, 32)},
            {"role": "ControlType.Button", "name": "Delete row", "bounds": (220, 240, 110, 32)},
            {"role": "ControlType.Text", "name": "Status", "bounds": (100, 300, 240, 22), "value": "Draft"},
        ]
        driver = _ScriptedSnapshotDriver("Invoices_Fictional.xlsx - Excel", "Excel", nodes)
        snap = driver.observe()
        due_id = next(e.id for e in snap.elements if e.name == "Due date")
        save_id = next(e.id for e in snap.elements if e.name == "Save")
        delete_id = next(e.id for e in snap.elements if e.name == "Delete row")

        ctl = LLMClickController(driver, scripted_model([
            ("ui_type", {"target_id": due_id, "text": "2026-12-19", "clear_first": True, "reason": "fill due date"}),
            ("ui_click", {"target_id": save_id, "reason": "save workbook"}),
            ("ui_done", {"success": True, "message": "updated workbook"}),
        ]), SafetyGate())
        trace = ctl.run("Enter due date and save in Excel")
        self.assertEqual(trace.status, "done")
        self.assertTrue(trace.steps[0].changed)
        self.assertTrue(trace.steps[1].changed)
        self.assertNotEqual(trace.steps[0].observed_hash, trace.steps[1].after_hash)

        # Destructive button must require approval
        ctl_delete = LLMClickController(driver, scripted_model([
            ("ui_click", {"target_id": delete_id, "reason": "delete row"}),
        ]), SafetyGate())
        blocked = ctl_delete.run("Delete row")
        self.assertEqual(blocked.status, "needs_approval")
        self.assertEqual(blocked.steps[0].risk, RiskLevel.REVIEW.value)

    def test_focus_change_aborts_before_clicking_pdf_window(self):
        nodes = [
            {"role": "ControlType.Edit", "name": "Page", "bounds": (100, 60, 60, 26), "value": "1"},
            {"role": "ControlType.Button", "name": "Sign", "bounds": (220, 60, 80, 26)},
        ]
        driver = _ScriptedSnapshotDriver("INV-204_Fictional.pdf - PDF Viewer", "PDF", nodes)
        inner = scripted_model([("ui_click", {"target_id": "e1", "reason": "focus page box"})])

        def focus_stealing_model(messages, tools):
            driver.title = "Unexpected Pop-up"
            return inner(messages, tools)

        trace = LLMClickController(driver, focus_stealing_model, SafetyGate()).run("Go to page 2")
        self.assertEqual(trace.status, "blocked")
        self.assertIn("focus changed", trace.final_message)
        self.assertEqual(driver.log, [])

    def test_coordinate_fallback_when_uia_tree_empty(self):
        snap = UISnapshot("Scanned_Fictional.pdf - PDF Viewer", "PDF", 1280, 800, ())
        gate = SafetyGate()
        self.assertIn("coordinates x,y allowed", snap.to_prompt_text())
        self.assertEqual(gate.check(UIAction("click", x=320, y=240), snap, 0, snap.window_title).risk, RiskLevel.SAFE)
        self.assertEqual(gate.check(UIAction("click", x=2000, y=240), snap, 0, snap.window_title).risk,
                         RiskLevel.BLOCKED)


_WPF_SMOKE_PS = r"""
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$stateFile = $args[0]
$windowTitle = $args[1]

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:a="clr-namespace:System.Windows.Automation;assembly=PresentationCore"
        Width="540" Height="270" Left="120" Top="120" Topmost="True"
        WindowStartupLocation="Manual">
  <StackPanel Margin="18">
    <TextBlock Text="Due date" Margin="0,0,0,4"/>
    <TextBox x:Name="DueDateBox" a:AutomationProperties.Name="Due date" Height="28" Margin="0,0,0,12"/>
    <StackPanel Orientation="Horizontal" Margin="0,0,0,14">
      <Button x:Name="SaveButton" Content="Save" Width="110" Height="34" Margin="0,0,12,0"/>
      <Button x:Name="DeleteButton" Content="Delete row" Width="120" Height="34"/>
    </StackPanel>
    <TextBlock x:Name="StatusLabel" Text="Draft" FontWeight="SemiBold"/>
  </StackPanel>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$win = [Windows.Markup.XamlReader]::Load($reader)
$win.Title = $windowTitle
$txtDue = $win.FindName('DueDateBox')
$btnSave = $win.FindName('SaveButton')
$btnDelete = $win.FindName('DeleteButton')
$lblStatus = $win.FindName('StatusLabel')

$script:deleted = $false
$writeState = {
  $helper = New-Object System.Windows.Interop.WindowInteropHelper $win
  @{
    hwnd = [Int64]$helper.Handle
    title = [string]$win.Title
    due_date = [string]$txtDue.Text
    status = [string]$lblStatus.Text
    deleted = [bool]$script:deleted
  } | ConvertTo-Json -Compress | Set-Content -Path $stateFile -Encoding UTF8
}

$btnSave.Add_Click({
  $lblStatus.Text = "Saved: $($txtDue.Text)"
  & $writeState
})
$btnDelete.Add_Click({
  $script:deleted = $true
  $lblStatus.Text = 'Deleted'
  & $writeState
})
$win.Add_ContentRendered({
  $win.Activate() | Out-Null
  & $writeState
})
[void]$win.ShowDialog()
""".strip()


def run_live_windows_smoke(title: str = "INV-204_Fictional.xlsx - Excel (Smoke)") -> Dict[str, object]:
    """Launch a fictional local WPF window, run live UIA observe + verified click/type + SafetyGate."""
    if not sys.platform.startswith("win"):
        raise RuntimeError("Live Windows UIA smoke check requires Windows")
    shell = shutil.which("powershell") or shutil.which("pwsh")
    if not shell:
        raise RuntimeError("powershell not found")

    tmp = tempfile.NamedTemporaryFile(prefix="eti-uia-smoke-", suffix=".json", delete=False)
    state_path = tmp.name
    tmp.close()
    os.unlink(state_path)

    cmd = f"& {{ {_WPF_SMOKE_PS} }} '{state_path}' '{title}'"
    proc = subprocess.Popen([shell, "-NoProfile", "-STA", "-Command", cmd],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        state: Dict[str, object] = {}
        deadline = time.time() + 12.0
        while time.time() < deadline:
            if os.path.exists(state_path) and os.path.getsize(state_path) > 0:
                raw = open(state_path, "r", encoding="utf-8-sig").read().strip()
                if raw:
                    state = json.loads(raw)
                    if state.get("hwnd"):
                        break
            time.sleep(0.1)
        if not state.get("hwnd"):
            raise RuntimeError("Fictional smoke window did not start in time")

        driver = WindowsUIDriver(settle_s=0.15)
        hwnd = int(state["hwnd"])
        driver.focus_window(hwnd)
        time.sleep(0.2)

        snap = driver.observe()
        due_el = next((e for e in snap.elements if e.role == "Edit" and "due date" in e.name.lower()), None)
        save_el = next((e for e in snap.elements if e.role == "Button" and e.name.lower() == "save"), None)
        del_el = next((e for e in snap.elements if e.role == "Button" and "delete" in e.name.lower()), None)
        if not (due_el and save_el and del_el):
            raise AssertionError(f"Expected live UIA controls missing in snapshot:\n{snap.to_prompt_text()}")

        # 1. Verified safe type + click through LLMClickController + SafetyGate
        ctl = LLMClickController(driver, scripted_model([
            ("ui_type", {"target_id": due_el.id, "text": "2026-12-19", "clear_first": True, "reason": "type due date"}),
            ("ui_click", {"target_id": save_el.id, "reason": "click Save"}),
            ("ui_done", {"success": True, "message": "smoke saved"}),
        ]), SafetyGate())
        trace = ctl.run("Fill due date and save in fictional Excel window")

        time.sleep(0.2)
        final_state = json.loads(open(state_path, "r", encoding="utf-8-sig").read().strip())

        # 2. Risky button ("Delete row") must stop at SafetyGate without clicking
        ctl_del = LLMClickController(driver, scripted_model([
            ("ui_click", {"target_id": del_el.id, "reason": "attempt risky delete"}),
        ]), SafetyGate())
        delete_trace = ctl_del.run("Delete row")
        after_del_state = json.loads(open(state_path, "r", encoding="utf-8-sig").read().strip())

        return {
            "backend": driver.backend,
            "app_name": snap.app_name,
            "window_title": snap.window_title,
            "element_count": len(snap.elements),
            "safe_status": trace.status,
            "hashes_changed": any(s.changed for s in trace.steps),
            "due_date": final_state.get("due_date"),
            "status_label": final_state.get("status"),
            "delete_gate_status": delete_trace.status,
            "deleted": after_del_state.get("deleted"),
        }
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except Exception:
            proc.kill()
        if os.path.exists(state_path):
            try:
                os.unlink(state_path)
            except OSError:
                pass


@unittest.skipUnless(
    sys.platform.startswith("win") and os.environ.get("ETC_LIVE_WIN_UIA") == "1",
    "Opt-in live Windows UIA smoke test (set ETC_LIVE_WIN_UIA=1 on Windows)",
)
class LiveWindowsUIASmokeTests(unittest.TestCase):
    def test_live_uia_snapshot_verified_click_and_safety_gate(self):
        result = run_live_windows_smoke()
        self.assertEqual(result["app_name"], "Excel")
        self.assertGreaterEqual(int(result["element_count"]), 3)
        self.assertEqual(result["safe_status"], "done")
        self.assertTrue(result["hashes_changed"])
        self.assertEqual(result["due_date"], "2026-12-19")
        self.assertEqual(result["status_label"], "Saved: 2026-12-19")
        self.assertEqual(result["delete_gate_status"], "needs_approval")
        self.assertFalse(result["deleted"])


if __name__ == "__main__":
    if "--live" in sys.argv:
        sys.argv.remove("--live")
        print(json.dumps(run_live_windows_smoke(), indent=2))
    else:
        unittest.main()
