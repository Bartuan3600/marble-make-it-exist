# Pip evaluation evidence

[Back to the recording checklist](README.md) · [Recall](../../backend/recall/engine.py) · [Evaluator](../../backend/telemetry/eval_run.py) · [Exporter](../../backend/telemetry/langfuse_client.py) · [Executor](../../backend/executor/runner.py)

## Keep the offline run offline

Use Python 3.10+ from the repository root. The following command clears inherited variables **only in the child process**. It runs the built-in evaluation with no keys, model calls or remote exports. On Windows, `py -3` also works in place of `python`.

```sh
python -c "import os,runpy; os.environ.clear(); os.environ['MOCK_MODE']='true'; runpy.run_module('backend.telemetry.eval_run',run_name='__main__')"
```

**Export gap at the tested revision.** With either key missing, the client queued nothing. The [API](../../backend/api/server.py) also disabled export in mock mode with both values present. The standalone evaluator created its own client. With two dummy values and `MOCK_MODE=true`, a test intercepted **36 spans and 109 scores** before queueing. A browser run forced to fall back to mock also attempted to queue replay events. All sends were blocked in the test.

The proposed fix is to enforce mock mode in the shared client, cover standalone evaluation and test the executor's fallback explicitly. Preserve local inspection, keep mock steps out of remote results and verify that an enabled non-mock run still sends. Use a stub transport in regression tests.

## Repeat the same eleven replies

