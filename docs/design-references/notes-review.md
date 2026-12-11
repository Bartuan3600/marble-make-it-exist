# Background agents, review inboxes, approvals and trust patterns

The folder holds 16 screenshots: /private/tmp/claude-501/s/535745375764/scratchpad/refs/review/
Modes: (1) inline autocomplete, (2) takeover, (4) event-triggered, (6) batch in the background with a review inbox.

---

## 1. Superhuman Mail: Auto Reminders and Auto Drafts (follow-up drafted in the background)
- URL: https://help.superhuman.com/hc/en-us/articles/46005658551053-Auto-Reminders-Auto-Drafts (the link /articles/40144492186515 redirects here)
- Images: `superhuman-auto-reminders-autonomy-settings.png`, `superhuman-auto-draft-placeholder-versions.png`
- **What the UI does:**
  - **Settings:** One "Reminders" settings panel controls when the AI helps. It has a default reminder ("in 2 days at 8:00 AM if no reply") and three Auto Reminders choices: "All messages that need a follow-up" (the AI decides), "All messages with an external recipient", or "No messages". There is also a "Weekdays Only" box.
  - **Draft:** Inside the thread, the ready draft is labelled in green: "Auto Draft to nina@…". Chips above it let you switch between reply versions ("Will clarify shortly / Happy to expl… / Let's discuss it").
  - **Placeholders:** When the AI can't infer a fact, it leaves an upper-case placeholder (CUSTOMARY_ESCALATION_DEFINITION). The help text says Mail warns you before you send if a placeholder is still there.
  - **Actions:** The draft footer has Send / Send later / Remind me / Share draft, plus a trash icon to discard.
  - **Timing:** Text on the page (I did not see this in the UI) says follow-up drafts are written about an hour before the reminder comes back.
- **What to steal:** This is almost exactly our invoice-desk flow ("no reply → draft a payment reminder or schedule a follow-up").
  - (a) Mark agent work in place in the user's own app with a clear "Auto Draft" label.
  - (b) Use placeholders instead of made-up amounts or dates, and block sending while one is still there.
  - (c) Show 2–3 version chips: "Remind now" vs "Schedule follow-up" could be two chips the user flips with Tab.
  - (d) Offer a three-level setting: AI decides / always / off.
  - Fits modes 4, 6 and 1. The settings panel is our "when should I help" control.

## 2. Linear Triage Intelligence: "Why this suggestion" and show / auto-apply / hide per suggestion type
- URL: https://linear.app/docs/triage-intelligence
- Images: `linear-triage-why-this-suggestion.png`, `linear-triage-show-autoapply-hide-settings.png`
- **What the UI does:**
  - **Suggestion strip:** A compact "Triage Intelligence" strip sits under the issue title. It shows suggestion chips (assignee, project, labels), and chips that have already been applied have a check mark. It also has "Duplicate of" and "Related to" rows.
  - **Reasoning popover:** Clicking a chip opens "Why this assignee was suggested", with 2 short evidence bullets (for example "Currently handling MCP list_issues bug updated today"). It also shows an "Alternatives" chip, a single "Accept suggestion" button and a thumbs-down.
  - **Behavior settings:** A team setting lets you choose Show / Auto-apply / Hide separately for each suggestion type (assignee, project, label, team, duplicate, related). You can filter to specific values, and a type can be "Inherited from workspace".
- **What to steal:**
  - The "why" popover format: 2 bullets of concrete evidence, one alternative, one accept button and one "bad suggestion" button. For us: "Why a reminder? Customer said 'will pay next week' 9 days ago; invoice 21 days overdue."
  - Autonomy set per action type: "draft reminder = auto-apply, send email = show, schedule call = show". This lets the agent earn autonomy one action at a time.
  - Fits modes 2, 4 and 6, and the trust story in general.

## 3. OpenAI Codex (cloud tasks): finished-task review with summary, test evidence, files and diff
- URL: https://openai.com/index/introducing-codex/ (served in German, with the original launch images)
- Images: `codex-task-review-test-receipt.png`, `codex-task-review-citation.png`
- **What the UI does:**
  - **Header:** The finished task opens as a two-pane review. The header has the title, date, source ("Codex CLI") and the +46 −11 change size.
  - **Left pane:** The original request, a short "Summary" in bullets, a "Testing" section with a green check next to the command it ran, a "Files (2)" list with per-file +/− counts and a "New" badge, and "Worked for 4m 28s" with thumbs up/down.
  - **Right pane:** Diff and Logs tabs. Hovering a citation chip pops up the exact terminal output (test passed) or the file lines it refers to.
  - **Unsure:** I did not see a "Create PR" button in these images. The current docs say you can open a PR from the task.
