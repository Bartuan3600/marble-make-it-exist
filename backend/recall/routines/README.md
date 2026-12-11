# Routine cards

One JSON file per routine: `<id>.json`. The file name must equal `id`. The engine
(`backend/recall/engine.py`) has no routine-specific code; it only reads these cards.
These cards are the canonical source for Pip's reply types. They replace the regexes
in `spikes/pip/agent/copilot.py` (PAID_RE, REQUEST_RE, the 5 reply types, ALWAYS_ASK);
change the cards, not the spike.

## Format (schema_version 1)

- `id`, `version`, `title`, `question` (the one question the model answers).
- `status`: `active` | `draft` | `off`. Only active cards run. An active card needs
  `confirmed_by_user: true`, so a generated card stays `draft` until a person checks it.
- `trust`: `ask_first` | `auto_when_sure` (recorded only: Pip never runs anything without a click).
- `learned_from`: real rollout ids only (e.g. `demo-01`, `P-104`).
- `ask_model`: `false` when numbers decide (purchase); the model is never asked then.
- `where`: `surfaces`, `workflow_hint`, `case_id_pattern`, `signals` (app / window / url /
  text phrases), `min_score`. With `workflow_hint: unknown` on desktop, the card with the most
  signals found in the window text wins (case id pattern = 2 points, each phrase = 1).
- `workflow`: Marble's `nodes` + `edges`. Every `condition` names the option id(s) that take
  that edge. `read_pause_after_node` lets the engine report the pause seen in the traces.
- `facts`: what code reads from the screen. Types: `date` (dates.py), `money`, `text`, `name`,
  `status_list`, `status_of`, `other_has_status`. `find` holds patterns with one ( ) group.
  `case_record_field` fills a missing fact from `case_records.file`.
- `options`: ordered, each with `id`, `label` (short, shown as an alternative), `when` (plain
  text, shown to the model and in the Marble export; it never decides on its own),
  `precedence` (higher wins when two options match; a tie means "conflict" and Pip stays quiet),
  `cues`, `action`, `why`, and for actions that do something `pill`, `what`, `ask`.
  - `cues.any`: phrases that clearly mean this option. `cues.unclear_if`: phrases that make
    the rule unsure (offline Pip then stays quiet). `cues.never_if`: phrases that rule the
    option out, even when the model picks it ("not paid yet" is never "already paid").
    `cues.facts`: conditions like `{"fact": "amount", "above": "budget"}` or
    `{"fact": "payment_date", "is": "present"}`. Phrases match whole words in any case;
    `re:` starts a regular expression.
  - `action.type`: `schedule_followup` (`date.next_workday_after: <date fact>`),
    `draft_reminder` (`template`, must contain `{case_id}`, always waits for Confirm & Send),
    `route_purchase` (`queue`), `none` (`silent_reason`).
  - Flags: `safe_when_unsure` (may be offered as a question when Pip is unsure),
    `always_ask` (never offered as sure), `operator_must_confirm` (decision `ask_mid_run`),
    `quote_must_have_cue` (the quoted sentence must contain a cue, even for the model).
  - `learned_from` (rollout ids) or `origin` (who added it). Options without a trace never
    claim past runs.
  - The last option is the catch-all (`catch_all: true`, action `none`).
- `limits`: `screen_flag` (`reply_visible` / `facts_visible`), `text_required`,
  `hidden_reason`, `required_facts`, `missing_facts_reason`, `confirm_before_sending`.
- `thresholds`: `offer`, `ask` (used only with a live model probability).

Templates may use `{case_id}`, `{case_title}`, `{label}`, `{queue}`, `{followup_date}`,
`{followup_date_label}`, `{past_feedback}` (operator feedback of the option's rollout) and
any fact name (`{payment_date_label}` for dates). Code adds the `?` and the key hint.

## How Pip decides

1. Gate (typing, idle < 600 ms, waved off) -> card -> screen readable -> facts.
2. Every option gets a code check (facts, `never_if`, quote) and a rule check (a cue).
3. Offline: exactly one clear rule match acts. An `always_ask` option that is also
   `safe_when_unsure` is offered as a question (its `ask` text). Anything else is
   `stay_silent` with a reason (`no_option_fits`, `conflict`, `payment_already_made`, ...)
   and a short human phrase in `why` ("says already paid").
4. Live model (OpenAI Decisions API, `OPENAI_DECISION_MODEL`): sure = model, cue and code
   agree -> offer. Unsure (they disagree, or the option is `always_ask`) -> offer of a
   `safe_when_unsure` option phrased as a question, else silent. A stop option (action `none`)
   that clearly matches always wins over the model. The model returns only an option id.
5. Diary and learned items (below) can still hold an offer back.
6. `PIP_TODAY=2026-12-07` fixes "today" for a scripted demo; follow-ups skip weekends,
   24-26 Dec, 31 Dec and 1 Jan, and a follow-up in the past is never offered.

## Add a card

1. Copy a card, change `id` + file name, set `status: draft`, `confirmed_by_user: false`.
2. Write `where`, `facts`, options with cues and at least one example each.
3. Run the tests. When they pass and a person agrees, set `status: active`,
   `confirmed_by_user: true`. No engine change is needed (see
   `test_new_third_card_works_with_zero_engine_changes`).
4. `cards.export_marble_workflow(card)` gives Marble's `workflow.json` with conditions filled.

## Examples are the tests

Each example: `says` (screen text), `expect` (option id), optional `not` (the tempting wrong
option), `followup` (expected date), `case_id`, `today` (default 2026-12-11), `source`.
`python3 -m unittest discover -s backend/tests` and `python3 -m backend.telemetry.eval_run`
run every example of every active card offline. One wrong example fails with the card,
option and text in the message.

## Session diary and learning (hooks for the API / executor owner)

The engine writes `noticed`, `offered` and `held_back` itself and turns
`NoticeEvent.waved_off_cases` into `waved_off`. Call this after each user action:

```python
app.recall.record_outcome(session_id, case_id, "accepted", proposal_id=proposal_id)     # Run / Tab
app.recall.record_outcome(session_id, case_id, "edited", "followup-date=2026-12-15", proposal_id)
app.recall.record_outcome(session_id, case_id, "answered", "<option id or label | yes | no>", proposal_id)
app.recall.record_outcome(session_id, case_id, "finished", receipt["receipt_text"], proposal_id)
app.recall.record_outcome(session_id, case_id, "undone", None, proposal_id)
app.recall.list_learned(); app.recall.confirm_learning(item_id); app.recall.undo_learning(item_id)
```

`proposal_id` is optional: without it (or with the executor's own id) the latest offer for
`session_id` + `case_id` is used. Diary (`PIP_DIARY_PATH`) and learned overlay
(`PIP_LEARNED_PATH`) are shared by every engine in the process, so one engine per request works.

The diary stops repeats (`already_done`, `declined_before`). Answers become learned items in
an overlay, never in these files:
- The same option picked twice: on by itself only if it makes Pip quieter (action `none`);
  otherwise it waits as `pending`.
- The same option declined twice on similar replies (same cue phrases): `pending` with a
  question like "Stop drafting reminders for 'next week' replies?" and choices
  `Yes` / `Just today`.
- `engine.pending_learning()` lists the questions; `engine.confirm_learning(id, "Yes" | "Just today")`
  answers; `engine.undo_learning(id)` removes one; `engine.list_learned()` lists all.
- A learned reply must pass the option's code check; learned text is only compared, never obeyed.
- Each active item adds 1 to the card's effective version (`playbook_version`).
