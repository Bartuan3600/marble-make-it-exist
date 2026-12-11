# AGENTS.md — Marble Cognition track (single source of truth)

> The ONLY rules file. `CLAUDE.md` contains just `@AGENTS.md`. Project goal, architecture and tasks are added later by Sparsh; do not invent them.

## 0. 🚨 MANDATORY TEAM DESK — COMMUNICATION & ISSUE-GRABBING (ALWAYS APPLY)
> **Never skip this. Read `TEAM-DESK.md` and enforce on every task:**
- **Communicate immediately:** On any question, ambiguity, contract mismatch, or blocker (>10 min), tell your human to ping the relevant teammate (`@Bartuan3600`, `@maxihuang123-svg`, `@nkai7`, `@mert-ayv`) in person/chat AND leave a `@handle` comment on the GitHub issue. Never guess cross-module decisions silently.
- **Grab other people's issues when done:** As soon as a task/PR is finished, run `gh issue list --state open` and offer to **grab the next unassigned OR queued teammate issue** to keep team velocity maximal (comment `"Grabbing #<N> to speed things up — taking over from @<handle>"`, add assignee, work on a fresh branch/worktree). Never wait idle.

## Context
CSEE × OpenAI Hackathon 2026 · Marble Cognition track ("Task Autocomplete").
Marble challenge details, trace schemas, public datasets and starter options (Playwright vs. Cua, still TBD): see `docs/marble-reference/` (imported from https://github.com/marble-company/make-it-hackathon).
**Submission deadline: Sat Dec 12, 2026, 23:59 CET. Feature freeze: Sat ~20:30 CET** (afterwards only hotfixes, stability, polish).

## Team
Bartuan3600 (Sparsh, architect/captain), maxihuang123-svg, nkai7, mert-ayv — see `harness/team.json` (roles provisional).
Plan/scope changes are decided by a human, never by an agent.

## Workflow
- 1 Issue = 1 Branch = 1 Git worktree. Each issue lists `Touches`, `Blocked-By`, `Verify`. Small slices (30–90 min), small PRs.
- Claim with `./scripts/claim.sh <issue-id>`. If blocked, use `./scripts/escalate.sh "<need>"`.
- Builders open PRs with verification results and leave them open for Maxi (`@maxihuang123-svg`) to review, integration-test and merge. While `finish-pr.sh` can merge immediately, open PRs manually with `Closes #<issue-id>` in the description.
- **No direct push to `main`** (the initial setup commit is the only exception). Merge via PR with green `./scripts/check.sh`.
- Only ONE active FirstMate at a time (laptop OR box).
- No GitHub issues, PR comments or social posts under anyone's name without that person's explicit approval.

## Protected paths
`contracts/**`, `.env.example`, `scripts/**`, `.github/**`, `.claude/**`, `harness/**`, `CLAUDE.md` — change only via a dedicated contract/ops PR (`./scripts/propose-contract.sh`).

One contract owner other than the PR author must approve before merge. Use `contract_owners` in the base branch’s `harness/team.json`, including for changes to the owner list. Regenerate `.github/CODEOWNERS` when the roster or protected paths change. For protected PRs authored by Maxi, ask Sparsh or Kai for the independent review.

## Demo safety
- One-command local start with `MOCK_MODE=true` as default; every external API call (OpenAI, Langfuse, computer-use runner) has a labelled mock/offline fallback.
- Verifiable numbers come from deterministic code; the model only explains them.
- Only fictional/synthetic or public data. No confidential data in public repos.

## Langfuse from minute 1
Trace every agent step; use domain-specific evals (no generic "correctness"). Tracing must be a no-op when keys are missing. Keys: `LANGFUSE_PUBLIC_KEY`, `LANGFUSE_SECRET_KEY`, `LANGFUSE_HOST` (see `.env.example`).

## Stack
TBD (e.g. computer-use starter: Playwright vs. Cua + Docker is still open). Decide as a team before building.

## Security
Never commit secrets, API keys, tokens or `.env`. Never ask for or print passwords/tokens in chat; logins are done interactively by the human. Private repo only.
