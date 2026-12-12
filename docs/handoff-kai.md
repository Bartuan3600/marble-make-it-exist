# Hand-over: Kai's Claude Code session → T3 Code

Kai's agent wrote this snapshot on Sat 12 Dec 2026 at `d1841f3`. Integration updated the run instructions and PR status at `14e6fcc`.
Check current ownership and decisions against `AGENTS.md`, `TEAM-DESK.md`, `README.md` and the open issues.

## The event in five lines

- CSEE x OpenAI hackathon "Make it exist", Munich, Marble Cognition track. Team "Fabulous Astra".
- **Hard deadline: Sat 12 Dec 23:59 CET. Team feature freeze about 20:30.** After the freeze: only hotfixes, stability, polish.
- Deliverables: repo, a 2 to 3 minute video, optional Langfuse link plus a 1 minute Langfuse video.
- Judges look at: timing, trust, depth, fit.
- Product "Pip": a proactive task-autocomplete mascot. Loop: Notice → Recall → Ask → Finish.

## People

- Maxi (`maxihuang123-svg`): server and executor (`backend/api`, `backend/executor`), integration lead, Langfuse owner, Windows, packaging. He merges after his own integration test.
- Kai (`nkai7`): brain (`backend/recall/**`), Mac watcher (`backend/watch/**`), eval (`backend/telemetry/eval_run.py`).
- Sparsh (`Bartuan3600`) built the UI (`desktop/**`, yellow "Soft Ambient" look, German Shepherd Pip). Kai wants to work on the UI and UX next. Confirm current ownership with Maxi before editing shared files.

## How Kai wants agents to work

- Short answers in plain words. Kai is not a native English speaker. Yes/no first. Root cause in one line.
- Fix the cause, not the symptom. Then add a test so it cannot come back.
- One planning agent delegates. Code and reviews on a strong model, mechanical work on a cheap one. The planner checks every result itself before reporting it.
- Ask Kai before posting under his name and before merging. Leave PRs open for Maxi unless Kai says merge.
- Keep keys out of logs, chat, shared previews and commits. Use only fictional data.
- Harness: 1 issue = 1 branch = 1 worktree (`./scripts/claim.sh <n>`). The issue body needs a `harness` block (Touches, Blocked-By, Verify). PRs need `Closes #<n>`. Open PRs by hand with `gh pr create`; `finish-pr.sh` forces auto-merge. Never commit to main. `contracts/**`, `.env.example`, `scripts/**` are protected.

## State of main

- `python3 -m unittest discover -s backend/tests` passes on Python 3.9 and 3.12.
- `python3 -m backend.telemetry.eval_run` → 72/72 correct, silence precision 33/33 (offline rules).
- `node desktop/gen-routines.mjs --check` → offline rules are up to date. Run it after any routine card JSON change.
- Live model check (14 unseen invoice replies, scenario date 2026-12-07): offline rules 12/14, live model 13/14. The live model is better on new wording. The miss is a vague reply ("our CFO is away…") at the model's limit.

## What Kai's side built (all merged)

Brain, `backend/recall/` (Python 3.9, stdlib only). Hooks and details: `backend/recall/routines/README.md`.

