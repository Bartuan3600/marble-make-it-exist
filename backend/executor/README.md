# Pip execution and feedback

Pip runs on the local Marble practice desks. Each offer belongs to one session and case. A new browser case invalidates the old approval. An approved, isolated desktop run can keep going while the Mac watcher notices another app. Cancel still stops the run.

This API requires approval even for trusted options. Treat the executor receipt as evidence of a save. On completion the executor passes the receipt's measured `elapsed_ms` to Recall as `run_ms`. Any estimate of time saved is separate.

## Try faster invoice saves

From the repository root in PowerShell, with Chrome installed, run

```powershell
$env:PIP_DIRECT_INVOICES = '1'
uv run app/start_local.py --browser --open
```

Turn on Watch, open INV-204 and read the reply. Accept the preview, edit the date and save. Check the date on the desk, then try Undo. For INV-118, save a reminder and try Keep draft or Confirm & Send. Only explicit confirmation writes to the simulated outbox.

With this switch, the first eligible offer prepares an offline Chrome page containing only the two stock invoices. Preparation checks the controls and the expected cases. It never enters a value or clicks Save. Once approved, the executor verifies the case and the empty field, sets one value, clicks the desk's Save button once and checks the stored value and visible receipt. If preparation fails, Chrome can use screen replay. A timeout or mismatch after attempting a write stops the run. Check the result before trying again.

Unset `PIP_DIRECT_INVOICES` for standard Chrome screen replay. Purchases continue to use screen controls. The `--live` Cua path never uses direct field updates. The Mac watcher can supply a notice, but all writes still target the practice desk. Native Numbers writes would need an agreed workbook, a stable row identity, permission to edit, readback and Undo on a real Mac.

Set `PIP_REPLAY_VERIFIED=1` to try replay in a single session. After a successful screen run Pip remembers the control IDs and layout in memory. A later approval for the same routine version and branch can skip intermediate screenshots and model calls. Pip checks the current controls before each action, uses the newly approved value and verifies the final on-screen receipt. If a control moves, the driver label shows the switch to normal screen targeting at that step. Missing controls or changed facts stop execution. The receipt path ends in `_verified_replay` for a matched replay.

## Connect the pill

- POST `/api/v1/notice` with `user_note` and the current `in_reply_to` proposal ID to revise an offer. Use the new ID for approval. The two practice invoices use the desk date of 7 December 2026.
- While POST `/api/v1/execute` runs, GET `/api/v1/progress/{proposal_id}`. Show `label`, `driver` and “Step {index} of {total}” when a total exists. Poll with `?since={revision}` for changes. An empty object means there is no new frame. A queue answer can extend the plan. Use the receipt for the outcome.
- The receipt includes `execution_path` and measured `elapsed_ms`. Timing starts at approval, includes unfinished preparation, and excludes time waiting for a queue choice. Paths are `browser_dom`, `browser_screen`, `cua_screen`, `mock`, or `setup` for an early failure. Use the driver label to distinguish Cua replay from a live model.
- Check for a blank draft before Keep or Send. If the API rejects an empty edit, the original run still awaits confirmation. Keep its Undo token and allow a corrected edit. Calling Cancel retires the offer.
- POST `/api/v1/observe` with one StepEvent or an object containing an `events` array. Use the six contract kinds. Omit sensitive fields. Recall can store titles and short values for learning. Never send screenshots to this route.
- POST `/api/v1/outcome` for manual feedback. Include the session, case and proposal ID. The executor records its own actions, including `finished`. Only `/execute`, `/confirm-send` and `/undo` can change desk state. Treat a returned `next_proposal` as a new suggestion. For `repeat_targets`, request a fresh notice and approval for each case.
- GET `/api/v1/routines` and `/api/v1/learned` for summary lists. Confirm a pending learned item through `/outcome` with `kind=confirm_learning`, its `learned_id` and `detail` set to `Yes` or `Just today`. Use `undo_learning` to remove it.

## LLM UI click executor

Generic Observe → Plan → Gate → Act → Verify loop for LLM-driven clicks/typing (Mock, Windows, macOS stub): see [UI_CLICK_EXECUTOR.md](UI_CLICK_EXECUTOR.md).
