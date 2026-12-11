# Local integration

Run `python app/start_local.py --open` from the repository root for offline practice. Use `uv run app/start_local.py --live --open` for Docker and the pinned OpenAI Agents SDK, or `uv run app/start_local.py --browser --open` for Playwright and installed Chrome.

## Configuration

The launcher reads simple `KEY=value` entries. Shell variables win over `.env.local`, then `.env`. The two files are ignored by Git. Keep keys private and out of screenshots. The optional key is stored as plaintext if you put it in a file. Keep `MOCK_MODE=true` to make offline mode the default even when keys exist.

- The practice UI and same-origin API listen on 127.0.0.1 at `WEB_PORT` (3000). Other team clients can use the same API on `API_PORT` (8000). The launcher adds `PORT_OFFSET` to both. The web server only exposes practice assets.
- With `--live`, `OPENAI_API_KEY` enables model calls. `OPENAI_CUA_MODEL` selects the screenshot model and `OPENAI_MODEL` selects the invoice classifier. Without a key, live Cua uses local trace replay. The browser flag disables OpenAI for that launch.
- Use `GET /api/v1/health` for capabilities and `GET /api/v1/playbooks` for loaded workflows. The standalone mascot preview lives at `/desktop/pill-preview.html`.
- Telemetry is local in offline mode. When enabled in live mode, the team’s Langfuse client links notice, executor steps and outcomes by trace ID. The receipt verification score is only emitted for real runs.

## Client flow

1. Submit a [NoticeEvent](../contracts/schemas.json) to `POST /api/v1/notice`. Use a unique session ID per tab. A new notice replaces the earlier suggestion for that session.
2. After approval, post the returned proposal ID, workflow, case and action to `/api/v1/execute`. Only send the edited form field if needed. The response is synchronous. Allow time for Docker and model inference. The desk polls the local helper `GET /api/v1/progress/{proposal_id}` for the latest screenshot and step.
3. For `needs_user_input`, repeat the execution request with the exact queue name in `operator_answer`. The original run ID is reused. Each phase closes its desk before returning. The next phase checks the facts again on a fresh desktop.
4. For `awaiting_send_confirmation`, use `POST /api/v1/confirm-send` with the run ID and a JSON boolean. Only literal true confirms. An edited body may be included. Confirmed reminders stay in a practice outbox in server memory.
5. Undo a reversible result with `POST /api/v1/undo` and its single-use token. The desk restores its pre-run values. A newer change must be undone first. The local helper `POST /api/v1/cancel` invalidates a proposal and drops its frame when the user stops or switches cases.

## Scope of the demo

The integration page embeds the supplied invoice and purchase forms. It uses the browser notice detector, ghost sessions, desktop pill labels and execution request builder, plus an in-tab controller and the German Shepherd Pip drawn in `demo.js` (Soft Ambient palette). It does not install a system-wide watcher. No real email or purchasing system is connected. State lives in this local process and the practice tab.

The Cua desktop has no network and the model has no shell. A read-only script on the disposable copy reports visible control bounds and receipt state through Chromium’s title. With vision enabled, the model points at the requested control in a screenshot. Code checks its position against the approved control. Form text and dates come from the approved proposal. With no model, code selects the center of the same control. Playwright runs the equivalent steps in isolated Chrome. Both real modes require an exact saved status or route before the tab is updated.

To reproduce the interactive checks with screenshots, use `uv run app/check_demo.py --mode browser --shots artifacts/browser`. The test uses an ephemeral loopback port and closes its own browser and server.

## Live desktop

With `--live`, the launcher starts one blank, network-isolated Chromium desktop in Docker. A proposal or a pause for review can prepare a fresh one. An unused desktop expires after two minutes. The executor copies the practice form only after approval and removes the used container when that phase ends. A cold Docker startup can still take over a minute. Use `--cold` with `--live` to skip preparing a desktop in advance.

The viewer shows one screenshot per step, with the intended control outlined. A progress response includes a `revision`. Pass it back as `?since=<revision>` to wait up to three seconds for a change. An empty object means there is no new frame.

For purchases, Pip uses the most common order of checks in the other recorded runs. A plan must have at least two votes, a strict majority and both required controls. Code checks the current budget and vendor status. The operator chooses the queue for exceptions. Open `/?case=P-105` to try a synthetic purchase with both exceptions and no matching recording.

## Sales report experiment

This is a standalone, read-only test of the executor. The shared notice API still covers invoices and purchases. The report uses [WONDERBREAD](https://huggingface.co/datasets/tkukurin/wonderbread) by Michael Wornow and collaborators, task 0, via tkukurin’s conversion under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The four workflow IDs and shortened sequences are in [check_report.py](check_report.py).

```sh
uv run app/check_report.py --public --watch --year 2025
uv run app/check_report.py --cua --year 2024
```

By default the test uses local summaries and an isolated Chrome session. The first command shows the browser and reads four public records from Hugging Face. It checks the clicked controls against each written procedure, mapping both typing and calendar selection to the same date fields. Only known local control names can enter the plan. The runner ignores recorded URLs, input values and screen coordinates. It never navigates to the original store.

The second command uses the local summaries on the pinned Docker desktop. Both modes use real UI actions without model calls. The sales figures are fictional. The runner checks the visible winner and units against the selected year. This experiment needs explicit mappings for the practice form and does not discover arbitrary new websites.