- **What to steal:** The receipt structure for one finished background task:
  - what you asked → what I did (2 bullets) → proof (check-marked evidence) → artifacts touched (with counts) → how long it took → feedback.
  - Every claim in the summary links to its evidence. For us, "Reminder drafted for INV-5203" would link to the customer email we read and the invoice row.
  - Fits mode 6 (review inbox item) and mode 2 (post-takeover receipt).

## 4. GitHub Copilot coding agent: draft PR, session log and iterating through comments
- URL: https://github.blog/news-insights/product-news/github-copilot-meet-the-new-coding-agent/ (blog.github.com)
- Images: `github-copilot-agent-pr-comment-iterate.png`, `github-copilot-agent-session-log.png`
- **What the UI does:**
  - **Draft PR:** The agent's work lands in the normal review surface, a pull request. The blog says these PRs are always drafts.
  - **Iterating:** The human leaves a normal review comment ("Let's make the testID mandatory…"). Copilot (marked with an "AI" badge and "Author") replies in the thread with what it changed and why. It links the commit and asks for 👍/👎 feedback.
  - **Session log:** A "View session" page lists Sessions with status and duration ("Session 1, Completed, 7m 18s"). It shows the agent's narrated steps with collapsible tool outputs ("View repository", "View package.json").
- **What to steal:**
  - Put the agent's output into the surface the person already reviews, not a new dashboard. For the invoice desk, that means the draft sits in the mail client's drafts and the follow-up sits in the calendar.
  - Corrections in plain language that the agent picks up.
  - A per-run log with status and duration that folds open when someone wants to audit it.
  - Fits modes 6 and 2. The session log maps to our "what I clicked and typed" replay.

## 5. Zapier: per-tool "Require approval before running", review-request email and audit log
- URL: https://zapier.com/blog/human-in-the-loop/
- Images: `zapier-require-approval-per-tool.png`, `zapier-audit-log-approvals.png`
- **What the UI does:**
  - **Approval toggle:** In the "Add tool" dialog for an AI step (for example Google Calendar, Create Detailed Event) there is a "Require approval before running" toggle: "The run will pause and ask you to approve before using this tool."
  - **Review email:** The article also shows an email titled "A Zap requires your review to proceed" with a "Go to Zap" path. I saw it in the screenshot but did not save it.
  - **Audit log:** The audit log lists Activity / Object / Performed by / Date, including rows such as "Approval request to publish sent" and "…approved".
  - **Confidence-based routing:** The article text describes it: below a confidence threshold, the agent defers to a human. Its example is an invoice-processing setup that sends exceptions to a person.
- **What to steal:**
  - An approval gate set per action, not per agent. Reading email and drafting needs no gate; sending email or writing to the ledger gets one.
  - Hand off to the human when confidence is low.
  - An audit list of approvals: who approved, when, and on what object.
  - Fits modes 4 and 6.

## 6. Marble Cognition (marblecognition.com): process steps where one step is "You review", plus "what Marble sees" redaction
- URL: https://marblecognition.com/
- Images: `marble-process-steps-you-review.png`, `marble-pii-redaction-what-marble-sees.png`
- **What the UI does:**
  - **Process card:** In the "Identify" step of the scroll-driven story there is a card called "Settlement work · 145 h / week · 3 teams". It lists the steps Receive statement ✓, Match payments ✓, Resolve exceptions (orange dot, "You review") and Post to ledger ✓. The agent does the routine steps and the human keeps only the exception.
  - **Redaction view:** The Security section has a drag slider comparing "On screen" with "What Marble sees" on an invoice approval screen (INV-5203, €1,860.00). The name, IBAN and address are highlighted on the left and replaced by "Name redacted" / "Account no. redacted" on the right.
  - **Recording control:** The page states that employees decide when Marble records.
  - **Not found:** I did not find a real product "ready for review" inbox on the site. These are marketing illustrations, not app screenshots.
- **What to steal:** This is the judges' own mental model.
  - Show the task as a checklist of steps with ✓ for steps the agent finished and one highlighted "You review" step for the exception.
  - Use their visual language: white cards, thin rules, a small orange dot for "needs you".
  - Add a "what the agent sees" or recording indicator to build trust, since the person controls recording.
  - Fits modes 2 and 6, and the fit criterion.

