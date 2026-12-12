# Etc. (Eti) · Task Autocomplete for the Marble Track

> **Current focus (`2026-12-12 13:05 CET`):** Get the **macOS native `Etc.app` MVP flow** working end-to-end on `main` (keyboard/click first: Numbers example row → offer → inspect → approve → verified write → Undo + saved rule) before merging or building any extra features.  
> **Hard submission deadline:** Sat 12 Dec 2026, **23:59 CET** · **Feature freeze:** ~**20:30 CET**.

**Etc.** (formerly Pip) is a macOS desktop companion with a mascot, **Eti**. You perform a repetitive task once by hand (e.g. log one invoice row in Apple Numbers); Eti notices, asks `"Same for the other 3?"`, fills the rest only after your explicit approval, verifies every written cell by read-back, and offers safe **Undo**.

[Team desk](TEAM-DESK.md) · [Contributor rules](AGENTS.md) · [macOS native app guide](desktop-native/README.md) · [Team handoff](docs/handoff-team.md) · [Track brief](docs/marble-reference/event-and-judging.md) · [Langfuse challenge](docs/langfuse-reference/README.md) · [API](contracts/openapi.yaml)

## macOS MVP (`desktop-native/`, on `main`)

Run from the repository root on macOS (Xcode 26 / Swift 6.2 / macOS 26):

```sh
sh desktop-native/build.sh && open desktop-native/dist/Etc.app
```

Offline check without personal data or Numbers:

```sh
sh desktop-native/verify.sh
```

See [desktop-native/README.md](desktop-native/README.md) for the full Numbers rehearsal steps, keyboard shortcuts (`⌃⏎` approve, `⌃Esc` stop/dismiss, `⌃/` inspect, `⌃T` push-to-talk), and saved-rule flow.

## Current Progress & Parked Work (Saved as PRs)

To keep the team focused on getting the macOS MVP rock-solid first, background agent threads were paused and all in-progress / follow-up work has been preserved on branches and PRs. **Live macOS observations** and **simulated/automated checks** are tracked separately below.

| Area | Status (Live vs. Simulated) | Saved PR / Branch |
|---|---|---|
| **Core macOS `Etc.app` (Numbers + Pill + Window + Menu Bar + Mail → Reminders)** | **On `main` (`e93f99d`).** Earlier keyboard Numbers run passed live on `1afefa6` (17.9s). Speed-up (`0b1f4a5`), Undo separation (`f836efd`), story window, and menu bar Pause/Undo are merged and verified in simulation (143 Swift tests, 3 rows vs. 2 rows with €1,000 limit, safe Undo). **Next:** confirm full keyboard/click flow + Undo + saved rule live on `main` (`e93f99d`). | Merged via `#133`, `#141`, `#144`, `#146` |
| **Native macOS Window Sidebar & Typing Fix** | **Open PR (`MERGEABLE`).** Adds sidebar (Home, What Eti knows, Activity, Routines, Settings) and stops stray typing from landing in the rule field. CI only needs a `Closes #<issue>` line. | PR `#148` (`mert/window-flow` → `main`) |
| **Learning Date Corrections & Tied-Column Questions (`#149`)** | **Open PR (`CI green`, `MERGEABLE`, simulated/unit tested).** Learns corrected date style, asks only when tied source columns change remaining rows, and silently checks the next manual row. Unverified live on Mac. | PR `#151` (`issue/149` → `main`) |
| **Langfuse Tracing for Native Numbers (`#142`)** | **Open Draft PR (simulated/unit tested).** Streams native Numbers decisions/read-back/Undo outcomes to Langfuse when keys are present; isolated Mac staging script prepared (`Start-Etc-Tracing.command`). No live native traces or 60s video recorded yet. | PR `#147` (`issue/142` → `issue/119`; retarget to `main`) |
| **Second App: TextEdit Explicit-File List (`#140`)** | **Open Draft PR (8/8 simulated `TextEditTests` pass on Mac; `CONFLICTING` with `issue/119`).** Live TextEdit run blocked on Accessibility `noPermission` on both test Macs. | PR `#143` (`issue/140` → `issue/119`; retarget/rebase on `main`) |
| **Web / Chrome Wrong-Invoice Guard Fix (P1 on web desk)** | **Open Draft PR (149 Python Recall + 14 Chrome extension tests pass).** Rejects payment replies naming a different invoice ID (e.g. `INV-118` while `INV-204` is open) in shared Recall and Chrome extension. No established impact on native macOS `Etc.app`. | PR `#152` (`save/chrome-wrong-invoice-fix` → `main`) |
| **Broader Document Adapters: Excel, PDF, Word, Text (`#150`)** | **In progress by Kai (outside core MVP).** File-table adapter for CSV/TSV/TXT/MD/RTF + ZIP reader/writer drafted; Excel/Word/PDF pending. | Issue `#150` |
| **Legacy Standalone Packaging (Windows / Electron Mac)** | **Parked Draft PRs (`CI green`, pre-native `Etc.app`).** Kept for reference only unless needed post-MVP. | PR `#105` (`#95`), PR `#106` (`#96`), PR `#108` (`#47`) |

## Ideas & Backlog — What We Could Do After macOS MVP Works

Once the core keyboard-first macOS `Etc.app` Numbers + Rule + Undo flow is verified cleanly on `main`, here are the highest-value next steps in priority order:

1. **Polish & merge macOS UI (`PR #148`):** Add `Closes #<issue>`, merge sidebar + rule-field typing fix, and re-verify `Etc.app` on Mac.
2. **Live spoken approval (`"Yes"` / `"Yes, but skip the last one"`):** Verify real-mic approval & Undo once Watching/pill visibility and keyboard MVP are confirmed solid (simulated voice already passes 7/7 trials).
3. **Smarter learning from one correction (`PR #151` / `#149`):** Merge date-style learning and tied-column disambiguation questions, then demo on a fresh table.
4. **Langfuse live traces + 60-second Langfuse challenge video (`PR #147` / `#142`):** Retarget to `main`, run one real traced Numbers session with personal `.env` keys, add an online evaluator, and record the 1-minute take.
5. **Second-app expansion (`PR #143` TextEdit & `#150` Excel/PDF/Word/CSV):** Grant Accessibility on one recording Mac and prove a live second-app fill + Undo; keep Numbers as the core film if any-app is not proven live by **16:00 CET**.
6. **Live Mail → Reminders scene:** Rehearse fictional invoice email → dated Reminder → read-back → Undo on the recording Mac.
7. **Web / Practice Desk follow-ups (optional, non-native):** Land the saved Chrome wrong-invoice draft PR and fix the mobile practice desk scroll timing (`app/demo.js:98` vs. iframe resize at `:392`).
8. **Submission pack (required before 23:59 CET):**
   - 2–3 minute demo video (target filming start **19:00 CET**).
   - Finalize judge-first README + one-sentence truth-checked **Privacy** and **"Where is the AI?"** statements.
   - Short pitch deck & assign one Hack&More submitter (`Start Submission`).

---

## Legacy Practice Desk & Cua Reference (Earlier Web / Docker Prototype)

Pip watches a local practice desk when you switch it on. Read an invoice reply, pause, and open the small suggestion at the bottom of the tab. You can edit the proposed value in the form, approve the change or press Esc to dismiss it for that case. The agent checks the result and hands control back to you.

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
