# Pip: working spike (input for #5)

Pip is a pixel-pet copilot on Marble's invoice desk. It runs the full **Notice → Recall → Ask → Finish** loop end to end, so the combined concept can be judged on a running version, not a mock. Sprites come from Mert's design canvas (Pet version). Everything here is self-contained in `spikes/pip/`.

**No setup, any browser:** open `playground/pip-playground.html`. It's the desk + the real Pip code with an in-page engine and a "Try a moment" panel.

## What it does (mapped to the judging criteria)
- **Timing.** From Marble's own traces (`data/invoice-follow-up/rollouts`): people pause **2.6 s** after reading a reply, versus 1.1 s between other steps. That pause is the only place Pip speaks. It stays asleep while you type or open a panel yourself, and the thought line says why ("Holding · you opened Prepare reminder yourself"). Click Pip to see a log of every moment it noticed, spoke or held back.
- **Trust.**
  - It asks instead of guessing on unclear replies and on requests or "already paid" replies.
  - The evidence is highlighted inside the reply itself.
  - Actions are case-safe: it re-checks the open invoice before every click, and switching cases is blocked mid-run.
  - Every run ends with a receipt verified on screen and **Undo** (⌘Z).
  - Esc waves it off for that invoice for the day.
- **Depth.** It does real UI actions, with a visible cursor labelled Pip and a live step checklist. `decide()` reads replies with an LLM (OpenAI structured outputs, `gpt-4.1-mini`) and falls back to rules when there's no key or `MOCK_MODE=true`.
- **Fit.** It learns with permission: after it asks, "Always / Just this once" saves a routine, and the next similar case cites where it learned ("Learned from INV-301"). **Desktop Pip** floats above every app (Electron, always on top, on every Space, click-through), and ⌥↩ / ⌥Esc steer it from any app.

## Run it
```sh
cd spikes/pip
uv run agent/copilot.py --smoke                 # 10 headless end-to-end checks
uv run agent/copilot.py --fresh                 # desk in Chrome + Pip on your desktop (needs: cd desktop && npm install)
uv run agent/copilot.py --fresh --no-desktop    # Pip inside the browser only
OPENAI_API_KEY=... uv run agent/copilot.py      # replies read by the model instead of rules
python3 playground/build.py && uv run playground/check.py   # rebuild + check the no-setup page
uv run --with openai --with playwright==1.59.0 python -m unittest agent/test_decide.py
```

## Map
| Path | What |
|---|---|
| `agent/copilot.py` | Engine: trace stats, `decide()` (LLM + rules), case-safe `act()`, learning, desktop bridge (127.0.0.1:47821), smoke test |
| `agent/pip.js`, `pip.css`, `pip-sprites.js` | Pip's UI and behaviour (when to speak, bubble, checklist, receipt, undo, log) |
| `agent/overlay.js` | Earlier pill + card UI (`--ui card`), kept for comparison |
| `desktop/` | Always-on-top Pip window (Electron) that mirrors the engine's state |
| `playground/` | One-file demo page + headless check |
| `app/`, `data/` | Marble's invoice desk and traces, copied from `docs/marble-reference/upstream` |

Mocked: no email is ever sent (the desk is offline), and the playground engine uses the rules only. Developed in Mert's prototype repo; open to merging into whatever architecture #5 settles on.
