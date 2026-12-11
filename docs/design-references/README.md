# Design references: how other products do "notice → ask → finish"

Screenshots of real product UIs, collected on 11 Dec for our Task Autocomplete design. Each one comes with what to borrow. Mode numbers: **1** inline autocomplete · **2** takeover of a started task · **4** event-triggered · **6** batch in the background with a review list.

Raw research notes, with source URLs and per-image detail: [notes-takeover.md](notes-takeover.md), [notes-overlay.md](notes-overlay.md), [notes-review.md](notes-review.md). The notes mention more images than are kept here. Only the strongest 25 were copied.

## Top takeaways

1. **The offer is a checklist, not a chat.** Show the recognized task, the evidence ("matched to N past runs"), the steps already done and the steps left, with `Tab` to finish. The same card then becomes the progress view and the receipt. This is how Marble's own demo works.
2. **Always show who is driving.** Use two labelled cursors ("You" and "Agent"), a status pill with Stop at the point of action, and a menu-bar or notch status for background work. Esc stops at any time.
3. **Explain and earn trust.** Put "Why this?" one click away (evidence plus one alternative) and set autonomy per action type (show / auto-apply / off). Pause before anything irreversible, such as sending.
4. **Finish with a receipt and exceptions only.** Show what was done, the proof, what was *not* done, and Undo. A batch run ends with the totals plus the few items that need a human.

## 1. The judges' own reference: Marble's demo

| | |
|---|---|
| ![](img/marble-gif-02-recognized-task-tab.jpg) | **Recognized mid-task.** "Matched to 37 past runs · 3 of 6 steps already done". A checklist with the user's own steps ticked, `Tab to let your agent finish · 3 steps left`, faded preview values in the spreadsheet row, and a "You" cursor. Modes 1, 2. |
| ![](img/marble-gif-03-agent-cursor-progress.jpg) | **The agent takes over.** An Agent-labelled cursor works through the remaining steps while the checklist ticks off. Mode 2. |
| ![](img/marble-gif-05-done-in-7s.jpg) | **Done in 7 s, against about 2 min by hand.** The finish state *is* the pitch: time saved, logged, replied, "you never left the task". |
| ![](img/marble-process-steps-you-review.jpg) | **Marble's website.** A process where one step is marked "You review". The human-only step gets its own marker. Mode 6. |

## 2. Inline autocomplete: suggestions in the field itself

| | |
|---|---|
| ![](img/powerapps-formfill-2-accept-one-and-accept-all-bar.jpg) | **Power Apps form fill.** Suggested values sit in tinted fields, each with its own ✓. A top bar reads "Suggestions will not be saved until you accept them", with **Accept all** and **Clear all**. This is the closest match to filling in the invoice desk. Mode 1. |
| ![](img/bc-autofill-2-suggestion-card-why-keep-discard.jpg) | **Business Central.** A value pre-filled in italics with ✓ and ✕. ⓘ opens "Frequent choice: the most frequently used value for this field in your company", with Keep, Discard and thumbs up or down. This is "why" based on past runs. Mode 1. |
| ![](img/cursor-tab-4-jump-here-pill.jpg) | **Cursor.** A "Tab to jump here" pill guides you to the next place an edit is needed. For us: "Tab → next invoice". Modes 1, 6. |
| ![](img/gmail-smart-compose-1-ghost-greeting.jpg) | **Gmail Smart Compose.** Grey ghost text that Tab accepts and typing ignores. The baseline people already know. Mode 1. |
| ![](img/grammarly-2-suggestion-card-inline-diff-accept-dismiss.jpg) | **Grammarly.** A suggestion card anchored to the text, with an inline before/after diff and accept/dismiss. Mode 1. |

## 3. Takeover: the agent drives the screen

| | |
|---|---|
| ![](img/gemini-chrome-auto-browse-take-over-task.jpg) | **Gemini in Chrome.** The tab the agent controls glows, and a floating "Take over task" pill is always there. At a sensitive step it hands back, says why in one sentence, and offers one button. Mode 2. |
| ![](img/perplexity-comet-clicking-pill-and-stop.jpg) | **Comet.** A "Clicking…" status pill with a stop square at the point of action. The user can add details while it runs. Mode 2. |
| ![](img/perplexity-comet-allow-once-always-allow.jpg) | **Comet.** Three trust levels on the offer: try without / allow once / always allow. Maps to Esc / Tab / a learned rule, and leads into mode 6. |
| ![](img/cua-spaces-agent-desk-labeled-agent-cursor.jpg) | **Cua Spaces (Marble's stack).** The agent works on its own "Agent desk", with a labelled cyan cursor and a menu-bar dot. Fits background work. Mode 6. |
| ![](img/claude-chrome-cowork-completed-task-summary.jpg) | **Claude in Chrome / Cowork.** A month-end close finishes with the totals and "a few things worth your attention", meaning exceptions only. Template for the batch review. Mode 6. *(Low-res video frame.)* |
| ![](img/arxiv-2602.07283-table2-explainability-user-control.jpg) | **IUI '26 paper: the design space for computer-use agents.** A checklist of what users need: preview of the next step, stop/pause, take over, revert, risk levels. Use it to audit the demo and in the pitch. |

## 4. Review, receipts and autonomy

| | |
|---|---|
| ![](img/linear-triage-why-this-suggestion.jpg) | **Linear Triage Intelligence.** Suggestions shown as dashed chips. "Why this was suggested" gives bullet-point reasons, an **Alternatives** row and **Accept suggestion**. Our Ask step. Modes 1, 2. |
| ![](img/superhuman-auto-reminders-autonomy-settings.jpg) | **Superhuman Auto Reminders.** Remind in 2 days if no reply, automatically for "all messages that need a follow-up", weekdays only. Literally our domain: autonomy settings for follow-ups. Mode 6. |
| ![](img/codex-task-review-test-receipt.jpg) | **Codex.** A finished background task with a summary, proof such as test output, and the changes made. Receipt structure for each batch item. Mode 6. |
| ![](img/aiux-reversibility-delayed-execution.jpg) | **AI UX Playground.** Delayed execution: "Sending in 5 s · cancel". The example is an invoice follow-up. Use it for the send step. Modes 2, 6. |

## 5. Ambient overlays and status

| | |
|---|---|
| ![](img/highlight-drafts-ready-panel.jpg) | **Highlight AI.** A calm "Drafts ready for you" panel lists background work with app icons. Our "while you were away" list. Modes 4, 6. |
| ![](img/alcove-notch-compact-live-activity.jpg) | **Alcove.** Status in the Mac notch, ambient until it matters. Our menu-bar agent status ("3 drafts ready"). Modes 4, 6. |
| ![](img/heyclicky-dashed-highlight-target.jpg) | **Clicky.** A dashed box around the element the agent is about to click. Preview of the next click. Mode 2. |
| ![](img/sensible-agent-binary-choice-prompt.jpg) | **Google's Sensible Agent research.** A proactive suggestion reduced to one yes/no choice, answered with a tiny gesture. Keep offers binary. Modes 1, 4. |
| ![](img/raycast-launcher-tab-to-quick-ai.jpg) | **Raycast.** The accept key is printed in the field ("Quick AI ⇥"). Show the key, don't make people guess. Mode 1. |
| ![](img/cluely-glass-overlay.jpg) | **Cluely.** A dark glass overlay opened with a hotkey. Good visual language, but it's built to stay hidden from screen share, so take the look, not the hiding. |

Screenshots are © their respective owners, kept for internal reference in this private repo. Don't republish them.
