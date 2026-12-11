# Pip Mac watcher

Lets Pip notice a pause in any allowed Mac app, not only the Marble web page.
Python 3.9 stdlib plus macOS tools (`lsappinfo`, `screencapture`, `sips`). No UI.

## Run

```bash
python3 -m backend.watch                                   # OFF: prints how to turn it on
python3 -m backend.watch --check                           # which permissions this launcher really has
python3 -m backend.watch --on --apps "Safari,Numbers" --dry-run --verbose   # see events, send nothing
python3 -m backend.watch --on --apps "Safari,Numbers"      # post to the local API
PIP_WATCH=1 python3 -m backend.watch --apps "Safari"       # same switch via env
```

Useful flags: `--pause-ms 2000` (floor 600), `--cooldown-ms 20000`, `--interval-ms 300`,
`--case-regex '\b([A-Z]{1,5}-\d{2,6})\b'`, `--waved-off "INV-204"`, `--duration 30`,
`--api http://127.0.0.1:8000` (default `API_PORT + PORT_OFFSET`), `--min-text-chars 80`,
`--no-screenshots` (text only). Non-loopback hosts are refused unless `--allow-remote`.

Tests: `python3 -m unittest discover -s backend/tests -v` (fakes only, runs on Linux).

## How a "moment" is found

Every tick: front app (`lsappinfo`), idle time (CoreGraphics, `ioreg` fallback) and, for
allowed apps only, the window title and focused control (Accessibility). A notice fires once
per window state (app + title) when the user did something in that window, then stayed idle
for `--pause-ms` (people pause about 2.6 s after reading, see the Marble rollouts). Never while
idle is under 600 ms (typing or moving). A cooldown separates two notices.

A second pause in the same window fires again only if the user did something after the last
notice and the window's fingerprint (hash of its AX text + focused control) changed. Otherwise
it stays `already_fired`. Sitting idle never re-reads the window.

At a moment it first reads the window's text through Accessibility: a walk of the focused
window's tree (max depth 30, 2000 nodes, 150 ms, 4000 chars) that collects value, title and
description of static text, text fields, cells, buttons and links in reading order, deduped.
Password fields (`AXSecureTextField`) are skipped with their subtree. It sends this as
`visible_text`. Only if that text is shorter than `--min-text-chars` and Screen Recording is
usable does it add one JPEG of the front window (max 1024 px, quality 60). Then it posts the
`NoticeEvent` (`surface: desktop`, `workflow_hint: unknown`) to `POST /api/v1/notice` and prints
the decision in one line.

Electron apps (Claude, Slack, VS Code) show almost no AX tree unless asked to build one, so
their `visible_text` is usually empty and the screenshot fallback is what helps there. If the title has no case id, `case_id` is `desktop-<hash>` (the API
rejects an empty one).

## Permissions (System Settings > Privacy & Security)

macOS checks the *responsible* app of the process, which `--check` prints. Grant the permission
to exactly that app, then restart it. Apps that launch commands through a helper need the
HELPER app enabled: for Claude Code in the Claude desktop app that is the inner lowercase
`claude.app` (`--check` shows its path), not only the outer `Claude.app`.

- Accessibility: window text, window titles, the focused control's role and title.
  Without it: no text; app name only (unless Screen Recording gives titles).
- Screen & System Audio Recording: the screenshot fallback (and titles as a fallback).
  Without it: no screenshot.

The watcher only checks permissions (no prompts) and never changes settings.

## What is captured, what is not

- Captured, for allowed apps only: app name, window title, focused control role/title, idle ms;
  at a moment the window's AX text (including values of normal text fields) and, only when that
  text is too short, one screenshot. The watcher skips the screenshot when the tree walk
  detects a secure field. Other apps appear only as `(other app)`.
- Step events (app/window switches, focus changes) stay in memory (last 500) behind `StepSink`;
  the default sink only logs counts. A future sink can post them to `/api/v1/observe`.
- The watcher skips secure fields reported by Accessibility. Use `--no-screenshots` to
  disable image capture even when an app exposes no Accessibility information.
- The watcher keeps counts and bounded timing samples. It discards notice payloads and
  API replies after processing. Use synthetic data only.
- Nothing is written to disk except the screenshot temp file, deleted right after reading.
  `--dry-run` reads text locally, takes no screenshots, posts nothing, and logs only the text's
  length alongside the notice metadata.
