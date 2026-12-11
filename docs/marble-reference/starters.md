# Marble starters — Playwright (browser) vs. Cua + OpenAI Agents SDK (desktop)

> Source: [`marble-company/make-it-hackathon`](https://github.com/marble-company/make-it-hackathon) README + `starter/`.
> **Team status: starter choice is OPEN / TBD** (Sparsh: decide later). Nothing here picks one.

Upstream offers two examples. Neither is a full agent: the browser one stops at a checkpoint
("Bring your own agent"), the desktop one is a replay/CLI demo of one workflow.

## Comparison

| | **Browser starter (Playwright)** | **Desktop starter (Cua + OpenAI Agents SDK + Docker)** |
|---|---|---|
| Upstream file | [`starter/first_run.py`](upstream/starter/first_run.py) | [`starter/openai_first_run.py`](upstream/starter/openai_first_run.py) |
| Surface | Local browser (Google Chrome via Playwright), offline context | Full disposable Linux desktop in Docker (X11, Chromium kiosk) |
| Practice app | [Invoice desk `app/index.html`](upstream/app/index.html) — invoice follow-up | [Purchase desk `app/purchase/desk.html`](upstream/app/purchase/desk.html) + [`cases.json`](upstream/app/purchase/cases.json) — purchase routing P-101..P-104 |
| Trace data | [`data/invoice-follow-up/`](upstream/data/invoice-follow-up/) | [`data/purchase-routing/`](upstream/data/purchase-routing/) |
| Dependencies | Python ≥ 3.10, `playwright==1.59.0` (inline script deps), Google Chrome installed, `uv` | Python ≥ 3.10, `openai-agents==0.27.0` (inline script deps), `uv`, **Docker running**, desktop image **4.7 GB** |
| API key | None | Replay: none. `--live`: `OPENAI_API_KEY` required |
| What it does | Opens the desk, clicks `INV-118 · Alder Studio`, clicks `Read latest reply`, asserts the reply is visible, saves `out/first-run.png`, prints the workflow's `open_question`, pauses for inspection (unless `--smoke`) | Starts container with `--network none`, copies the desk with the case injected, opens it in Chromium; **replay** replays the recorded clicks and simulated operator answer and checks the receipt in the window title; **`--live`** runs an OpenAI agent with 3 tools |
| Agent tools | none (you add them) | `observe` (screenshot → image), `click(x, y)` (guarded: only desk controls, routing only after operator was asked), `ask_operator(question)` (terminal input, blank = stop) |
| Model (`--live`) | – | `OPENAI_CUA_MODEL`, default `gpt-6.2-sol`; `store=False`, `parallel_tool_calls=False`, `max_turns=20`, tracing disabled |
| Speed / robustness (our assessment) | Starts in seconds, easy to debug | Heavy image, slower start, harder to debug, more fragile in a live demo |
| Scope | Browser tabs / web apps only | Real desktop apps (closer to Marble's own Electron + Cua stack) |

Also referenced upstream for the browser: [OpenAI's computer-use example (Playwright)](https://github.com/openai/openai-agents-python/blob/main/examples/tools/computer_use.py).

## Setup — browser starter (Playwright)

Prerequisites: `uv` and Google Chrome.

```sh
git clone https://github.com/marble-company/make-it-hackathon.git
cd make-it-hackathon
uv run starter/first_run.py            # headed Chrome, pauses before closing
uv run starter/first_run.py --smoke    # headless, stops at the checkpoint
```

Expected output: `Checkpoint: What determines which action to take, and with what details?` and
`Screenshot saved to out/first-run.png. No decision or write has been made.`
The invoice desk can also be opened directly: open `app/index.html` in a browser (offline, never sends email).

## Setup — desktop starter (Cua + OpenAI Agents SDK + Docker)

Prerequisites: `uv` and Docker started. Pull the 4.7 GB image early:

```sh
docker pull ghcr.io/trycua/linux@sha256:a54f40c5d5153d7d93b401081282d0aadc143bfb4352ea4efe65a3b135a0ae01
```

```sh
git clone https://github.com/marble-company/make-it-hackathon.git
cd make-it-hackathon
uv run starter/openai_first_run.py                  # keyless replay, default case P-104
uv run starter/openai_first_run.py --case P-102     # P-101 | P-102 | P-103 | P-104
```

Replay receipt to look for: **`P-104 → Vendor review`**.

### Live mode

```sh
export OPENAI_API_KEY=...        # set locally in your shell/.env, never commit or paste in chat
uv run starter/openai_first_run.py --live --case P-104
```

You play the employee: the agent inspects the desk and asks what to do; answer in the terminal or press
Enter to stop. Upstream warning: live mode sends the practice desktop's screenshots and your answers to
OpenAI — use only fictional information.

## Our local constraints (for the later decision)

- Sparsh's work laptop is Windows **without admin rights and without WSL** → Docker-based Cua is likely not an option there; Playwright/Chrome is lighter.
- Whatever we choose: one-command local start with `MOCK_MODE=true`, and a labelled mock/offline fallback for every model call (see `AGENTS.md`).
