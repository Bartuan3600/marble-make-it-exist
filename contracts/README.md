# Contracts

Shared interfaces for **Pip** (`Notice → Recall → Ask → Finish`).
Written in Phase 0; changed afterwards only by a `type:contract` PR reviewed by a contract owner (`./scripts/propose-contract.sh`).

## Files

- [`openapi.yaml`](openapi.yaml) — HTTP API endpoints between `desktop/`, `browser/`, and `backend/api/`.
- [`schemas.json`](schemas.json) — Canonical JSON Schema definitions for `NoticeEvent`, `Proposal`, `ExecutionRequest`, `ExecutionReceipt`, `ConfirmSendRequest`, `UndoRequest`, plus `StepEvent` (`POST /observe`), `OutcomeEvent` (`POST /outcome`), `RoutineCard` (`GET /routines`) and `LearnedItem` (`GET /learned`).

## Core Invariants

1. **Explicit watch switch:** UI clients start with watching **OFF**.
2. **Quiet by default:** `POST /api/v1/notice` returns `{"decision": "stay_silent", ...}` whenever `user_typing` is true, idle `< 600 ms`, the case was waved off, or no playbook matches.
3. **Outbound send gate:** Emails are drafted first (`status: "awaiting_send_confirmation"`). Sending only executes after `POST /api/v1/confirm-send` with `confirmed: true`.
4. **Mid-run exception ask:** If CUA encounters an unseen exception (e.g. `P-104` preferred vendor inactive), it pauses with `status: "needs_user_input"` and a concrete `mid_run_question` for the pill.
5. **Reversible receipts:** Form-save actions return an `undo_token` usable with `POST /api/v1/undo`.
6. **Offline-safe default:** `MOCK_MODE=true` must satisfy every endpoint deterministically without external network calls.
7. **Observation metadata only.** Validate the batch and each step before recording anything. Reject undeclared fields such as `screenshot_b64` at either level. Omit `value` for sensitive controls. A screenshot belongs only in an explicitly permitted `NoticeEvent`.
