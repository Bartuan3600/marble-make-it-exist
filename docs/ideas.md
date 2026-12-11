# Team Ideas — Marble Cognition (Make It Exist)

Each team member adds their concise concept below so `@maxihuang123-svg` can evaluate all 4 ideas and synthesize `docs/combined-concept.md` (see Issue #5).

---

## Idea 1 — Sparsh Roy (@Bartuan3600)

- **Core workflow / user problem:**
  **Task Autocomplete for Knowledge Work** starting on the Marble Invoice Desk (e.g. overdue invoice follow-ups and reminder drafts like `INV-118` / `INV-204`, with Vendor Review `P-104` as Stretch). Eliminates repetitive cross-context lookup, drafting, and status updates without forcing the user into a chatbox or prompt window.
- **Notice trigger (when it surfaces vs. stays silent):**
  - *Surfaces:* Deterministic UI event + short quiet window (e.g. clicking "Read latest reply" on an overdue invoice + `>= 600 ms` idle with `user_typing == false`), producing a compact DOM/accessibility snapshot.
  - *Stays silent:* Actively suppresses suggestions while the user is typing, browsing fast, whenever model confidence `< 0.80`, or if the user previously waved off that item/pattern (cooldown + suppression).
- **Recall → Ask → Finish flow:**
  - **Recall:** Lightweight SQLite/JSON playbook store (`trigger_pattern`, `workflow_template`, `preferences`, `feedback_stats`) seeded from Marble traces and updated live from every accept, edit, or wave-off.
  - **Ask (Trust & Wave-Off):** Non-intrusive ambient pill in the active tab → expandable preview card showing recalled sources + exact text/field diff *before* anything mutates, with 1-click `Execute (Enter)`, `Edit`, or `Wave-off (Esc)`. External sends are never executed blindly (always saved as draft first).
  - **Finish:** One fast OpenAI Structured Output call (`gpt-4.1-mini` / `gpt-4.1`) generates the validated plan + selector actions; Playwright executes those steps deterministically (~1–3 s) with an instant `Undo` snapshot. Full `Notice → Recall → Ask → Finish` spans and domain-specific evals (Timing, Trust/Wave-Off, Latency) are logged to **Langfuse** from minute 1.
- **7-second demo hook:**
  User opens overdue `INV-118` (Alder Studio), clicks "Read latest reply", pauses half a second → subtle pill surfaces → presses `Enter` → polite reminder draft is filled and saved, status updates to `Reminder drafted` in under 7 seconds, with live `Undo`, a real negative/wave-off moment proving Timing & Trust, and the Langfuse trace view.

---

## Idea 3 — Kai Qin (@nkai7)

Mock (clickable): https://claude.ai/artifact/DvP2VAd5S38gEd7SAvk23m (scenes + Mac app board)

**The UI is the core of this idea → read [`docs/kai-ui/README.md`](kai-ui/README.md) (screenshots + exact UI spec) before combining.**

- **Core workflow / user problem:**
  A tiny **mascot** on the Mac (Wispr Flow style) that autocompletes routines it learned from past runs. Demo on Marble's desks: invoice follow-up (`INV-204` clear date → follow-up, `INV-118` vague → reminder) and purchase routing (`P-104` trap). A small Mac app lists the learned routines, their rule, a **trust level per routine** ("Always ask" / "Run without asking", like Marble's "refunds under €500 without review"), history and settings.
- **Notice trigger (surfaces vs. silent):**
  - *Surfaces:* the current screen matches the start of a learned routine (e.g. invoice open + latest reply read). A half ball peeks up from the bottom edge with a slim pill, max ~6 words: "Follow up INV-204? ⌥→".
  - *Silent:* nothing on screen while it watches. No offer while typing, for unknown screens, or after a wave-off for that case.
- **Recall → Ask → Finish flow:**
  - **Recall:** routines learned from traces (Marble's + our own recorded runs) → steps + decision rule in plain words ("reply names a date → follow-up").
  - **Ask:** hover the pill (0.3 s) or ⌥↑ → tiny panel: *what* with real values ("Follow-up: Fri 11 Dec"), *why* in one line, *source* ("from 2 past runs · saves ~1 min", "draft only, not sent"). Keys only while the pill is visible, all with ⌥ so typing is safe: ⌥→ accept, ⌥←/Esc wave off, ⌥↓ other option, ⌥Space add a note/guardrail. It **asks mid-run** when a case does not match past runs (P-104: "Copper Fern inactive → Vendor review? ⌥→") instead of switching vendors.
  - **Finish:** the agent works in its **own background browser tab** (computer use from screenshots), so the user keeps working. Click into its tab = pause; type a correction; it resumes. Ends with "Done · result" and hands back control. Desktop mode (real Mac apps) is later/stretch; mode is chosen per step from the recorded app.
  - **Learn (stretch):** after the user does a new task by hand once (e.g. logging P-101 in an "Orders log" sheet), it asks once: "Save as routine? ⌥→".
- **7-second demo hook:**
  You write an email — nothing happens. You open INV-204 and read "we will pay Friday" → the mascot peeks up: "Follow up INV-204? ⌥→". ⌥→, and it does it in a background tab while you keep typing. Then P-104: it stops and asks instead of guessing.
- **Feasibility note:** real computer use takes ~20–40 s per routine, not 7 s; the mock's times are placeholders. Riskiest part = fast, reliable Notice → spike first.
