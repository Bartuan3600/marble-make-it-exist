# Team handoff: Etc. (Sat 12 Dec, updated ~11:15)

Written by Kai's agent, approved by Kai. Read this first, then `desktop-native/README.md`.

## The product in one line
**Etc.** is a Mac app with a dog mascot, **Eti**. You do a task once by hand (e.g. log one invoice row in Numbers); Eti notices, asks "Same for the other 3?", fills the rest after your yes (key ⌃⏎ or voice), checks every row, and offers Undo. Marble track: Notice → Recall → Ask → Finish.

## Who does what
- **Kai** (+ his agent): UI/UX/design only, `desktop-native/Sources/Pip/**` (pill, dog, card, window, first start, look, wording).
- **Maxi** (+ his agent): everything not UI: engine (`Sources/PipCore`), backend, voice recognition, tests, demo workbook, README, recording-Mac setup.
- **Mert**: see "Mert's tasks" below.
- Talk on GitHub issue #9. Posts under someone's name only with their OK.

## How we work together
1. Check issue #9, open issues and PRs before starting anything and before pushing.
2. Post one line on #9 when you start (what, which files/branch) and when it's pushed (commit) or blocked.
3. Stay in your lane (Kai UI, Maxi everything else, Mert film/submission/rehearsal). Need another lane? Ask on #9.
4. One app branch `issue/119`: pull before push, no force-push, never `main`.
5. Small, frequent pushes; `sh desktop-native/verify.sh` stays green.
6. Bugs go to #9 with the exact error line and the owner.
7. Whoever changes the status updates this file.

## Branches
- `issue/119` (PR #133, draft): the native app. Pill, routine card, Numbers scene, voice UI, real-pill wiring to the Numbers engine. Main working branch for the app.
- `issue/138` (PR #139): Maxi's rehearsal build: demo workbook `desktop-native/fixtures/Payables (sample).numbers`, recording setup in its README, Reminder checks. **Merged into `issue/119`** (17a915a).
- Never commit to `main`. One issue = one branch.

## Run it
```bash
sh desktop-native/build.sh && open desktop-native/dist/Etc.app
```
Demos without real data: `--demo-routine=numbers,wait`, `--demo-voice=narrow,wait`, `--demo-table=yes`.

## Status
Works and is pushed:
- Pill + Eti + card (white, honey buttons), keys ⌃⏎ yes, ⌃Esc no/stop, ⌃/ details, ⌃T talk.
- Numbers engine: learns from one typed row, fills the rest, verifies each, Undo. Passed live on Kai's Mac (Numbers Creator Studio 16).
- Real pill offers "Same for the other 3?" in live Numbers.

Also pushed (11:00, not yet seen live with real data):
- Main window as a story (headline, Notice → Recall → Ask → Finish strip, rows, Reminders), first-start screen with permissions and "Answer by voice?", routines with Pause, open at login, app icon.
- Real voice: live transcription, "yes" acts ~0.6 s after you stop talking. Not tested with a real mic yet.

Rehearsal (Kai): [recording steps](../desktop-native/README.md#numbers--one-example-and-three-proposed-rows). The first live invoice run stopped on an automatically formatted amount. PipCore now reads the displayed currency and stored value together. Check the three rows and Undo on a fresh copy before filming.

Open (Maxi): live rehearsal on the recording Mac, Mail → Reminder live, voice model download, engine details (#129 pause core, display names, undo of failed rows).

## Mert's tasks (proposal, Mert please confirm on #9)
1. **Film script + shot list** (2–3 min). Recording must start by **19:00**, freeze ~20:30, deadline **23:59**. Main scene: invoice rows in Numbers ("Same for the other 3?" → filled → checked → Undo). Supporting: voice answer, the window that tells the story. First 20 seconds must show the product, not slides. Say out loud what is a demo.
2. **Submission pack**: judge-first README section, form answers, 3 likely judge questions with answers ("What is hard here?", "Why not a ChatGPT wrapper?", "Who pays?").
3. **Rehearsal partner**: with Maxi's README, run the Numbers scene on the recording Mac once and write down what breaks.

## Rules
No secrets or `.env` in git. Only fictional data. Protected: `contracts/**`, `.env.example`, `scripts/**`. Small commits, PR with `Closes #<n>`.
