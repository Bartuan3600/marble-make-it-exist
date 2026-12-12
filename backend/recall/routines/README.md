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
- Optional (#55): `words` `{item, items}` (plain nouns for day lines, e.g. "customer reply"),
  `trust_after` (accepts before an option may run on its own, default 3; option `auto_after`
  overrides), `manual_seconds` (card or option: time a person needs by hand, for minutes saved),
  option `does` (plain verb phrase, e.g. "mark the row logged"), `date.workdays_after` (1..10,
  default 1 = next workday).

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
When the person types the same kind of value into the same field of the same app and saves it
(a `save` step after the `type` step, same app) on 2 cases that no card handled (a date = next workday after a day named on screen, or the same constant),
Pip first tries to merge: a live card for the same place (app/window/case id) with the same action
shape gets the watched runs as examples ("use" items, pending). Otherwise it creates a draft card
in the overlay (`PIP_LEARNED_PATH`, never this folder): status draft, trust ask_first,
confirmed_by_user false, a plain name (offline template like "Follow up when customer names a
date"; live: injectable `namer`, max 8 words, sanitised). Examples keep the date or matching
cues and case IDs. Watched runs merged into an existing card become a "use" item that keeps the
normalised reply (max 160 chars) and its distinctive words in the local overlay only, so a similar
reply matches again (owner decision on PR #64). A screen that names or shows a secret
(`privacy.SECRET_TARGET` / `SECRET_VALUE`) teaches nothing. The person sees "a watched reply";
`list_learned`, `pending_learning`, `confirm_learning` and `record_outcome` return only the case
ids of watched examples, and spans, scores, stats and day lines never carry them. Cue words of
suggested cards also stay in the local overlay card. A suggested card asks first, counts each accepted proposal once, becomes active
after `PIP_SUGGEST_ACTIVATE_AFTER` (3) accepts AND the past-case test passes (else it
stays draft, `blocked_by: past_cases`), and turns off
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

## Recall 3 (#55): hooks for the API and UI owners

No new Proposal fields. New information is in existing fields (`kind`, `pill_text`, `why`,
`source_summary`, `learned_id`, span metadata) or in the return values below.

```python
# API owner
app.recall.prepare(notice_event)                    # on every window change, before the pause; no diary line, no offer
app.recall.evaluate_notice(notice_event)            # as before; reuses the prepared answer for the same text
app.recall.record_outcome(..., run_ms=None)         # pass the executor's measured run time (minutes saved)
app.recall.record_step(session_id, step_event)      # as before; a routine now needs type + save steps
app.recall.start_teaching(session_id, name=None)    # "watch me": steps until stop make ONE draft routine
app.recall.stop_teaching(session_id)                # -> {status: created|merged|question, routine_id?, question?}
# UI owner
app.recall.describe_routine(id)                     # plain sentences, trust per option, learned items + undo ids
app.recall.preview_edit(id, sentence)               # -> {patch, before_sentences, after_sentences, backtest,
                                                    #     needs_confirmation, preview_token} or {question}
app.recall.apply_edit(id, preview_token)            # after the person's yes; revert_edits(id) undoes repo-card edits
app.recall.set_trust(id, option_id, "always_ask" | "do_it_yourself" | None)
app.recall.trust_states(id=None)                    # also in get_routine(id)["trust_state"] and list_learned()
app.recall.undo_learning("trust:<routine>:<option>")# drops an option back to asking first
app.recall.backtest(id_or_learned_id)               # -> {cases, agree, disagree, examples, passed, summary}
app.recall.budget_now(session_id)                   # -> {base, limit, shown_last_hour, left, ...}
app.recall.stats(session_id=None, period="today")   # today | week | all, diary counts only
app.recall.morning_line(open_cases)                 # one line or None when nothing waits
app.recall.day_summary(session_id=None)             # one line or None when nothing was done today
```

### Trust ladder
Per option, state `ask_first` -> `auto` after `trust_after` (3) accepted offers in a row on
different cases without an edit (retries of one offer and the same case again count once), when
the past-case test passes and the action is undoable. The trust state and `auto_run_allowed`
record eligibility only. The notice endpoint returns an ordinary offer for review and counts it
as a prompt. Only a verified executor receipt can show completion and provide an Undo token.
An undo, an edit, a note, a wave-off or another answer drops the option back to
`ask_first`. Never auto: drafts that send, actions that cannot be undone, `always_ask` /
`operator_must_confirm` options, suggested (draft) routines, the unsure tier, and any card change
since the last accept (`blocked_by: card_changed`). State lives in the overlay (`trust`).

### Past-case test
`backtest` replays the routine (or a learned rule) over the stored past cases with the same code
path (read facts, code checks, learned items) and compares with what the person did. A promotion
(auto trust, a suggested routine going active, a learned rule turning on by itself) needs at
least `PIP_BACKTEST_MIN_CASES` (3) cases and 80 % agreement; a rule that would have been wrong
more often stays pending with the question "wrong on 3 of 5 past cases". The diary keeps per case
only ids, outcome and a text hash (max `PIP_DIARY_MAX_CASES` = 1000); the screen text for the
replay stays in process memory and never reaches disk, spans or return values.

### Habit vs random clicking
A routine needs the same start cue (same app, field, window and value shape; constants also need
shared words on screen) and the same saved end result on at least 2 different cases. Typing
without saving, clicking around, or different fields make nothing. On the 12 noisy test streams:
0 false routines; on the 4 real habits: 0 missed.

### Edit by sentence
Offline, code reads clear sentences: rename, `When they say "..." -> <part>`, `Don't <part>
when they say "..."`, `stop treating "..."`, `two workdays after the day`, `always ask` /
`do it yourself`, `also mention ...` (draft line), `forget what you learned`. Anything else
returns a question. Live, an injectable `edit_interpreter` maps the sentence to ONE typed change;
code validates it like any card. An edit can never remove `confirm_before_sending`, change an
action, queue or option id, or turn on auto for an option that must ask. Repo cards are never
rewritten: edits live in the overlay (`card_edits`), version + 1.

### Adaptive quiet budget
The hourly limit starts at the card/base budget, rises by 1 after 3 accepted pop-ups in a row and
falls by 1 after 2 wave-offs in a row (bounded 1..6), from the last 24 h on the scenario clock.
Done-notes of auto work and note replies never count. Learning questions wait in
`pending_learning()`.

### Faster decisions
`prepare()` stores the model's answer keyed by session, case, text hash, card version + content,
learned-overlay revision, day and model (10 min). A changed window, a note, a card edit or a new
learned item misses the cache. `rules_fast` (default on, `PIP_RULES_FAST=0` off) skips the model
only when exactly one option's cue is on screen, no `never_if` / `unclear_if` phrase of any option
is, nothing learned is involved and the card is not `auto_when_sure`; spans say
`decided_by: rules_fast`. A test checks that slow, prepared and fast paths give the same decision,
action, payload and reason on every card example. Offline timing (22 card examples with
`ask_model`, stub model, 20 passes, Python 3.9):

| path | engine time median / p95 | model calls at the pause |
|---|---|---|
| before (model every time) | 0.29 / 0.44 ms | 22 of 22 |
| `rules_fast` | 0.29 / 0.43 ms | 13 of 22 |
| `prepare()` then evaluate | 0.25 / 0.38 ms | 0 of 22 |

The real gain is the model round trip that no longer happens at the pause (live latency is not
measured here).

### Stats and day lines
`stats` counts per offer from the diary: tasks done, done without asking, asked, held back by
reason, undone, undo rate (ratio), minutes saved, top routines, day streak.
`minutes_saved` is an estimate, not a measurement: per task done and not undone, the manual time
from the card (`manual_seconds` of the option, else of the routine), else the length of the
recorded manual run (Marble trace) the option was learned from, minus the run time the executor
reported (`run_ms`). Tasks with no manual time count 0 (`tasks_without_estimate`);
`manual_time_sources` says which source each counted task used, and `minutes_saved_method` says
the same in words. The repo cards set no `manual_seconds` yet, so today the numbers come from the
recorded runs (about 5 s per follow-up in demo-02).
`morning_line` dry-runs each open case that has screen text (no diary lines): "4 customer replies
are waiting. I can set the follow-up for 3 of them. 1 is unclear, so that one is yours." Cases
without text are not judged: "2 items are waiting. Open one and I will look." `day_summary`: "Today I set
4 follow-ups for you, 1 of them without asking. You undid 1." Both return None when there is
nothing to say. Counts, ids and routine names only, never screen or note text.

### Third card: `log-new-orders`
A Numbers order log (synthetic data): status new + all fields -> "Mark O-1042 logged? ⌥→"; an
empty field -> a question with a draft asking for the details (Confirm & Send); already logged ->
quiet. Added with zero engine changes.

## Recall 4 (#101): hooks for the API and UI owners

No new Proposal fields and no contract change. New information is in return values and span metadata.

```python
# API / executor owner
app.recall.check_before(event)          # right before a save or send -> None (normal) or one warning dict
app.recall.record_stop(session_id, case_id, proposal_id, reason, step_index=None)   # a run stopped / failed
app.recall.record_outcome(..., kind="failed" | "stopped", detail=reason)            # same, forwarded
# UI owner
app.recall.dismiss_warning(session_id, case_id, kind)   # the person closed a warning
app.recall.handover(session_id, case_id)                 # where a case stands, in plain sentences
app.recall.export_routine(id)                            # portable dict to send to a colleague
app.recall.import_routine(data, note=None)               # add a colleague's routine as a draft
```

### Model reads new wording (item 0)
When the model picks an option and only its cue word is missing from the quoted sentence ("Earliest we
can do is the 22nd of December."), code may still turn it into a question (kind `question`, never sure,
never auto, an accept does not count for the trust ladder): the option is `safe_when_unsure`, none of
its `never_if` / `unclear_if` phrases and no other option's cue is on screen, and the date it needs is
exactly one day named on screen, not in the past. Anything else stays silent as before (paid, copy
request, refused date, two dates, a past day). Spans: `model_rescue`, `agreement: model_only_no_cue`.
`dates.py` also reads "22nd December", "Dec 22nd", "the 22nd of December" and "the 22nd" (month
implied only when exactly one such day falls in the next 31 days, else no day).

### Mistake-catcher
Call `check_before` with: `session_id`, `case_id`, `action` (`save` | `send`), optional `action_type`
(`schedule_followup` | `draft_reminder` | `route_purchase`), `values` (`{"followup-date": "2026-12-15",
"amount": "€310"}`), `draft_text`, `recipient`, `target_case_id`, `case_title`, `open_cases`
(`[{case_id, case_title}]`), `workflow_hint` / `routine_id`, and `visible_text` (the case on screen; if
missing, the last text Pip saw for this case is used). Code-first checks from the card and the case
facts: `wrong_case`, `wrong_customer` (another customer of this session or a named recipient),
`reply_rules_out` (the card's stop options such as already paid / asks for a copy, or the option's
`never_if` such as "will not pay"), `date_mismatch` (past, weekend / closed day, before the promised
day), `amount_mismatch` (one amount on screen differs), `missing_piece` (the draft lacks the case id or
an amount the template always has). Result: `None`, or `{kind, message, evidence_quote, suggestion,
severity}`. It never blocks. At most once per case and kind per session; a dismissed kind is not
repeated. Before a send it always shows and costs no pop-up; before a save it respects the quiet budget
(then `None`, written to the diary). Live seam: an injectable `mistake_pointer` (`point(context) ->
{kind, quote}`) may only point at a quote of what goes out; `checks.confirm_pointer` must confirm it
against the texts. Span `mistake_check` + score `mistake_caught` carry ids and enums only.

UI: show the message with the quote and a "Use <suggestion>" button; Close calls `dismiss_warning`.

### Hand-over
`record_stop` takes a reason enum (`user_stopped`, `run_failed`, `unsure`, `screen_changed`,
`needs_input`, `send_waiting`, `timeout`; anything else counts as `run_failed`, free text is never
stored) and returns `{recorded, reason, handover}`. The contract's OutcomeEvent enum stays unchanged.
A stopped run is not done: Pip may offer the case again, stats leave it out (`stopped` count), and
`user_stopped` drops the option back to asking first. `handover(session_id, case_id)` -> `{reason,
reason_text, steps [{label, done}], done ["✓ ..."], left, value_text, evidence_quote, next, sentences,
finished}` from the card's workflow, the diary and the last offer. No ids beyond the case id; no screen
text beyond the evidence quote already shown on the offer.

### Share a routine
`export_routine(id)` keeps name, question, where, facts, workflow, options (cues, action, templates,
flags), limits, thresholds and `words`. It drops learned items, trust, all examples, case and rollout
ids, origins and notes, case records, `manual_seconds`, the suggested lifecycle, and for a watched
routine the words, case id pattern and id it took from screens (a routine that needs those words is
refused). The person's own sentence edits are part of their routine and are exported. Every string
goes through `privacy.has_secret`; a card that fails is refused (`share.ShareError`, plain message).
`import_routine` validates the full card, gives it a free id (`<id>-shared`) and title ("(shared)"),
stores it in the overlay as a draft that asks first (`suggested.origin: "shared"`, trust reset,
`confirm_before_sending` kept on), and replays it on your own last 10 cases of that kind ("Fits 7 of
your last 10 cases." / "No past cases yet."). A `note` goes through `preview_edit`; nothing changes until
`apply_edit(routine_id, preview_token)`. After that it follows the normal ladder (accepts + past-case
test before it turns active).
