# LLM-steerable UI click & action executor

Lets any tool-calling LLM drive a desktop UI the way a computer-use agent does: it sees a numbered list of
on-screen elements, picks **one** action per turn by element id, and code (not the model) resolves pixels,
checks safety, acts and verifies. Stdlib-only Python 3.9+.

| File | Role |
|---|---|
| `models.py` | `UIElement`, `UISnapshot` (+ `to_prompt_text()`, `state_hash()`), `UIAction`, `RiskLevel`, `ActionResult` |
| `safety.py` | `SafetyGate`: risk labels, bounds, focus guard, max steps |
| `drivers.py` | `UIDriver` protocol, `MockUIDriver`, `WindowsUIDriver` (ctypes `SendInput` + optional UIA), `MacOSUIDriver` stub |
| `controller.py` | `LLM_TOOLS_SCHEMA`, `LLMClickController.run()`, `RunTrace`, `scripted_model()` |

## The loop: Observe → Plan → Gate → Act → Verify

1. **Observe** – driver returns a `UISnapshot`; the model gets compact text such as
   `[e4] Button "Save" @(120,300,96,32)`. Element names are marked as untrusted screen data.
2. **Plan** – `model_fn(messages, LLM_TOOLS_SCHEMA)` returns one OpenAI-style tool call
   (`ui_observe | ui_click | ui_type | ui_hotkey | ui_scroll | ui_done`). Malformed output → run stops, nothing is clicked.
3. **Gate** – `SafetyGate.check()`:
   - unknown/disabled `target_id`, coordinates outside `0..width-1 / 0..height-1` → **blocked** (error is fed back to the model);
   - foreground window title changed since observe → **abort**;
   - step `>= max_steps` (default 8) → **abort**;
   - target label matches send/pay/delete/remove/submit/purchase/confirm transfer/abschicken/löschen/bezahlen/senden…,
     `type` with `submit`, or hotkeys like Alt+F4 / Ctrl+W / Delete → **review**: needs `approve_fn(action, decision, snapshot) -> True`;
     without `approve_fn` the run stops with `needs_approval`.
4. **Act** – `target_id` → center of its bounds `(x + w//2, y + h//2)`; raw x,y only as fallback. `dry_run=True` records the plan and never calls the driver.
5. **Verify** – re-observe, compare `state_hash()` before/after (`changed`), send the new observation back to the model.

`run()` returns a `RunTrace` (status `done | failed | blocked | needs_approval | declined | max_steps | error`) with
every step's observed state hash, tool call, risk + reason, approval, resolved coordinates and change flag (`to_dict()` is JSON-ready, e.g. for Langfuse).

## Use it

```python
from backend.executor.controller import LLMClickController, scripted_model
from backend.executor.drivers import MockUIDriver

model_fn = scripted_model([("ui_click", {"target_id": "e2", "reason": "focus due date"}),
                           ("ui_type", {"text": "2026-12-19", "reason": "date"}),
                           ("ui_click", {"target_id": "e4", "reason": "save"}),
                           ("ui_done", {"success": True, "message": "saved"})])
trace = LLMClickController(MockUIDriver(), model_fn).run("Set the due date and save", dry_run=True)
print(trace.status, [s.resolved_coords for s in trace.steps])
```

A real model plugs in as any function `model_fn(messages, tools) -> assistant message` in OpenAI chat format
(OpenAI, Ollama `/v1/chat/completions`, vLLM, LM Studio). A concrete client (e.g. local `qwen2.5:7b`) is deliberately
**not wired yet** – it comes in a follow-up; keep it loopback-only like `backend/recall/llm.py`.

**Windows:** `WindowsUIDriver()` uses only `ctypes` (`GetForegroundWindow`, `GetWindowTextW`, `GetSystemMetrics`, `SendInput`,
DPI-aware, Unicode typing). `pip install uiautomation` (or `pywinauto`) adds the live UIA element tree; without it the
snapshot has no elements and only in-bounds coordinates work. Elevated (admin) windows ignore input from a non-elevated process (UIPI).

**macOS:** `MacOSUIDriver` is a stub – implement with AX (`AXUIElementPerformAction(kAXPressAction)`) and prefer Apple Events.

## Vision fallback for windows accessibility cannot read (opt-in)

`vision_grounding.py` (#164): scanned PDFs, canvas apps and remote-desktop frames give UIA/AX no usable elements.
`VisionFallbackDriver(base_driver, capture, detector, enabled=...)` then turns a screenshot into Set-of-Mark boxes
(OmniParser style) and adds them to the same `UISnapshot` as `[v1] Button "Save" @(120,300,96,32)`. The model keeps
`ui_click(target_id="v1")`; `resolve_target` and `SafetyGate` work unchanged ("Send"/"Bezahlen" boxes still need approval).

- **Off by default.** `enabled=True` or `ETC_VISION_GROUNDING=1`. Even then it runs only when the accessibility snapshot
  has no named, enabled element; usable UIA elements are kept and vision only fills the gaps. Document APIs (#150) come first.
- **Code maps pixels.** Detector boxes (`xyxy_norm`, `xyxy_px`, `xywh_px`, `cxcywh_norm`) are normalized, mapped from
  screenshot to screen pixels (window offset + HiDPI scale), clipped, deduplicated (IoU) and numbered in reading order.
- **Screenshots stay local.** Pixels live only inside `observe()`; never stored on the snapshot, trace or disk.
  `LocalOmniParserDetector` accepts loopback URLs only; `StaticDetector` replays fixtures for tests and mock mode.
  A missing or crashing parser degrades to the plain snapshot.

### On a Mac: no model download

`mac_ui.py` is the macOS alternative. It uses a small Swift helper (`mac_ui_helper.swift`), which `xcrun swiftc` compiles once into `~/Library/Caches/etc-executor`.
- `MacUIDriver` reads the frontmost window through Accessibility. AX roles are mapped to the same names as on Windows (Button, Edit, Text…). It clicks, types, presses hotkeys and scrolls with CGEvent.
- `AppleVisionDetector` does on-device OCR with Apple Vision inside the helper. Only boxes and text come back to Python, never pixels. It finds text only, so icons without a label are missed.
- `mac_vision_driver()` = `VisionFallbackDriver(MacUIDriver, window capture, AppleVisionDetector)`. It is still opt-in.
- `MacSafetyGate` adds Cmd+W, Cmd+Q, Cmd+Delete, Cmd+Enter and similar shortcuts to the review list.
- Permissions belong to the host app (Terminal, T3 Code, Etc.). Accessibility is needed to read elements and to act. Screen Recording is needed for screen OCR. If one is missing, the helper fails with a code and vision falls back to the plain snapshot.
- Try it: `python3 -m backend.executor.mac_ui observe --vision`, or `python3 -m backend.executor.mac_ui ocr scan.pdf`.

Tests: `python -m pytest -q backend/tests/test_vision_grounding.py backend/tests/test_mac_ui.py` (the live OCR test runs only on macOS).

## Tests

`python -m pytest -q backend/tests/test_ui_executor.py` (also runs with `python -m unittest`).

## References

UFO (Windows UIA agent) https://github.com/microsoft/UFO · OmniParser (Set-of-Mark screen parsing) https://github.com/microsoft/OmniParser ·
Agent-S https://github.com/simular-ai/Agent-S · Cua https://github.com/trycua/cua · Windows-MCP https://github.com/CursorTouch/Windows-MCP ·
pywinauto https://github.com/pywinauto/pywinauto · uiautomation https://github.com/yinkaisheng/Python-UIAutomation-for-Windows
