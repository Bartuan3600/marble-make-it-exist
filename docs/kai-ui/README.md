# Kai's idea — UI spec (the UI is the core of this idea)

Screenshots from the clickable mock (https://claude.ai/artifact/DvP2VAd5S38gEd7SAvk23m). Rebuild this look and behavior; do not replace it with a generic popup, sidebar or chat.

| | |
|---|---|
| ![Offer](1-offer-pill.png) | ![Details](2-details-panel.png) |
| ![Ask mid-run](3-ask-mid-run.png) | ![Mac app](4-mac-app.png) |

## The mascot (always the same element)
- A small round ball with two dot eyes, **half cut off by the bottom screen edge**, centered (where the Wispr Flow bar sits). Our own character.
- **Watching:** nothing on screen at all. It is invisible until it can help.
- **Offer:** the half ball peeks up; a **slim dark pill** grows out of it to the right. Max ~6 words + key hint: `Follow up INV-204? ⌥→`. Nothing else.
- **Working:** same pill, `Step 2 of 3` + thin progress bar. The agent works in its **own background tab** (`agent · P-104`), the user keeps working elsewhere.
- **Asking mid-run:** same pill, a yes/no question: `Vendor review for P-104? ⌥→`. The agent tab says "Agent is waiting for your answer".
- **Done:** `Done · 9 s`, then the mascot sinks away.
- **Wave-off:** Esc / ⌥← → mascot sinks away, short fading note "OK, won't ask for this case again today".

## Details panel (hover pill 0.3 s, or ⌥↑)
Narrow dark card above the pill (~230 px), three parts only:
1. **What**, with real values: `Follow-up: Fri 11 Dec 2026` / `Reminder draft to Alder Studio` / `P-104 → Vendor review`
2. **Why**, one line: `Reply names a date → follow-up`
3. **Source**, small grey: `From 2 past runs · saves ~1 min` (+ `Draft only, not sent` when something would go out; `⌥↓ other` only if another option exists)
No click lists, no key legend, no long text.

## Keys (only while the mascot is visible, always with ⌥ so typing is never affected)
`⌥→` accept · `⌥←`/`Esc` wave off · `⌥↑` details · `⌥↓` other option · `⌥Space` add a note/guardrail ("mention the 5% late fee").

## Steering
Click into the agent's tab → it pauses at once. Type a note (⌥Space) → it resumes with the correction.

## When it asks (trust rule)
It asks when the case does not match its past runs (P-104: preferred vendor inactive, an active alternative exists → past runs went to Vendor review, never switched vendors), and before anything is sent out (drafts only).

## The Mac app (Wispr Flow style, sidebar: Routines / History / Settings)
- **Routines:** learned routines with "learned from N runs" and a **trust level per routine**: `Always ask` / `Run without asking` (e.g. under €500). `+ Record a new routine`.
- **Routine detail:** steps, the decision rule in plain words (editable), trust switch.
- **History:** past runs with result, time, "asked first".
- **Settings:** watched apps (Chrome, Mail), quiet hours, keys.

## Learn (stretch)
After the user does a new task by hand once (e.g. logs P-101 in an "Orders log" sheet), the pill asks once: `Save as routine? ⌥→`.

## Honest notes
- Times in the mock (6–9 s) are placeholders; real computer use is more like 20–40 s.
- Browser tab first; desktop mode (real Mac apps) later.
