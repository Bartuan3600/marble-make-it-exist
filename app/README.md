# The practice desk (earlier experiment)

Before the Mac app [Etc.](../README.md) we built this browser page. Pip, as the assistant was called then, watches two
practice forms and runs approved steps on a copy of them. No mail account, purchasing system or other app is connected.
Run every command from the repository root.

## Try the practice desk

From the repository root with Python 3.10 or later, run

```sh
python app/start_local.py --open
```

The default is an **offline replay** with no model, Docker or Python packages required. The practice desk opens at [127.0.0.1:3000](http://127.0.0.1:3000/). The launcher prints the actual address when a worktree uses a port offset. Press Ctrl+C to stop.

1. Turn **Watching** on. Pip only observes the two embedded practice desks. While typing or before reading a reply, you should see no suggestion.
2. Open **INV-204 · Fern Workshop**, choose **Read latest reply**, wait at least 600 ms and open the pill. Change Monday’s follow-up date if you like. Save it, check the receipt, then try **Undo**.
3. For **INV-118 · Alder Studio**, open the suggestion and save the draft. Review it in the form. **Keep draft** leaves it unsent. **Confirm & Send** adds it once to a simulated, in-memory outbox. No email account is connected.
4. Switch to **Purchases**, check the budget and inspect the vendors. Open Pip’s offer and choose **Check request**. P-104 is within budget but the preferred vendor is inactive. Choose the queue yourself. The agent verifies that exact queue for this request only.
5. Choose **Try unseen P-105** and turn **Watching** back on. Check the budget and vendors again. The new request is €160 over budget and its preferred vendor is inactive. Pip should wait for you to choose which issue to review first. There is no P-105 recording or saved answer.

To see the quiet behavior, dismiss an offer with Esc and read that case again. **Restart practice** starts a fresh session.

## Watch real computer use

Install [uv](https://docs.astral.sh/uv/), start Docker and pull the same pinned Cua desktop used by [Marble’s starter](https://github.com/marble-company/make-it-hackathon). The first download is several GB.

```sh
docker pull ghcr.io/trycua/linux@sha256:a54f40c5d5153d7d93b401081282d0aadc143bfb4352ea4efe65a3b135a0ae01
uv run app/start_local.py --live --open
```

- **Cua · trace replay** uses recorded actions, actual desktop clicks and keyboard input without an API key.
- **Cua + OpenAI** uses the OpenAI Agents SDK for screenshot-based targeting. Set `OPENAI_API_KEY` in the shell or in the ignored `.env` in this checkout. Only use fictional information. Live mode sends invoice replies and practice screenshots to OpenAI and may incur API charges.
- **Chrome · trace replay** uses installed Google Chrome and Playwright without Docker or OpenAI. Run `uv run app/start_local.py --browser --open`.

The live viewer highlights the control for each step on a screenshot. **View last screen** keeps the final image available after the isolated desktop closes. Live mode prepares a blank desktop in the background. Use `--live --cold` to wait until approval before starting Docker. The app shows a labelled offline replay if prerequisites are missing. A failed real action stops without claiming success.

## Try a third workflow

Run `uv run app/check_report.py --watch --year 2025` to watch Chrome build a bestselling product report on a fictional store. This standalone experiment uses four WONDERBREAD demonstrations for 2022 and checks the result for a different year. [Reproduce the public data check](#sales-report-experiment) with `--public`.

## How it works

The [six supplied traces](../docs/marble-reference/upstream/data/) seed a local playbook store. The recall engine applies the workflow rule to visible evidence and calculates dates in code. The executor follows the recorded branch on an isolated copy of the supplied desk. It checks the visible control before each action, verifies the saved result, then reflects it in the practice tab. [Implementation and setup notes](#configuration) cover the API, isolation, snapshots and limitations.

## Verification

Use a keyless shell for the offline checks. The standalone evaluator can export if it inherits both Langfuse keys, even in mock mode. The [isolated evaluation command](../docs/langfuse-reference/verification.md) below clears inherited variables in that Python process only.

The browser suite includes an offline test. The command below disables Node’s built-in fetch for that test process so it cannot reach a running Pip API on port 8000.

```sh
python -m unittest discover -s backend/tests -v
node --import="data:text/javascript,delete%20globalThis.fetch" --test browser/test_notice.mjs
node --test desktop/test_pill.mjs
python -c "import os,runpy; os.environ.clear(); os.environ['MOCK_MODE']='true'; runpy.run_module('backend.telemetry.eval_run',run_name='__main__')"
uv run app/check_demo.py
uv run app/check_demo.py --mode browser
uv run app/check_demo.py --mode cua
```

The last three checks use a private Chrome session. The last one also needs the pinned Docker image. Automated checks disable model calls and do not read your local key.

## Local integration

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
