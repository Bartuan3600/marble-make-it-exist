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
- `trust`: `ask_first` | `auto_when_sure`. `auto_when_sure` only sets span metadata
  `auto_run_allowed: true` (and adds "Auto when sure, undo any time" to `source_summary`) when the
  model, the cue rule and the code check all agree AND the option is `safe_when_unsure` AND its
  action is undoable (follow-up, route) or gated (draft + `confirm_before_sending`). Otherwise Pip asks.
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
  `hidden_reason`, `required_facts`, `missing_facts_reason`, `confirm_before_sending`,
  `popups_per_hour` (pop-up budget for this card, default `PIP_POPUP_BUDGET` = 3).
- `suggested` (overlay cards only): lifecycle of a suggested routine (see below).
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
   agree -> offer, from the `ask` threshold up (the live API returns about 0.55-0.8 even for clear
   replies; `engine.choose_tier` is a pure function, spans log `model_probability_raw`,
   `threshold_offer`, `threshold_ask`, `agreement`, `sure_via`). Unsure (they disagree, or the option is `always_ask`) -> offer of a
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

## Recall 2 (#41): hooks for the API and UI owners

Contract PR #48 fields are on by default: every Proposal has `kind` (offer | question |
repeat_offer | held_back), `routine_name`, and when they apply `learned_id`, `repeat_targets`,
`held_back_reason`. `PIP_CONTRACT_V2=0` turns them off (rollback only).

```python
app.recall.warm()                                   # once at startup: one tiny model call (cold start ~2.6 s)
app.recall.apply_note(session_id, case_id, note, proposal_id=None)   # or NoticeEvent.user_note + in_reply_to
app.recall.record_step(session_id, step_event)      # POST /observe, one StepEvent each (metadata only)
app.recall.record_outcome(...)                      # as before; may return next_proposal / repeat_targets / routine
app.recall.list_routines(); app.recall.get_routine(id)
app.recall.update_routine(id, patch)                # rename/edit a suggested routine (full validation)
app.recall.delete_routine(id)
app.recall.pending_learning(session_id)             # proactive questions (respects the pop-up budget)
app.recall.pending_learning()                       # all pending items (settings page)
```

### User note on an offer
The note is the only text Pip treats as an instruction. It may change only what the card allows
for that offer: the follow-up date ("set it for Wednesday", "two days later", weekends move to the
next workday, past days are refused), one extra draft line ("also mention the late fee"), the
queue or another option of the same card (which must pass its own code check), or cancel ("not
now", recorded as answered no). It never removes `requires_send_confirmation` ("send it right
away" gets a question back) and never unlocks an action the card does not have. Offline, code
reads only the clear cases; anything else returns the unchanged offer with `kind: question` and
the question in `why` / `held_back_reason`. Live, an injectable `note_interpreter` maps the note
to ONE typed change `{field, value}`; code validates it (`notes.py`). Notes stack (a second note
changes the already changed offer). The same kind of note twice (a date shift or a draft line)
becomes a pending learned item ("Always follow up 2 days later for 'Schedule follow-up'?");
switching options reuses the "use" learning, cancel reuses the decline learning.
Send the current proposal ID in `in_reply_to`. Recall ignores stale replies, notes
after a dismissal or completion, and notes while the user is typing. The diary
stores the note result. Recall spans omit notes, screen text, drafts and window titles.

### Repeat offers ("Same for the other 3? ⌥→")
Pip looks for the same accepted or finished action on two cases in the current session.
After just one case, the current screen must also show the exact ID of a waiting case.
Only earlier offers for the same routine and option qualify. Pip rechecks each target
against its latest evidence, excludes cases already handled or dismissed, and ignores
the undocumented `open_cases` field. Only undoable actions or drafts requiring confirmation qualify.

The UI shows `kind: repeat_offer` with `action_type: none`. Accept it through the outcome hook.
For each returned target send a fresh NoticeEvent and get separate approval before execution.
Never pass the repeat prompt to the executor. Declining suppresses that repeat for the session.
In legacy mode the optional fields are absent. The prompt still has `action_type: none`.

### Suggested routines (no pop-up)
`record_step` keeps StepEvents in the diary (values of password/secret-like fields are dropped).
When the person types the same kind of value into the same field of the same app on 2 cases
that no card handled (a date = next workday after a day named on screen, or the same constant),
Pip first tries to merge: a live card for the same place (app/window/case id) with the same action
shape gets the watched runs as examples ("use" items, pending). Otherwise it creates a draft card
in the overlay (`PIP_LEARNED_PATH`, never this folder): status draft, trust ask_first,
confirmed_by_user false, a plain name (offline template like "Follow up when customer names a
date"; live: injectable `namer`, max 8 words, sanitised). Examples keep the date or matching
cues and case IDs. Watched runs merged into an existing card store a digest of the normalised
reply. A suggested card asks first, counts each accepted proposal once, becomes active
after `PIP_SUGGEST_ACTIVATE_AFTER` (3) accepts, and turns off
when unused for `PIP_SUGGEST_EXPIRE_DAYS` (14) scenario days. Constant values map to
`route_purchase` with that queue, because the contract has no generic `set_field` action yet.

### Screenshots
A desktop notice with `screenshot_b64` and no text gets one vision call (injectable `vision`,
live `OPENAI_VISION_MODEL`), then normal `where` matching. The text is data and goes through the
same cues and code checks. Pip reuses the result for up to 2 minutes only if the capture,
window, case and session are unchanged.
Offline or on error: `stay_silent` / `no_readable_text`. Screenshots are never stored.

### Pop-up budget
At most `PIP_POPUP_BUDGET` (3, or card `limits.popups_per_hour`) proactive pop-ups per rolling
hour per session, counted from the diary on the scenario clock. When it is used up, repeat
offers, suggested-routine offers and learning questions wait (`quiet_budget`, written to the
diary); a plain offer on the case in view still shows. Replies to a note never count.

### Third card: `log-new-orders`
A Numbers order log (synthetic data): status new + all fields -> "Mark O-1042 logged? ⌥→"; an
empty field -> a question with a draft asking for the details (Confirm & Send); already logged ->
quiet. Added with zero engine changes.
