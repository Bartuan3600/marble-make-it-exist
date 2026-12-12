# Langfuse challenge · Etc.

**Record one minute showing how Langfuse helped us understand or improve Pip.** The [organizer announcement](announcement.md) sets the length. The [original slides, PDF page 6](langfuse-hackathon.pdf#page=6) give two judging criteria, **fit to our problem** and **real improvement** to the app or UX. Cost tracking and failure analysis are examples. Pick the strongest evidence we have.

[Original PDF](langfuse-hackathon.pdf) · [Announcement and setup prompts](announcement.md) · [Reproduce the evidence](verification.md) · [Marble deliverables](../marble-reference/event-and-judging.md#what-we-hand-in)

## Watch a Numbers run in Langfuse

The native Numbers watcher automatically sends decisions to the `etc-native` environment when `LANGFUSE_HOST`, `LANGFUSE_PUBLIC_KEY` and `LANGFUSE_SECRET_KEY` are available together in the app launch environment or the selected repository’s local `.env`. Use the EU or US Langfuse Cloud host. The private app log says whether the sender started.

If the repository uses `MOCK_MODE=true`, quit Etc. and launch the traced build once from the repo root with `open desktop-native/dist/Etc.app --args --trace-numbers`. That option applies to real Numbers decisions for this launch only. Both Python helpers keep their existing local settings. Demo flags, an explicitly mocked launch environment, a mock executor, missing keys or `LANGFUSE_TRACING_ENABLED=false` keep tracing off.

Each offer starts a trace. Decisions include counts and one-based column positions. Corrections, approval, verified writes and later Undo share the offer’s trace. The sender has no cell content, filenames, headers, speech or audio. It sends in the background without saving a backlog. Quitting immediately, a long network outage or a full queue can lose events.

## Trace a fictional table decision

Run `python3 -m backend.telemetry.table_trial` at the repo root with Python 3 and `swiftc` on PATH. The [six checks](../../desktop-native/Tests/DecisionCheck.swift) use Etc.’s Swift engine, fictional records and temporary files. They run offline, even when keys are present.

Start with **A cell changes during read-back**. Three rows were approved. An outside edit changed the second row before Etc. could verify it. Only the first row counted as verified. Undo cleared that row, preserved the edit and left the last row blank. Compare **A correction needs fresh approval** to see a change from three rows to two and the rejection of the old approval.

To send a fresh trial to Langfuse, set `LANGFUSE_HOST`, `LANGFUSE_PUBLIC_KEY`, `LANGFUSE_SECRET_KEY` and `MOCK_MODE=false` for that command, leave `PIP_EXECUTOR` unset, and append `--publish-fictional`. Find the printed session under `etc-fictional`. A full run contains six traces, 33 child steps and 22 numeric scores computed by the trial. Each invocation creates a new run.

For local console diagnostics only, launch with `LANGFUSE_TRACING_ENABLED=false ETC_TRACE_TABLES=1`. The fictional trial never reads console logs from the native app. It checks file operations and typed corrections. It does not test Numbers automation or speech recognition.

## Earlier payment checks

A paid invoice should never prompt another payment follow-up. Pip once offered one because it spotted "Tuesday" in "We paid this on Tuesday, can you check?" A timing score of 1 only says the user was idle long enough. It tells us nothing about whether that offer made sense.

On the same ten synthetic replies that should get no offer, Pip stayed quiet **0/10 before** and **8/10 after** the Recall update. Both versions still offered the right follow-up for an unpaid invoice with a payment date. These are [local regression checks](verification.md#repeat-the-same-eleven-replies). Two paid phrasings still fail. We can use those to test whether a new improvement really helps.

## Who owns what

- [Maxi took end-to-end Langfuse ownership](https://github.com/Bartuan3600/marble-make-it-exist/issues/9#issuecomment-7635945474) for integration, evaluation, dashboard and submission evidence.
- [Kai reported live Recall traces in the shared project](https://github.com/Bartuan3600/marble-make-it-exist/issues/9#issuecomment-7634407145). Keep his Recall spans and scores. Coordinate wording fixes with Kai and executor changes with [#43](https://github.com/Bartuan3600/marble-make-it-exist/issues/43). Only the executor can report a [finished action](https://github.com/Bartuan3600/marble-make-it-exist/issues/43#issuecomment-7636590043).

## Before recording

Local checks are documented at [424b45d](https://github.com/Bartuan3600/marble-make-it-exist/commit/424b45d52cbc5e4394f7d7c67290d74656a9e67b). Check off the remaining items only when someone has verified them.

- [ ] Confirm access to Kai's existing project and its host privately. [Sign in](https://cloud.langfuse.com/auth/sign-in), accept the invite and create personal project keys. Keep `LANGFUSE_PUBLIC_KEY`, `LANGFUSE_SECRET_KEY` and `LANGFUSE_HOST` in the ignored local `.env`. Never share credentials, account details or invitation URLs.
- [ ] Fix and test the [mock export gap](verification.md#keep-the-offline-run-offline) in a separate telemetry issue. Keep both Langfuse keys out of the offline test process.
- [ ] Verify a new synthetic trace in the shared project, including child spans and scores. Use the [integrated desk](../../app/README.md) with Chrome replay for real browser actions. The [judge site](../../demo-site/README.md) uses a local mock without telemetry.
- [ ] Test an [online code evaluator](https://langfuse.com/docs/evaluation/get-started/online) on a known failure and a passing control. For synthetic `notice_recall` observations, map the fixture ID to an independent expected decision. For paid and copy cases require silence, no action and no ghost fields. For the promise control require the correct date. Exclude unknown IDs. Verify the rule scores a **new** observation.
- [ ] Save the failing and corrected examples with their revision, mode, scenario date and sample counts. Review the [dashboard measures](verification.md#dashboard-measures) in Langfuse. Hide accounts, keys, unrelated traces and private URLs from the recording.
- [ ] Record and review the minute. Confirm the submission destination, required links and viewer access with the submitter. The announcement asks for a recording. The shared project link alone does not demonstrate improvement.

### Setup references

The organizer recommends the [Langfuse Agent Skill](https://github.com/langfuse/skills) and [Docs MCP](https://langfuse.com/docs/docs-mcp). Docs MCP provides public documentation. To inspect actual traces, use the signed-in project UI or the separate [project MCP server](https://langfuse.com/docs/api-and-data-platform/features/mcp-server). Limit access to the operations needed. Installing a skill or connecting Docs MCP does not verify ingestion.

## Suggested 60-second take

| Time | Show | Explain |
|---|---|---|
| 0–10 s | A synthetic customer reply and the unwanted offer | A weekday in a paid reply triggered another follow-up. |
| 10–25 s | The matching Langfuse observation, input, proposal and score | The idle check passed. Our new check catches the wrong action. |
| 25–45 s | The same cases on both revisions | Show actual counts, the code change and one remaining miss if there is one. Label local comparisons and replay modes. |
| 45–60 s | A corrected trace beside the unpaid control | Show that Pip stays quiet after payment and still helps when payment is promised. |

Use the sequence only after the traces exist. If a fix predates Langfuse inspection, describe it as a replay of a known failure. The [team's proposed Saturday recording target](https://github.com/Bartuan3600/marble-make-it-exist/issues/9#issuecomment-7635945474) is 16:00 Berlin time. Feature freeze is around 20:30 and the [main event deadline](../marble-reference/event-and-judging.md#key-facts) is 23:59 CET on 12 December. The supplied Langfuse announcement gives no separate cutoff.
