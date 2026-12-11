# Pip Mac watcher

Lets Pip notice a pause in any allowed Mac app, not only the Marble web page.
Python 3.9 stdlib plus macOS tools (`lsappinfo`, `screencapture`, `sips`). No UI.

## Run

```bash
python3 -m backend.watch                                   # OFF: prints how to turn it on
python3 -m backend.watch --on --apps "Safari,Numbers" --dry-run --verbose   # see events, send nothing
python3 -m backend.watch --on --apps "Safari,Numbers"      # post to the local API
PIP_WATCH=1 python3 -m backend.watch --apps "Safari"       # same switch via env
```

Useful flags: `--pause-ms 2000` (floor 600), `--cooldown-ms 20000`, `--interval-ms 300`,
`--case-regex '\b([A-Z]{1,5}-\d{2,6})\b'`, `--waved-off "INV-204"`, `--duration 30`,
`--api http://127.0.0.1:8000` (default `API_PORT + PORT_OFFSET`). Non-loopback hosts are
refused unless `--allow-remote`.

Tests: `python3 -m unittest discover -s backend/tests -v` (fakes only, runs on Linux).

## How a "moment" is found

Every tick: front app (`lsappinfo`), idle time (CoreGraphics, `ioreg` fallback) and, for
allowed apps only, the window title and focused control (Accessibility). A notice fires once
per window state (app + title) when the user did something in that window, then stayed idle
for `--pause-ms` (people pause about 2.6 s after reading, see the Marble rollouts). Never while
idle is under 600 ms (typing or moving). A cooldown separates two notices.

At a moment it takes one JPEG of the front window (max 1024 px, quality 60), sends a
`NoticeEvent` (`surface: desktop`, `workflow_hint: unknown`) to `POST /api/v1/notice` and prints
the decision in one line. If the title has no case id, `case_id` is `desktop-<hash>` (the API
rejects an empty one).

## Permissions (System Settings > Privacy & Security)

Grant them to the app that runs the command (Terminal, iTerm, VS Code, Claude), then restart it.

- Screen & System Audio Recording: screenshots (and window titles as a fallback).
  Without it: notices go out without a screenshot.
- Accessibility: window titles and the focused control's role and title.
  Without it and without Screen Recording: app name only.

The watcher only checks permissions (no prompts) and never changes settings.

## What is captured, what is not

- Captured, for allowed apps only: app name, window title, focused control role/title, idle ms,
  one screenshot per moment. Other apps appear only as `(other app)`.
- Step events (app/window switches, focus changes) stay in memory (last 500) behind `StepSink`;
  the default sink only logs counts. A future sink can post them to `/api/v1/observe`.
- Not captured: keystrokes, typed text or field values, clipboard, other apps' titles.
- Nothing is written to disk except the screenshot temp file, deleted right after reading.
  `--dry-run` takes no screenshots and posts nothing.
