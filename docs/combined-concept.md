# Combined Concept — Pip: Task Autocomplete for Knowledge Work

> Synthesized for Issue #5 by `@maxihuang123-svg` from all four team proposals in [`docs/ideas.md`](ideas.md) and [`docs/kai-ui/README.md`](kai-ui/README.md).
> **Target:** Feature Freeze Sat 12 Dec, ~20:30 CET · **Hard Submission:** Sat 12 Dec, 23:59 CET.

---

## 1. Evaluation of All Four Team Ideas

| Idea | Timing | Trust | Depth | Fit | Feasibility (by Sat 20:30) | What we keep |
|---|---|---|---|---|---|---|
| **Idea 1 — Sparsh** (`@Bartuan3600`) | Strong: deterministic UI trigger + `600 ms` idle + confidence/wave-off suppression | Strong: preview diff, draft-first safety, instant `Undo`, Langfuse evals | Medium: fast DOM + Playwright (no vision CUA) | High: in-tab pill, zero chatbox | **High** (1–3 s runs, runs on any laptop incl. no-WSL Windows) | Playbook SQLite/JSON store, `600 ms` quiet trigger, `Undo` snapshot, `MOCK_MODE=true`, Langfuse tracing from minute 1 |
| **Idea 2 — Maximilian** (`@maxihuang123-svg`) | Strong: explicit watch switch (starts OFF) + status chip + dismiss per case | Strong: quotes exact reply evidence, visible steps, pauses if user switches cases | High: CUA execution + versioned playbooks from traces | High: floating desktop pet (**Pip**) over active work | **Medium-High** (Electron prototype exists; CUA latency needs UX care) | Explicit watch switch (starts OFF), desktop floating companion (**Pip**), versioned trace-backed recall, visible in-tab execution + receipt verification |
| **Idea 3 — Kai** (`@nkai7`) | Strong: invisible while watching; tiny bottom-edge mascot peeks up with max ~6 words | Strongest: 3-line details panel (What / Why / Source), `⌥`-prefixed safe shortcuts, mid-run ask on `P-104` | High: screenshot CUA across workflows | Strongest visual identity (Wispr Flow style) | **Medium** (Mac app + background-tab CUA + Teach mode is too big for MVP) | Bottom-edge mascot + slim dark pill (`Follow up INV-204? ⌥↑`), 3-part details card, `⌥`/Esc wave-off, `P-104` mid-run ask |
| **Idea 4 — Mert** (`@mert-ayv`) | Strong: natural decision point + fades harmlessly if ignored | Strong: faded **ghost text** in real fields + *"Why this?"* reply quote + external send gate | Medium-High: fast ghost preview + visible cursor + batch ROI story | Strongest in-form feel ("Cursor Tab for back-office") | **Medium** (ghost text + single-case is fast; batch 10-case review is Stretch) | Muted **ghost-text preview** in real browser fields when opened, reply quote evidence, visible step progress + receipt + `Undo` |

---

## 2. Combined Product & Architecture

### Core Experience
**Pip** is a quiet desktop companion that watches only when you turn it on, notices when you hit a known decision point, recalls what past runs did, lets you inspect or steer in place, and finishes the work visibly with **real Computer Use (CUA)**.

