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
3. For `needs_user_input`, repeat the execution request with the exact queue name in `operator_answer`. The original run ID is reused. Each phase opens a fresh, isolated desk and checks the facts again, so no container waits for a human reply.
4. For `awaiting_send_confirmation`, use `POST /api/v1/confirm-send` with the run ID and a JSON boolean. Only literal true confirms. An edited body may be included. Confirmed reminders stay in a practice outbox in server memory.
5. Undo a reversible result with `POST /api/v1/undo` and its single-use token. The desk restores its pre-run values. A newer change must be undone first. The local helper `POST /api/v1/cancel` invalidates a proposal and drops its frame when the user stops or switches cases.

## Scope of the demo

The integration page embeds the supplied invoice and purchase forms. It uses the browser notice detector, ghost sessions, desktop pill labels and execution request builder, plus an in-tab controller and the team’s pixel sprite. It does not install a system-wide watcher. No real email or purchasing system is connected. State lives in this local process and the practice tab.

The Cua desktop has no network and the model has no shell. A read-only script on the disposable copy reports visible control bounds and receipt state through Chromium’s title. With vision enabled, the model points at the requested control in a screenshot. Code checks its position against the approved control. Form text and dates come from the approved proposal. With no model, code selects the center of the same control. Playwright runs the equivalent steps in isolated Chrome. Both real modes require an exact saved status or route before the tab is updated.

To reproduce the interactive checks with screenshots, use `uv run app/check_demo.py --mode browser --shots artifacts/browser`. The test uses an ephemeral loopback port and closes its own browser and server.