## 7. AI UX Playground: Agents pattern library (approval, autonomy, reversibility, delayed send, escalation)
- URL: https://www.aiuxplayground.com/patterns/agents
- Images: `aiux-hitl-suggest-confirm-execute.png`, `aiux-reversibility-delayed-execution.png`, `aiux-escalation-handoff-recovery.png`
- **What the UI shows:** Small pattern cards:
  - **Human in the loop:** A message preview ("To Alex, Friday lunch…") with Cancel / Send.
  - **Suggest / Confirm / Execute:** An "Ask first" step list (Draft renewal email: Done, Update CRM: Now, Send email: Next) with "Needs approval" and an Approve button.
  - **Reversibility Marking:** Actions carry an "Easy undo" or "Hard undo" label (update draft = easy, send outbound email = hard).
  - **Time-Delayed Execution:** The card literally reads "Send email · Invoice follow-up. You can cancel for a few seconds…", with Pending and Cancel.
  - **Escalation Thresholds:** "Auto-run under $500" with "Pay vendor invoice" flagged as needing approval.
  - **Human Handoff** and **Error Recovery** ("Retry 1 of 3", "Hand off to human").
  - The library also lists Autonomy Budgets ("18 of 50 actions, 12 min left, Pause"), Autonomous Mode Display, Ambient Presence ("Needs you, Waiting on approval") and Blast Radius preview. I saw these in the page text and partly on screen, but did not save them.
- **What to steal:**
  - Time-delayed send with Cancel for the moment the reminder actually goes out. It gives the person a few seconds to undo without a modal.
  - "Easy / hard undo" labels on each step in our plan preview.
  - A step list with the current step marked "Now" while the agent takes over.
  - Fits modes 2, 4 and 6.

## 8. HatchWorks: Agent UX patterns (Action Receipt, Evidence Panel, Checkpoint Gates, Autonomy Levels)
- URL: https://hatchworks.com/blog/ai-agents/agent-ux-patterns/
- Image: `hatchworks-action-receipt-evidence-gates.png` (a text-only article with no UI illustrations, so the screenshot is of the pattern text)
- **What it says:**
  - **Pattern 4, Autonomy Levels (Suggest → Draft → Execute):** Set autonomy per workflow or risk level, start low, and let the agent earn more.
  - **Pattern 5, Two-Phase Actions:** Show the plan, validate it, then execute with a receipt. The article calls this non-negotiable for finance ops and customer communications.
  - **Pattern 6, Action Receipts:** What changed, where, references, timestamps, which agent, and a rollback option.
  - **Pattern 7, Evidence Panel:** Show sources and rationale, not chain of thought, and let users challenge a source.
  - **Pattern 8, Human Checkpoint Gates:** Approve the plan, the execution, the final output or the exceptions.
- **What to steal:** Use it as the checklist for our receipt card after a takeover or batch run.
  - Fields: Done: drafted reminder for INV-5203 in Outlook drafts · Not done: not sent · Evidence: customer reply of 3 Dec · Undo: delete draft.
  - Fits modes 2 and 6.

## Not captured (attempted)
- **Microsoft HAX design patterns:** The pattern overview page loaded, but the HAX Design Library link and the guideline pages hung or froze the tab twice, so I moved on. A search result says the HAX G8 "Support efficient dismissal" examples include Copilot in Word's X / "Stop generating".
- **Lindy:** The docs URL for human-in-the-loop redirected to a Best Practices page that has no approval UI.
- **Codex docs:** developers.openai.com/codex/cloud redirected to learn.chatgpt.com, and I did not capture it.
- **Not attempted for lack of time:** Cursor background agents, Devin, UiPath Action Center and Decagon/Sierra.

---

## Top 3 takeaways for our design
1. **Show finished work as a short receipt with evidence, in the user's own app.** Use this structure: request → 2-bullet summary → proof links (the customer email we read, the invoice row) → what was touched → what was NOT done ("not sent") → Undo. Sources: Codex, Hatchworks receipt, Copilot draft PR. In the batch inbox (mode 6), each row is one of these receipts with Tab = approve and Esc = discard.
2. **Earn autonomy per action type, with "why" one click away.** Use Linear-style Show / Auto-apply / Hide per action (draft reminder, schedule follow-up, send). Add Superhuman's three-level setting (AI decides / always / off), and a "Why this?" popover with 2 evidence bullets plus 1 alternative. Low confidence or a missing fact becomes a placeholder or a handoff, never a guess (Superhuman placeholders, Zapier confidence routing).
3. **Make the risky step reversible for a few seconds and mark the one step that needs the human.** Sending the reminder email uses a cancelable "Sending in 5s · Esc to cancel" (the AIUX time-delayed execution card is literally an invoice follow-up). Plan steps carry easy/hard-undo labels. In the step checklist, the human-only exception gets an orange "You review" dot, exactly like Marble's own illustration.