### Key Architectural Decisions (Locked)
1. **Surface — Desktop Companion Main + Browser-Only Mode:**
   - **Main UX (Desktop):** Floating bottom-edge mascot + slim dark pill (**Pip**, Kai's Wispr-Flow-style bar) that works across desktop apps and browsers. Starts with watching **OFF** (explicit toggle).
   - **Browser-Only Mode:** When a task happens purely inside a browser tab (e.g. Marble Invoice Desk), Pip uses a lightweight in-tab browser overlay/bridge so it can render **muted ghost text directly inside the real form fields** without leaving the tab.
2. **Execution Engine — Real CUA First (with Clean Fallback):**
   - **Primary:** Real screenshot-based **Computer Use Agent** (OpenAI Agents SDK + Cua) to hit Marble's **Depth** criterion (*"Is it real computer use?"*) across both desktop and browser apps.
   - **Portability & Safety:**
     - Behind a single `Executor` contract, we support:
       1. `cua` (primary real screenshot computer use),
       2. `browser` (optional fast browser/Playwright adapter for browser-only tasks and machines without Docker/WSL — e.g. Sparsh's Windows laptop),
       3. `mock` (`MOCK_MODE=true` default offline replay per `AGENTS.md`).
     - **Latency note:** Real CUA runs take ~15–40 s. To keep the UX snappy, **Notice + Recall + Preview** runs in ~1–2 s (lightweight snapshot + structured model call), and CUA shows live step progress while executing.
3. **Target Workflows (MVP):**
   - **Workflow A — Invoice Desk (`app/index.html`):**
     - Clear payment date (`INV-204` *Fern Workshop*: *"We will pay this Friday"*) → schedule follow-up for the **next workday**.
     - Vague reply (`INV-118` *Alder Studio*: *"expect to pay soon"*) → write polite reminder draft → **Confirm & Send** gate at the bottom.
     - Quiet / wave-off proof → stays silent while typing, and stops asking for a case after `Esc` / wave-off.
   - **Workflow B — Purchase Routing (`app/purchase/desk.html`, `P-104`):**
     - Preferred vendor inactive (`Copper Fern`), alternate active (`Lunar Birch`) → stops **mid-run** and asks `Vendor review for P-104?` instead of silently switching vendors.

---

## 3. End-to-End Flow (`Notice → Recall → Ask → Finish`)

| Stage | Behavior |
|---|---|
| **Notice** | Watching starts **OFF**. When turned **ON**, Pip triggers only at a natural decision point: overdue invoice open + latest reply read + `>= 600 ms` idle (`user_typing == false`), or purchase desk budget/vendor facts revealed. **Strictly silent** while typing, browsing fast, on unknown screens, or after the user waves off that case for the session. |
| **Recall** | Local SQLite/JSON playbook store seeded from Marble's `workflow.json` + `rollouts/` (WONDERBREAD-style record: goal, plain-language rule, example traces, expected receipt). Compares the current reply/facts against the 2 saved examples. Returns one structured proposal + the exact quoted line from the reply. User edits apply to **that single case only** in MVP (saved rule stays unchanged). |
| **Ask** | **Two-step reveal:**<br>1. **Quiet nudge:** Mascot peeks up from the bottom edge with a slim dark pill (`Follow up INV-204? ⌥↑`).<br>2. **Inspect & steer:** Opening the pill shows muted **ghost text** in the real form fields (browser mode) and a compact 3-part card (**What** with real values · **Why** quoting the reply · **Source** *"From 2 past runs"*). User can **Approve**, **Edit** inline, or **Wave off (`Esc` / `⌥←`)**.<br>**Email Send Gate:** Pip drafts the email first, then shows a **Confirm & Send** action at the bottom; it only sends if the user explicitly confirms.<br>**Mid-run Ask:** On an exception (`P-104`), Pip pauses and asks in the same pill before clicking a queue. |
| **Finish** | Runs **visibly in your open tab/window** via CUA so you watch every step. Pauses if you switch cases mid-run. Verifies the saved receipt on screen, then shows **"Done"** + an **Undo** button (for reversible form changes). Logs full `Notice → Recall → Ask → Finish` spans and custom evals (`timing_precision`, `waveoff_respected`, `preview_latency_ms`, `receipt_verified`) to **Langfuse** (no-op when keys are missing). |

---

## 4. MVP vs. Stretch Scope (Feature Freeze: Sat ~20:30 CET)

| Area | MVP (Must Ship by Sat 20:30) | Stretch (Only After MVP Is Rock-Solid) |
|---|---|---|
| **Workflows** | Invoice Desk (`INV-204` follow-up, `INV-118` draft + Confirm & Send, 1 quiet/dismiss moment) + Purchase Routing (`P-104` mid-run ask) | Batch mode (*"8 more like this → review list"*) over custom case packs |
| **UI Surface** | Desktop floating mascot + slim pill (**Pip**) + browser-only overlay mode with ghost text in real fields + Confirm & Send bar + Undo receipt | Full Routines/History/Settings desktop dashboard (Kai's Mac app) with per-routine trust switches (*"Auto-run under €500"*) |
| **Recall / Learning** | SQLite/JSON store seeded from Marble's traces; quotes reply line; one-time edits per case | **"Remember as rule"** versioning + **"Teach a task"** live demonstration recording |
| **Execution** | Real CUA executor + `MOCK_MODE=true` replay + optional browser-only fast adapter; visible in active tab | Background-tab execution while user types elsewhere |
| **Observability** | Langfuse spans for `Notice → Recall → Ask → Finish` + domain evals (no-op without keys) | Eval dashboard comparison across CUA vs. browser runs |

---

## 5. Demo Walkthrough (Hitting All 4 Judging Criteria)

1. **Timing (Silent Proof):** User types in a doc/email or types directly in the desk → Pip stays completely invisible/quiet.
2. **Fit + Trust + Steering (`INV-204`):** Open overdue `INV-204`, click *Read latest reply* (*"We will pay this Friday"*), pause ~0.6 s → Pip peeks up (`Follow up INV-204? ⌥↑`) → open to see muted ghost date (`Mon 14 Dec`) + quoted reply line → user edits date or approves → CUA fills and saves visibly → receipt shows **"Done"** + **Undo** (demo live Undo or wave-off on another case).
3. **Trust Gate (`INV-118`):** Read vague reply (*"expect to pay soon"*) → Pip drafts a polite reminder → stops and shows **Confirm & Send** at the bottom → user confirms → Pip sends/completes.
4. **Depth + Mid-Run Ask (`P-104`):** CUA inspects budget + vendors on the Purchase Desk, spots inactive preferred vendor (`Copper Fern`), pauses mid-run, and asks `Vendor review for P-104?` → user confirms → CUA routes and verifies `P-104 → Vendor review` (+ quick glance at the Langfuse trace).

---

## 6. Proposed Team Task Split (Draft for Phase 0 `MASTER_PLAN.md` & `issues.json`)

> **Note per `AGENTS.md`:** `@Bartuan3600` (Sparsh, Architect) reviews, finalizes `contracts/` + `MASTER_PLAN.md` + `issues.json`, and bootstraps the GitHub issues. The slices below have non-overlapping `Touches` so all 4 teammates can build in parallel right after Phase 0 merges.

| Owner | Slice / Issue | Scope & Deliverable | Proposed `Touches` | Depends On |
|---|---|---|---|---|
| **Sparsh** (`@Bartuan3600`) | **P0: Contracts & Skeleton** | Lock shared API/event schemas (`NoticeEvent`, `Proposal`, `ExecutionPlan`, `Receipt`), `.env.example`, `MASTER_PLAN.md`, `issues.json`, `scripts/check.sh`. | `contracts/**`, `MASTER_PLAN.md`, `issues.json`, `.env.example` | `#5` |
| **Sparsh** (`@Bartuan3600`) | **S1: Playbook Store + Recall Engine + Langfuse** | Local SQLite/JSON store seeded from Marble `workflow.json` + `rollouts/`; structured LLM proposal endpoint (with `MOCK_MODE=true` fallback); Langfuse tracing + domain evals. | `backend/recall/**`, `backend/store/**`, `backend/telemetry/**` | P0 |
| **Maximilian** (`@maxihuang123-svg`) | **S2: CUA Executor + Confirm/Undo Runner** | Real screenshot CUA runner (OpenAI Agents SDK + Cua) for Invoice Desk + `P-104` mid-run ask, email Confirm & Send step, receipt verification, Undo snapshot, and `MOCK_MODE=true` replay. | `backend/executor/**`, `backend/api/**` | P0 |
| **Kai** (`@nkai7`) | **S3: Pip Desktop Mascot & Pill UI** | Floating bottom-edge mascot + slim dark pill (`docs/kai-ui/README.md` spec), explicit watch switch (starts OFF), 3-part details panel, `⌥`/Esc shortcuts, mid-run ask & Confirm & Send bottom prompt, Done + Undo state. | `desktop/**` | P0 |
| **Mert** (`@mert-ayv`) | **S4: Browser Notice Detector & Ghost-Text Overlay** | Browser-only mode / extension script for Invoice Desk: detects reply read + `600 ms` idle + `user_typing == false` + per-case wave-off suppression; renders muted ghost text in real form fields + inline edit sync. | `browser/**` | P0 |
| **All / Integration** (`@Bartuan3600` + team) | **S5: End-to-End Wiring, Reset Script & Demo Harness** | Wire Notice → Recall → Ask → CUA Finish end-to-end, one-command startup (`MOCK_MODE=true` default), live CUA rehearsal, demo video & pitch deck prep. | `app/**`, `scripts/reset-demo.sh`, `README.md` | S1, S2, S3, S4 |

### Open Coordination Check for `@Bartuan3600` (Before Phase 0)
- `docs/marble-reference/starters.md` notes Sparsh's Windows laptop has no admin/WSL for Docker CUA. Keeping `Executor` behind a clean contract (`cua` | `browser` | `mock`) ensures Sparsh can run `MOCK_MODE=true` and browser mode locally while Maxi/Kai/Mert test full CUA runs.
