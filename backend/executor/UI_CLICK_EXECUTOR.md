# LLM-steerable UI click & action executor

Lets any tool-calling LLM drive a desktop UI the way a computer-use agent does: it sees a numbered list of
on-screen elements, picks **one** action per turn by element id, and code (not the model) resolves pixels,
checks safety, acts and verifies. Stdlib-only Python 3.9+.

| File | Role |
|---|---|
| `models.py` | `UIElement`, `UISnapshot` (+ `to_prompt_text()`, `state_hash()`), `UIAction`, `RiskLevel`, `ActionResult` |
| `safety.py` | `SafetyGate`: risk labels, bounds, focus guard, max steps |
| `drivers.py` | `UIDriver` protocol, `MockUIDriver`, `WindowsUIDriver` and the opt-in `MacOSUIDriver` |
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

**macOS** uses an explicit foreground app, Accessibility and Screen Recording.
Use a Mac Python environment with PyObjC Cocoa, Quartz and ApplicationServices.
With fictional documents only, set `MOCK_MODE=false` and pass
`MacOSUIDriver(app_name="TextEdit")` as the router's driver. Each live input
needs approval. The driver keeps the last before/after JPEGs in memory.
An unsupported AXPress can use a verified center click. A timeout never retries a press.

For taught runs pass `ActionRequest(expected=ExpectedState.from_step(step,
window=selected_title, slots=bindings), ...)` with resolved slot values or supply
the recorded frame bytes for exact visual comparison. Use `ExpectedState(document_hash=...)`
for a saved document. The router re-reads saved files and records the final window
image digest when a capture driver is configured. A mismatched unique editable field
can be replaced with approval at most twice. A mismatch in a hash, ambiguous control
or changed window stops the run. Only a document edit carries a router Undo token.
For UI actions, review the target app before using its native Undo.

## Tests

`python -m pytest -q backend/tests/test_ui_executor.py` (also runs with `python -m unittest`).

## References

UFO (Windows UIA agent) https://github.com/microsoft/UFO · OmniParser (Set-of-Mark screen parsing) https://github.com/microsoft/OmniParser ·
Agent-S https://github.com/simular-ai/Agent-S · Cua https://github.com/trycua/cua · Windows-MCP https://github.com/CursorTouch/Windows-MCP ·
pywinauto https://github.com/pywinauto/pywinauto · uiautomation https://github.com/yinkaisheng/Python-UIAutomation-for-Windows