- Routine cards (JSON) and a generic engine. Three cards: `invoice-follow-up`, `log-new-orders`, `purchase-routing`.
- `MOCK_MODE=true` uses offline rules. `false` uses the live model through the Decisions API. `PIP_TODAY` sets the scenario date. `PIP_DIARY_PATH`, `PIP_LEARNED_PATH` set storage.
- Code checks every model answer. A model answer that code facts support becomes a question, not silence (#101).
- Speed: `prepare()` and a rules fast path.
- Trust ladder (`trust.py`), learning overlay, notes typed or spoken (`notes.py`), repeat offers (`repeat.py`), suggested routines from watched habits (`suggest.py`), past-case test (`backtest.py`), plain-sentence routine editing (`plain.py`, `edits.py`), adaptive pop-up budget (`budget.py`), stats, morning line and day summary (`stats.py`).
- #101: mistake-catcher `check_before(event)` (`checks.py`), hand-over `handover` / `record_stop` (`handover.py`), sharing `export_routine` / `import_routine` (`share.py`).

Mac watcher, `backend/watch/` (`README.md` there has the protocol).

- Reads the front window by Accessibility text first, screenshot second. Skips password fields. `python3 -m backend.watch --check` tests permissions.
- Desktop loop: `--notify` (macOS notification), `--feed-port` (`GET /v1/offer`, `POST /v1/act`).
- #89: the feed forwards accept/dismiss first and passes on the server's answer (409 = stale). A changed window ends its offer at once.
- macOS permissions go to the app that starts the watcher. For Claude Code that was the inner helper `claude.app`, not only `Claude.app`. In T3 Code it will be T3 Code or its terminal.

Mac package, `desktop-macos/` (#38): offline `Pip.app` and ZIP, same file allowlist as the Windows package. `verify.mjs` (bundle check), `smoke.mjs` (drives the extracted app, 15/15; needs the Pip window to keep focus).

## Open tasks, most important first

1. **UI and UX.** Confirm ownership. The brain can do more than the screen shows. Check the mistake warning, hand-over text, "Done: … · Undo" note for trusted routines, note or voice field on the offer, "Same for the other 3?", morning line and links to Insights and Routine Builder from the app. Insights says "backend didn't answer" in live mode. The Routine Builder is a labelled simulation and does not save into the brain. The receipt shows "2026-12-14" while the pill says "Mon 14 Dec". Ask Kai which parts of the look or flow to prioritize.
2. **Server wiring (Maxi's code, `backend/api`, `backend/executor`).** Call `check_before` just before a save or send. Call `record_stop` when a run fails or is stopped. After three accepted follow-ups the fourth still came as an offer in the app; check that `finished` outcomes reach the brain so the trust ladder can act.
3. **Parked offers.** Keep one live proposal per session for now. A new notice retires any parked offer. Changed or expired offers also trigger a request to cancel their exact proposal ID. The feed rejects stale clicks even if the API is unreachable. Kai wants parked offers to stay answerable across notices. Agree on per-window or per-case approval semantics with Maxi before changing `backend/executor/runner.py`.
4. **Shared shell on macOS (`desktop-shell/main.cjs`, Maxi's).** `Menu.setApplicationMenu(null)` leaves the Mac without app and Edit menu, so Cmd+Q and copy/paste likely fail. The tray icon is 32×32, likely too big. `desktop-shell/test/app.test.mjs` expects `INV-204` in the pill text, which changed in #74. Fixes are written in PR 104's description. No app icon exists in the repo.
5. **Packaging.** PRs #106 (macOS with opt-in Watch), #105 (Windows) and #108 (Windows signing) are drafts. Chrome #110 merged. Kai has a Mac for hardware checks. The #104 replay used local ad-hoc signing. Finder transfer, Gatekeeper and notarization remain unverified. The replay verifier needs permission to create symlinks on Windows.
6. **Issue #27** (CI runs the Pip tests on every PR): assigned to Kai, not started.
7. **Langfuse.** Tracing is in the brain. Mock eval sends no traces; a live eval run is needed for a Langfuse link. The free plan had one extra seat, used for Maxi.
8. **Video and submission.** Not started on Kai's side. A first run-through script is below.

## Product decisions Kai made

- Goal: Pip does as much as possible alone and asks as rarely as it can, while the user can trust it fully. Quality first, privacy second. Speed must not cost accuracy.
- Medium sure → a short question. Not sure → silence. No "held back" note in the live UI, only in History.
- Trust ladder: ask first → on its own after 3 clean accepts, shown as "Done: … · Undo". One undo drops it back. Never automatic for sends or anything that cannot be undone.
- Repeat offer only after the first run and only if more is visibly waiting.
- No "save as routine?" pop-up. Suggested routines arrive quietly as drafts that ask first. A habit = same start cue + same saved result on different cases. A draft is tested on past cases before it is promoted.
- A note (typed or voice) may only change what the routine card allows. "Send without asking" stays refused.
- The pop-up limit holds back interruptions only, never work. Adaptive, 1 to 6 per hour.
- Offers are parked, not thrown away, when the user switches windows.
- Watched learning patterns stay on the local machine.
- Shared routines arrive as a draft that asks first and can be adapted with one sentence.
- Routine editing must work for a normal user, not an engineer.
- The morning line must explain itself: "4 customer replies are waiting. I can set the follow-up for 3 of them. 1 is unclear, so that one is yours."
- Kai does not trust offline mode for the demo; the live model is better on new wording.
- Not decided: a "lock in" nudge when the user drifts off (advice was: only opt-in, as "your work is ready"); a multi-app task like Marble's own demo (advice: a smaller version, after wiring); a global shortcut.

## Run it

```bash
MOCK_MODE=true PIP_TODAY=2026-12-07 python3.12 app/start_local.py --open
```

Desk on http://127.0.0.1:3000, API on http://127.0.0.1:8000, offline replay, fictional invoices.

Preview Insights and Routine Builder from the repo root. Limit the server to the desktop assets so local configuration and Git history stay private.

```bash
python3 -m http.server 3100 --bind 127.0.0.1 --directory desktop
```

Open [Routine Builder](http://127.0.0.1:3100/builder.html?api=mock) and [Insights](http://127.0.0.1:3100/insights.html?api=mock). Stop the server with Ctrl+C.

For an explicitly authorized macOS Watch test only, use a separate Chrome session containing only the synthetic desk. Watch can read text from the selected app. Use the mock API above and stop Watch with Ctrl+C before switching to personal content.

```bash
python3 -m backend.watch --on --apps "Google Chrome" --no-screenshots --notify --feed-port 8765
```

Mac package:

```bash
cd desktop-shell && npm ci --prefer-offline && cd .. && node desktop-macos/build.mjs && node desktop-macos/verify.mjs && node desktop-macos/smoke.mjs
```

## First demo run-through (clicked through on main, offline mode)

1. Watch is off, Pip is asleep. Turn Watching on. Nothing pops up.
2. Open INV-204, "Read latest reply", pause. Pill: "Follow up Mon 14 Dec?".
3. Click the pill. The card shows the quoted sentence, the reason, "Trusted routine". The date is in the form and can be edited.
4. "Save follow-up". Five steps are listed, Pip says "Saved · all done". Undo restores it.
5. INV-118 ("expect to pay soon") → "Draft reminder INV-118?". Nothing is sent.
6. Silence: a notice with "Our payment cleared on Tuesday" returns `stay_silent`, reason `payment_already_made` (API only; the desk has two invoices).
7. After a few accepted follow-ups `GET /api/v1/learned` lists "Schedule follow-up: does this on its own".
8. Routine Builder: one sentence becomes a routine card with a test box (simulation).

## Local leftovers on Kai's Mac

- Check with Kai before cleaning up worktrees for #38, #89, #101 or #112. A merged branch can still contain local edits or ignored build artifacts.
- The built Mac app is in `../marble-make-it-exist-wt-38/desktop-macos/dist/` (not in git).
- T3 Code 0.1.15 is installed. It has no team mode: T3 Connect links one person's own devices. Giving a teammate access means they control that machine and use its signed-in agents.
