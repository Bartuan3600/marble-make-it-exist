# Master Plan — Pip: Task Autocomplete for Knowledge Work

> **Track:** Marble Cognition (CSEE × OpenAI Hackathon 2026)  
> **Concept Spec:** [`docs/combined-concept.md`](docs/combined-concept.md)  
> **Feature Freeze:** Sat 12 Dec, ~20:30 CET · **Hard Submission:** Sat 12 Dec, 23:59 CET.

---

## 1. Architecture Overview

Pip runs a 4-stage loop (**Notice → Recall → Ask → Finish**) with a **floating desktop mascot** as the primary UI, a **browser-only overlay mode** (muted ghost text in real form fields) for browser-only tasks, and **real screenshot-based CUA** as the primary execution engine (with `MOCK_MODE=true` offline replay and an optional browser adapter).

```text
┌───────────────────────────┐      ┌──────────────────────────────────┐
│ desktop/ (Sparsh)         │      │ browser/ (Mert)                  │
│ Floating Pip mascot +     │      │ Browser-only Notice detector     │
│ bottom pill, watch toggle,│      │ (600ms idle, typing/wave-off) +  │
│ 3-part card, Confirm/Undo │      │ muted ghost-text field overlay   │
└─────────────┬─────────────┘      └────────────────┬─────────────────┘
              │             HTTP / JSON             │
              └──────────────────┬──────────────────┘
                                 ▼
┌─────────────────────────────────────────────────────────────────────┐
│ backend/api/server.py + app/  (Maxi — CUA + Integration)            │
│  POST /api/v1/notice   POST /api/v1/execute   POST /api/v1/undo     │
│  POST /api/v1/confirm-send                    GET  /api/v1/playbooks│
├──────────────────────────────┬──────────────────────────────────────┤
│ backend/store/ + recall/     │ backend/executor/                    │
│ (Kai — Backend Brain)        │ (Maxi — CUA + Integration)           │
│ Playbooks seeded from Marble │ Executor contract:                   │
│ traces, structured proposals │  - cua (primary real computer use)   │
│ + reply quote evidence       │  - browser (fast browser-only mode)  │
│                              │  - mock (offline replay default)     │
│ backend/telemetry/           │ Confirm & Send gate + Undo snapshots │
│ Langfuse spans + evals       │                                      │
└──────────────────────────────┴──────────────────────────────────────┘
```

---

## 2. Repository Layout & Ownership

| Issue | Owner | Path | Responsibility |
|---|---|---|---|
| **1. Frontend** | Sparsh (`p1`, `@Bartuan3600`) | `browser/**` | Browser-only Notice detector (`>= 600 ms` idle, `user_typing == false`, wave-off suppression) and muted ghost-text overlay in Invoice Desk fields. |
| **2. Mascot** | Sparsh (`p1`, `@Bartuan3600`) | `desktop/**` | Floating Pip mascot & bottom-edge pill UI (`docs/kai-ui/README.md`), watch toggle (starts OFF), 3-part details panel, `⌥`/Esc shortcuts, Confirm & Send / Undo states. |
| **3. Backend Brain** | Kai (`p3`, `@nkai7`) | `backend/store/**`, `backend/recall/**`, `backend/telemetry/**` | Playbook SQLite/JSON store seeded from Marble traces, structured Recall engine, Langfuse tracing & evals. |
| **4. CUA & Integration** | Maximilian (`p2`, `@maxihuang123-svg`) | `backend/executor/**`, `backend/api/**`, `app/**`, `README.md` | Real CUA executor (`INV-204`, `INV-118` Confirm & Send, `P-104` mid-run ask, Undo), HTTP API, and one-command launcher. Reviews incoming PRs, tests them together and merges them into `main`. |
| **Contracts** | Contract owners (`p1`, `p3`, `p2` in `harness/team.json`) | `contracts/**` | Shared JSON schemas & OpenAPI spec (protected path). |

---

## 3. Milestones

1. **M0 — Base Structure & Contracts (Fri night):** Contracts, runnable `MOCK_MODE=true` skeleton, and `issues.json` merged to `main`.
2. **M1 — Vertical Slices Green (Sat morning):** All 4 slices (`S1`–`S4`) pass unit tests against `contracts/openapi.yaml`.
3. **M2 — Full Live Loop (Sat afternoon):** Notice → Recall → Ask (pill + ghost text) → CUA Finish (`INV-204`, `INV-118` Confirm & Send, `P-104` mid-run ask) + Undo + Langfuse traces verified live.
4. **M3 — Feature Freeze (Sat ~20:30 CET):** Freeze features; run demo rehearsals, record demo video, finalize pitch deck & README before 23:59 CET.

---

## 4. Demo Safety Rules

- `MOCK_MODE=true` is the default everywhere so any teammate can start and test locally with zero API keys or Docker.
- Every external call (OpenAI, Cua, Langfuse) must degrade cleanly to a labelled mock/no-op fallback.
- Real dates, counts, and receipts come from deterministic code; the model only proposes/explains.
