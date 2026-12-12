# Pip · Task autocomplete for the Marble track

Pip watches a local practice desk when you switch it on. Read an invoice reply, pause, and open the small suggestion at the bottom of the tab. You can edit the proposed value in the form, approve the change or press Esc to dismiss it for that case. The agent checks the result and hands control back to you.

[How Eti decides: rules, models and checks](docs/architecture.md) · [Team desk](TEAM-DESK.md) · [Contributor rules](AGENTS.md) · [Combined concept](docs/combined-concept.md) · [Track brief](docs/marble-reference/event-and-judging.md) · [Langfuse challenge and recording](docs/langfuse-reference/README.md) · [API](contracts/openapi.yaml)

## Try it locally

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

Run `uv run app/check_report.py --watch --year 2025` to watch Chrome build a bestselling product report on a fictional store. This standalone experiment uses four WONDERBREAD demonstrations for 2022 and checks the result for a different year. [Reproduce the public data check](app/README.md#sales-report-experiment) with `--public`.

## How it works

The [six supplied traces](docs/marble-reference/upstream/data/) seed a local playbook store. The recall engine applies the workflow rule to visible evidence and calculates dates in code. The executor follows the recorded branch on an isolated copy of the supplied desk. It checks the visible control before each action, verifies the saved result, then reflects it in the practice tab. [Implementation and setup notes](app/README.md) cover the API, isolation, snapshots and limitations.

| Owner | Scope |
|---|---|
| @Bartuan3600 | #17 browser notice and previews, #18 desktop mascot |
| @nkai7 | #19 playbooks, Recall spans and decision scores |
| @maxihuang123-svg | #20 computer use, API, local launcher and integration, plus [end-to-end Langfuse evaluation and submission](docs/langfuse-reference/README.md) |

## Verification

Use a keyless shell for the offline checks. The standalone evaluator can export if it inherits both Langfuse keys, even in mock mode. The [isolated evaluation command](docs/langfuse-reference/verification.md) below clears inherited variables in that Python process only.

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
