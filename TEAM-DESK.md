# 🚨 TEAM DESK — Fabulous Astra (READ & APPLY ALWAYS)

> **MANDATORY FOR EVERY TEAMMATE AND EVERY AI AGENT (Claude Code, Cursor, Codex, FirstMate).**
> **Hard Submission Deadline:** Sat Dec 12, 2026, **23:59 CET** · **Feature Freeze:** Sat **~20:30 CET**

---

## 1. Mandatory Communication Rule (ZERO Silent Blockers)
- **Talk to each other immediately** whenever you have a question, uncertainty, contract mismatch, or blocker — **never stay stuck alone for more than 10 minutes**.
- **How to ask:**
  1. Ping the teammate directly in person / team chat **AND**
  2. Drop a short `@handle` comment in the relevant GitHub Issue or PR so everyone (and every agent) has the answer in writing.
- **For AI Agents:** If anything is ambiguous across modules or contracts, **stop guessing** and explicitly tell your human which teammate (`@Bartuan3600`, `@maxihuang123-svg`, `@nkai7`, `@mert-ayv`) to ping and what exact question to ask.

## 2. Issue-Grabbing Rule (Finished? Grab Someone Else's Issue!)
We optimize for **maximum team velocity**. Nobody waits around when their ticket is done:
1. The moment you finish and open/merge your PR, immediately check all open issues:
   ```bash
   gh issue list --state open
   ```
2. **Grab the next highest-impact issue** — either an unassigned issue **OR** a queued/unstarted issue assigned to another teammate who is currently busy with something else.
3. **How to grab an issue cleanly (takes 10 seconds):**
   - Comment on the issue so there is zero duplicate work:
     ```bash
     gh issue comment <ISSUE_NUMBER> --body "Grabbing this to speed things up — taking over from @<previous_owner>."
     ```
   - Assign yourself and claim it in a fresh worktree/branch:
     ```bash
     gh issue edit <ISSUE_NUMBER> --add-assignee @me
     ./scripts/claim.sh <ISSUE_NUMBER>
     ```
   - If someone is **actively** coding on it right now, ask them first (*"Can I take over or split off a sub-task?"*) before touching their branch.
4. **For AI Agents:** Right after finishing any ticket or PR, **proactively run `gh issue list --state open`** and present the top 2–3 grabbable issues (including queued issues from other teammates) so your human can immediately dispatch the next one.

---

## 3. Team Roster (`@handles`)

| Member | GitHub Handle | Notes |
| --- | --- | --- |
| Sparsh Roy | `@Bartuan3600` | Architect / Captain |
| Maximilian Huang | `@maxihuang123-svg` | Combined concept synthesis (`#5`) |
| Kai Qin | `@nkai7` | Builder |
| Mert Ayvazoglu | `@mert-ayv` | Builder |

---

## 4. Quick Desk Commands

```bash
# See all open issues & who owns what
gh issue list --state open

# Ask a question on an issue & ping teammates
gh issue comment <N> --body "@maxihuang123-svg @mert-ayv Quick question: ..."

# Grab an open issue from the queue (or from a busy teammate)
gh issue comment <N> --body "Finished my ticket — grabbing #<N> to keep things moving!"
gh issue edit <N> --add-assignee @me

# Check all open PRs waiting for review/merge
gh pr list --state open
```

---

## 5. Live Desk Board (Keep Updated)

- **Active Pinned Desk Issue:** See pinned `📌 TEAM DESK` issue in the GitHub Issues tab.
- **Open Questions / Blockers:** Post directly in the relevant issue with `@handle` (or in the pinned Team Desk issue if it affects everyone).
- **Ready to Grab:** Any open issue without an active PR (`gh issue list --state open`).