Compare [0b464c4](https://github.com/Bartuan3600/marble-make-it-exist/commit/0b464c4102b4953d55f623bd030fb7a2d0a69327) and [424b45d](https://github.com/Bartuan3600/marble-make-it-exist/commit/424b45d52cbc5e4394f7d7c67290d74656a9e67b) with the same scenario date, idle time and independent session per case. The first two inputs come from the [Pip fixtures](../../spikes/pip/agent/cases.json). The next eight are additional synthetic probes. The last is a positive control.

| What we count | Before | After |
|---|---:|---:|
| Paid replies left alone | 0/5 | 3/5 |
| Copy requests left alone | 0/5 | 5/5 |
| Unpaid promise with a correct follow-up date | 1/1 | 1/1 |

These results apply only to this small regression set. The [Recall update](https://github.com/Bartuan3600/marble-make-it-exist/pull/49) also expanded the built-in suite. Comparing the old and new suite totals alone would change the denominator. At `424b45d` the built-in suite passed 36/36, including 18/18 expected silences. Its printed “silence precision” counts passes among expected-silent cases.

Run this Python block from the repository root of either revision. At `424b45d` expect **MISS** for INV-9805 and INV-9807. Both offered a follow-up despite completed payment. Nothing is executed or sent.

```python
import os
for name in ("LANGFUSE_PUBLIC_KEY", "LANGFUSE_SECRET_KEY", "OPENAI_API_KEY",
             "OPENAI_BASE_URL", "PIP_DIARY_PATH", "PIP_LEARNED_PATH"):
    os.environ.pop(name, None)
os.environ.update(MOCK_MODE="true", PIP_DB_PATH=":memory:")

from datetime import date
from backend.recall.engine import RecallEngine
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient

cases = [
    ("342", "We paid this on Tuesday, can you check?"),
    ("322", "Can you resend the invoice? We can't find it."),
    ("9805", "Our payment cleared on Tuesday. Please check the ledger."),
    ("9806", "We already paid by bank transfer last Wednesday."),
    ("9807", "The funds reached your account on Friday. The invoice is settled."),
    ("9808", "Payment was made in full on 4 December."),
    ("9809", "Please email me a duplicate invoice."),
    ("9810", "I lost the PDF. Could you send the invoice again?"),
    ("9811", "Could you reissue the invoice as a PDF before Friday?"),
    ("9812", "Please resend your invoice to accounts payable."),
    ("9813", "We have not paid yet, we will pay on 18 December."),
]
client = TelemetryClient()
assert not client.enabled
engine = RecallEngine(PlaybookStore(), client)
for number, reply in cases:
    event = dict(session_id="test-" + number, case_id="INV-" + number,
                 case_title="Example Co", surface="browser",
                 workflow_hint="invoice-follow-up", visible_text=reply,
                 reply_visible=True, idle_ms=900, user_typing=False)
    p = engine.evaluate_notice(event, today=date(2026, 12, 7))
    quiet = (p["decision"] == "stay_silent" and p["action_type"] == "none"
             and not p["ghost_fields"] and not p["pill_text"])
    dates = [g["value"] for g in p["ghost_fields"] if g["field_id"] == "followup-date"]
    control = p["action_type"] == "schedule_followup" and dates == ["2026-12-21"]
    ok = control if number == "9813" else quiet
    print(event["case_id"], "PASS" if ok else "MISS", p["decision"], p["action_type"], dates)
```

## Check a real trace

Once export and project access are approved, use only synthetic data. The [launcher](../../app/start_local.py) reads local environment files. Set `PIP_TODAY=2026-12-07` in the shell for the scenario date. Use `uv run app/start_local.py --browser` with Chrome installed. This mode enables the browser executor and disables OpenAI for the launch. The automated [demo check](../../app/check_demo.py) removes Langfuse keys, so it cannot produce shared-project evidence.

1. Check `/api/v1/health` on the printed local address. Expect `mock_mode=false`, `langfuse_enabled=true` and the browser executor. These flags show configuration only.
2. Read INV-204, change the follow-up to 15 December, save and Undo. Verify the desk restores Open and clears the date. Discard any run labelled offline replay from the live evidence.
3. In the shared project, find the new `notice_recall` observation by session, timestamp and case. Verify that its `executor_step`, `finish_execute` and `undo_execute` observations and scores share the same trace. The exporter hashes the local trace ID with SHA-256 and uses the first 32 hex characters for Langfuse.
4. For the paid failures, send the same synthetic event fields from the probe to the local `POST /api/v1/notice` endpoint with a fresh session per case. These cases are outside the two-invoice UI. Inspect the proposal without calling execute. Label any historical replay and keep the live evidence separate from the offline results.
5. Keep the revision, scenario date, actual mode, fixture IDs, expected and observed decisions, and private trace references together for the recording. Avoid personal window text, drafts and screenshots. Recall excludes `screenshot_b64` from the span input but retains other visible text.

### What was verified locally on 11 December

At `424b45d`, the integrated desk passed in mock and headless Chrome replay. Each mode produced six distinct local traces, including one dismissed offer. Five executions kept the originating trace ID. Chrome verified five on-screen saves or routes. Mock emitted zero receipt scores.

| Flow | Evidence and limits |
|---|---|
| INV-204 | Edited date saved, then `undo_execute` restored the original state. |
| INV-118 twice | The draft was verified before the choice. Keep left it unsent. Confirm added one item to a simulated outbox. Both choices logged `confirm_send` with status `done`. |
| P-104 and P-105 | Each run paused at `ask`, then finished on the same run and trace. The desk showed Vendor review and Budget review respectively. |
| Dismissal | The notice remained without a cancellation outcome span. Client-side suppression can also prevent a notice entirely. |

The executor replaced the proposal ID even though the trace stayed linked. Coordinate ID preservation and outcome hooks through [#43](https://github.com/Bartuan3600/marble-make-it-exist/issues/43). Track explicit keep, simulated send, cancellation, failure and Undo separately.

## Dashboard measures

| Question | Measure | Limitation |
|---|---|---|
| Did Pip avoid bad nudges? | Passed expected-silent fixtures / all labelled fixtures requiring silence, split by paid and copy. Keep the promise control visible. | `decision_correct` is assigned by the offline suite. `timing_precision` checks typing and idle time. Filter `waveoff_respected` to the current case because any nonempty wave-off list triggers a score. |
| Did Pip finish the approved action? | Count one terminal execution per run. Divide verified saves or routes by eligible non-mock finishes, including failures. Show abandoned attempts separately. | `receipt_verified` scores the non-mock finish status. A draft can pass before confirmation. Pauses and Undo are separate events. |
| How long did it take? | Report the median and sample count per actual mode. Use the final cumulative `elapsed_ms` once per run. Keep human wait time separate. | `preview_latency_ms` measures Recall computation. Execution time is in the receipt and still needs exporting. Child spans are step markers. |
