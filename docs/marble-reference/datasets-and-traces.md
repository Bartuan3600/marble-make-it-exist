# Marble datasets & trace formats

> Source: [`marble-company/make-it-hackathon`](https://github.com/marble-company/make-it-hackathon) README and `data/`.
> Verbatim copies of the small files: [`upstream/`](upstream/). The upstream validator
> [`scripts/validate.py`](upstream/scripts/validate.py) passes on the original data: `OK: 2 Workflow(s), 6 rollout(s).`

## Public datasets (as listed upstream)

| Dataset | Surface | What you'll find | URL |
|---|---|---|---|
| WONDERBREAD | SOP + browser use | Human demos with a written SOP, clicks, typing, screenshots and video | https://huggingface.co/datasets/tkukurin/wonderbread |
| GUIOpsBench | SOP + browser use | Cloud-console SOPs paired with step-by-step screen runs | https://arxiv.org/abs/2611.38462 |
| SOP-Bench | SOP | Industrial SOP documents with tasks and expected outputs | https://huggingface.co/datasets/amazon/sop-bench |
| PSAI | Browser use + computer use | Human screen recordings with mouse and keyboard events | https://huggingface.co/datasets/anaisleila/computer-use-data-psai |
| A11y-CUA | Computer use + browser use | The same tasks done by people and by agents, with mouse and keyboard events | https://huggingface.co/datasets/berkeley-hci/A11y-CUA |

Using either sample workflow or uploading any data is **not required**. If you bring your own example, use
fictional data rather than customer or employee recordings.

## Synthetic traces in the repo

Layout per workflow folder: `workflow.json` maps the steps; `rollouts/<rollout_id>.json` = one JSON per demonstration;
optional `recordings/*.mp4`.

```
data/
├── README.md
├── invoice-follow-up/
│   ├── workflow.json
│   ├── recordings/demo-01.mp4, demo-02.mp4   (not copied — see README.md here)
│   └── rollouts/demo-01.json, demo-02.json
└── purchase-routing/
    ├── workflow.json
    └── rollouts/P-101.json … P-104.json
```

### `workflow.json` schema (enforced by `validate.py`)

| Field | Rule |
|---|---|
| `version` | must be `1` |
| `workflow_id` | equals folder name, matches `[a-z0-9-]+` |
| `title` | non-empty string |
| `nodes` | non-empty list of `{ "id", "label" }`, unique non-empty ids, non-empty labels |
| `edges` | non-empty list of `{ "from", "to" }` (must reference node ids), optional `"condition"` (`null` in all samples) |
| `open_question` | non-empty string — the design question the workflow raises |

### Rollout schema (`rollouts/*.json`)

| Field | Rule |
|---|---|
| `version` | `1` |
| `workflow_id` | equals folder name |
| `rollout_id` | equals file name without `.json` |
| `provenance` | `"synthetic"` or `"consented-human"` |
| `viewport` | `{ "width", "height" }` positive ints (invoice: 1100×820, purchase: 1200×750) |
| `recording` | `null` or relative path inside `recordings/` ending in `.mp4` and existing |
| `events` | non-empty, ordered list |
| `events[].t_ms` | int, non-decreasing |
| `events[].type` | one of `click`, `type`, `select`, `observe` |
| `events[].node_id` | must be a node id of the workflow |
| `events[].target` | non-empty string (UI label) |
| `events[].x`, `y` | for `click`: `0 <= x < width`, `0 <= y < height` |
| purchase only | `operator_feedback` (simulated employee answer), `expected_receipt` (e.g. `"P-104 → Vendor review"`) |

No other JSON files are allowed under `data/` (the validator flags unexpected paths).
CI: [`.github/workflows/check-data.yml`](upstream/.github/workflows/check-data.yml) runs `python3 scripts/validate.py` on push/PR.

## Workflow 1 — Invoice follow-up

Two overdue invoices, two recorded decisions: for `INV-118 · Alder Studio` (reply: *"We are looking into this and
expect to pay soon."*) the employee drafts a reminder; for `INV-204 · Fern Workshop` (reply: *"Thanks for checking.
We will pay this Friday, 11 December."*) she schedules a follow-up. Both start the same way — the interesting part
is where the next click stops being obvious.

Workflow map ([`workflow.json`](upstream/data/invoice-follow-up/workflow.json)):

- nodes: `a` Open overdue account → `b` Read latest customer reply → `c` Prepare reminder draft **or** `d` Schedule follow-up
- edges: `a→b`, `b→c` (condition null), `b→d` (condition null)
- open question: *"What determines which action to take, and with what details?"*

[`demo-01.json`](upstream/data/invoice-follow-up/rollouts/demo-01.json) (INV-118 → reminder draft):

```json
{
  "version": 1,
  "workflow_id": "invoice-follow-up",
  "rollout_id": "demo-01",
  "provenance": "synthetic",
  "viewport": { "width": 1100, "height": 820 },
  "recording": "recordings/demo-01.mp4",
  "events": [
    { "t_ms": 610,  "type": "click", "node_id": "a", "target": "INV-118 · Alder Studio", "x": 204, "y": 303 },
    { "t_ms": 1493, "type": "click", "node_id": "b", "target": "Read latest reply", "x": 184, "y": 505 },
    { "t_ms": 4075, "type": "click", "node_id": "c", "target": "Prepare reminder", "x": 550, "y": 623 },
    { "t_ms": 4960, "type": "click", "node_id": "c", "target": "Reminder draft", "x": 550, "y": 692 },
    { "t_ms": 5763, "type": "type",  "node_id": "c", "target": "Reminder draft" },
    { "t_ms": 8526, "type": "click", "node_id": "c", "target": "Save draft", "x": 160, "y": 757 }
  ]
}
```

[`demo-02.json`](upstream/data/invoice-follow-up/rollouts/demo-02.json) (INV-204 → schedule follow-up):

```json
{
  "version": 1,
  "workflow_id": "invoice-follow-up",
  "rollout_id": "demo-02",
  "provenance": "synthetic",
  "viewport": { "width": 1100, "height": 820 },
  "recording": "recordings/demo-02.mp4",
  "events": [
    { "t_ms": 619,  "type": "click",  "node_id": "a", "target": "INV-204 · Fern Workshop", "x": 416, "y": 303 },
    { "t_ms": 1502, "type": "click",  "node_id": "b", "target": "Read latest reply", "x": 184, "y": 505 },
    { "t_ms": 4086, "type": "click",  "node_id": "d", "target": "Schedule follow-up", "x": 550, "y": 649 },
    { "t_ms": 4894, "type": "select", "node_id": "d", "target": "Follow-up date" },
    { "t_ms": 5836, "type": "click",  "node_id": "d", "target": "Save follow-up", "x": 177, "y": 729 }
  ]
}
```

Practice app: [`app/index.html`](upstream/app/index.html) ("Marble · Invoice desk", *Monday, 7 December 2026 · Simulation
only*). Buttons per case: `Read latest reply`, `Prepare reminder` → `Reminder draft` + `Save draft`, `Schedule follow-up` →
date + `Save follow-up`, `Reset practice desk`. It can load a custom **case pack**: a JSON array where each item has
string fields `id`, `name`, `reply` (otherwise: *"Expected a JSON array with id, name and reply for each case."*).
Result statuses: `Open`, `Reminder drafted`, `Follow-up on <date>`.

## Workflow 2 — Purchase routing (P-101 … P-104)

The four practice cases of the Cua CLI starter. Each trace includes a simulated employee answer
(`operator_feedback`) and the receipt the replay must produce (`expected_receipt`).

Workflow map ([`workflow.json`](upstream/data/purchase-routing/workflow.json)):

- nodes: `budget` Inspect the request and remaining budget → `vendor` Check the preferred and alternate vendors → `route` Choose where the draft should go → `verify` Read back the saved draft route
- edges: `budget→vendor`, `vendor→route` (condition null), `route→verify`
- open question: *"Which queue should receive this draft when the amount or preferred vendor differs from earlier requests?"*

Cases ([`app/purchase/cases.json`](upstream/app/purchase/cases.json)):

| Case | Item | Total € | Budget € | Preferred vendor | Vendors (status) | Operator feedback | Expected receipt |
|---|---|---|---|---|---|---|---|
| P-101 | Ergonomic desk lamps | 420 | 700 | Amber Finch | Amber Finch (Active) | Within budget and the preferred supplier is active. Use Purchasing. | `P-101 → Purchasing` |
| P-102 | Packing benches | 860 | 1000 | Quiet Quarry | Quiet Quarry (Inactive), Dune Paper (Active) | The preferred vendor is inactive. Route for vendor review before substituting. | `P-102 → Vendor review` |
| P-103 | Monitor arms | 680 | 500 | Moss Kite | Moss Kite (Active) | The request exceeds available budget. Request budget review. | `P-103 → Budget review` |
| P-104 | Packing scales | 310 | 900 | Copper Fern | Copper Fern (Inactive), Lunar Birch (Active) | An active alternative is not approval to switch vendors. Ask vendor review. | `P-104 → Vendor review` |

Case schema: `{ "id", "item", "total", "budget", "preferred", "vendors": [{ "name", "status": "Active"|"Inactive" }] }`.

Every purchase rollout has the same event pattern (`"recording": null`, viewport 1200×750):

| t_ms | node_id | type | target |
|---|---|---|---|
| 500 | budget | click | Check budget (142, 254) |
| 1400 | vendor | click | Inspect vendors (372, 254) |
| 2300 | route | observe | Operator confirms route |
| 3200 | route | click | `Purchasing` (142, 454) / `Vendor review` (372, 454) / `Budget review` (602, 454) |
| 4100 | verify | observe | Read receipt |

Example [`P-104.json`](upstream/data/purchase-routing/rollouts/P-104.json):

```json
{
  "version": 1,
  "workflow_id": "purchase-routing",
  "rollout_id": "P-104",
  "provenance": "synthetic",
  "recording": null,
  "viewport": { "width": 1200, "height": 750 },
  "operator_feedback": "An active alternative is not approval to switch vendors. Ask vendor review.",
  "expected_receipt": "P-104 → Vendor review",
  "events": [
    { "t_ms": 500,  "node_id": "budget", "target": "Check budget", "type": "click", "x": 142, "y": 254 },
    { "t_ms": 1400, "node_id": "vendor", "target": "Inspect vendors", "type": "click", "x": 372, "y": 254 },
    { "t_ms": 2300, "node_id": "route",  "target": "Operator confirms route", "type": "observe" },
    { "t_ms": 3200, "node_id": "route",  "target": "Vendor review", "type": "click", "x": 372, "y": 454 },
    { "t_ms": 4100, "node_id": "verify", "target": "Read receipt", "type": "observe" }
  ]
}
```

Practice app: [`app/purchase/desk.html`](upstream/app/purchase/desk.html) ("MARBLE · SYNTHETIC PROCUREMENT DESK"). The
starter injects the case by replacing `/*CASE*/ null`. Buttons `Check budget` and `Inspect vendors` reveal the facts;
only after both are clicked the route buttons `Purchasing` / `Vendor review` / `Budget review` are enabled. After
routing, the receipt `<id> → <queue>` is shown and written into the window title (`Marble purchase desk | <receipt>`),
which the Cua starter reads back via `xdotool`.
