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

## Idea 2 — Maximilian Huang (@maxihuang123-svg)

- **Core workflow / user problem** — Build on Kai's desktop mascot with **Pip**, a small companion at the screen edge. Start with one recurring task in the Marble Invoice Desk: decide what to do after reading an overdue customer's reply. A clear payment date can lead to a scheduled follow-up, and a vague reply can lead to an editable reminder draft.
- **Notice trigger** — A small status chip shows whether watching is on and which window Pip is watching. The watch switch starts off. When a reply is visible and the user pauses, Pip peeks up with a short offer. It stays quiet while the user is typing, on an unfamiliar screen, or after the user dismisses the offer for that invoice.
- **Recall → Ask → Finish**
  - **Recall** — Load a versioned invoice playbook and the two relevant Marble traces. Use the actual reply to propose a follow-up date or draft, with the example behind the suggestion available in the preview.
  - **Ask** — The card shows the invoice, the exact date or draft text, and one line explaining the suggestion. The user can approve, edit, or dismiss it from the same app.
  - **Finish** — After approval, Cua fills and saves the form in the current practice tab, where the desk keeps its state. Pip shows the steps as they happen and leaves a receipt after verifying the saved result. If the user switches invoices mid-run, Pip pauses before saving.
- **7-second demo hook** — Open a fictional invoice with a new payment date, read the reply, and see Pip offer a specific follow-up. Change the date and approve it. The receipt appears when Cua finishes the UI steps.
- **Stretch** — Add a **Teach a task** mode that turns a recorded run into a playbook the user can review. Try Kai's background-tab flow when the target app shares saved changes across tabs.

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

---

## Idea 4 — Mert Ayvazoglu (@mert-ayv)

Design mock (canvas, 15 screens: full takeover flow + every trigger): https://claude.ai/artifact/NWrRLH1AfjSjNAmTSXeCct
Reference research (judging criteria, Marble's own demo, Power Apps/Linear/Cursor patterns): `docs/marble-reference/event-and-judging.md`

**Positioning:** "Cursor Tab for back-office work". Autocomplete the task *where you already are*, not a pill or chat that offers to do it.

- **Core workflow / user problem:**
  Invoice follow-up on the Marble desk: `INV-204` "we will pay Friday" → schedule follow-up; `INV-118` "expect to pay soon" (vague) → draft reminder. The clerk already knows the rule; they just repeat the same 5–6 clicks for every account.
- **Notice trigger (surfaces vs. silent):**
  - *Surfaces:* at the natural decision point (latest reply read, user idle), the agent's **next values appear as faded ghost text right in the real fields** (follow-up date shows `Fri 11 Dec`, or a reminder draft in the textarea) plus one hint: `Tab to finish · 3 steps left`. Same pattern as Marble's own "recognized task" demo and Power Apps form-fill.
  - *Also:* **event trigger:** when a new customer reply arrives, the work is already prepared and waits behind a small badge (toolbar/menu-bar icon), nothing pops up.
  - *Silent:* while typing or mid-step; on screens that match no learned routine; after a wave-off for that case/pattern. Ignoring a ghost costs nothing: keep working and it fades (Esc to dismiss explicitly).
- **Recall → Ask → Finish flow:**
  - **Recall:** past runs give the steps and a plain-language rule ("reply names a date → follow-up"). Shown as evidence on demand: ⓘ *Why this?* quotes the reply and says how many past runs matched (Linear "why this suggestion" / Business Central "frequent choice" pattern).
  - **Ask:** only when the reply is vague or doesn't match past runs: recommended action + one alternative as quick-pick chips (one click), never free text.
  - **Finish:** Tab → an **Agent-labelled cursor** does the steps on screen with a live checklist. Anything external (sending an email) stops at **Ready for review → Approve / Edit**. Ends with a receipt: "Done in 6 s · ~2 min by hand" + **Undo**, and control goes back to the user.
  - **Scale (the ROI story):** after the user handles 2 accounts, the agent offers "8 more look like this: 5 reminders, 3 follow-ups. Prepare them?" It runs them in the background and hands back a **review list** (Approve all / edit one / answer the 2 it flagged). Optional per-pattern autonomy: "Auto-schedule follow-ups when the customer names a date" (Superhuman auto-reminders pattern, Marble's "refunds under €500 run without review").
- **7-second demo hook:**
  Open `INV-204`, read "we will pay Friday" → the follow-up date field already shows `Fri 11 Dec` in grey with a `Tab` hint. Press Tab → the agent clicks through it, receipt "Done in 6 s". Then "8 more like this?" → review list → "10 of 10 done, ~18 min saved". (Counts and times in this demo are placeholders.)
- **Feasibility note:**
  The ghost preview needs no computer use: a DOM snapshot + one structured LLM call fills it in about a second. Execution on the known desk is deterministic Playwright steps (fast, undoable); screenshot-based computer use only for unknown apps (stretch). Batch reuses the same executor over a case pack (the desk's "Load a case pack"). Fits Sparsh's engine (trigger rule, Langfuse, Undo) and Kai's per-routine trust levels and background tab.
