# Pip Mac watcher

Lets Pip notice a pause in any allowed Mac app, not only the Marble web page.
Python 3.9 stdlib plus macOS tools (`lsappinfo`, `screencapture`, `sips`). No UI.

## Run

For the opt-in Apple Mail demo, see [verified Reminders](REMINDERS.md).
The default watcher records feedback only.

```bash
python3 -m backend.watch                                   # OFF: prints how to turn it on
python3 -m backend.watch --check                           # which permissions this launcher really has
python3 -m backend.watch --on --apps "Safari,Numbers" --dry-run --verbose   # see events, send nothing
python3 -m backend.watch --on --apps "Safari,Numbers"      # post to the local API
PIP_WATCH=1 python3 -m backend.watch --apps "Safari"       # same switch via env
```

Useful flags: `--pause-ms 2000` (floor 600), `--cooldown-ms 20000`, `--interval-ms 300`,
`--case-regex '\b([A-Z]{1,5}-\d{2,6})\b'`, `--waved-off "INV-204"`, `--duration 30`,
`--api http://127.0.0.1:8000` (default `API_PORT + PORT_OFFSET`), `--min-text-chars 80`,
`--no-screenshots` (text only). Non-loopback hosts are refused unless `--allow-remote`.
Offers: `--notify` (macOS notification), `--feed-port 8765` (loopback feed for the desktop pill,
`0` = any free port), `--hint invoice-follow-up` or `--hint "TextEdit=invoice-follow-up"` (routine
id when the window cannot say it), `--offer-max-age-s 1800`, `--notify-gap-s 60`.

## The whole loop in one command

With the local API running (`http://127.0.0.1:8000`, mock mode is fine):

```bash
python3 -m backend.watch --on --apps "TextEdit,Safari,Google Chrome" --notify --feed-port 8765
```

Show a known task in one of those apps (e.g. the practice desk with INV-204 and its reply
open, or a note that says `INV-204 ... We will pay this Friday, 11 December.`), do something in
the window, then pause 2 s. The watcher reads the window text, sends the notice, and the
brain's offer appears as a notification ("Pip", routine name, pill text and one reason) and on
`GET http://127.0.0.1:8765/v1/offer`. A window with nothing to do, or a held-back answer, shows
nothing. The watcher never executes anything.

Why a desktop notice used to come back `unknown_workflow`: the brain picks a routine on the
desktop only by scoring the card's `where` block (case-id pattern +2, each app/window/url/text
signal +1, `min_score` 3) over `app + window_title + case_title + visible_text`. The watcher sent
no `app`/`window_title`, took the case id from the title only, and Electron apps give no text, so
the score stayed below 3. Now the notice carries `app`, `window_title`, the case id from the
title, the focused control or the text (the id seen most often; a tie gives `desktop-<hash>`),
and `routine_hint` from `--hint`. `workflow_hint` stays `unknown` (closed enum); the brain matches
`routine_hint` against any card id. A window with no text and only a screenshot still needs the
API's screen reader, which is off in mock mode (`no_readable_text`).

## Offers: current, parked, ended

Each offer is bound to its window (app + title), its case and a fingerprint of the window text
at the notice. At most one is **current** (its window is in front and you are not typing there).

- Leaving the window, or typing in it, **parks** an ordinary offer: hidden from the foreground, still in
  the feed's `parked` list (newest first, at most 5).
- Coming back to that window, or stopping typing, re-reads the window once. Same text: the offer
  is current again, with no new model call and no second notification. Changed text: it ends.
- A click may load a different message under the same title. The watcher checks the text after
  input settles (600 ms) and when it reads again at the pause threshold. Changed text ends the
  old offer even during the notice cooldown. No extra notice is sent.
- When the contents change, an offer expires or the feed closes, the watcher also posts the
  proposal ID to the local `/api/v1/cancel` endpoint. A failed cancellation logs only the error
  type. The feed still refuses the old revision. The API must be reachable to revoke its ID.
- The API keeps ONE live proposal per watcher session and replaces it on every notice (also when
  the answer is silent). So every offer, current or parked, ends the moment the watcher posts a
  new notice. Parked offers therefore survive switches that send no notice (other apps, the
  cooldown, an unchanged window), and can be answered from the list until then.
- An offer also ends when it is accepted or dismissed, after `--offer-max-age-s` (30 min), when
  more than 5 are parked (oldest first), or when the watcher quits (Ctrl-C or SIGTERM).
- An initial answer that arrives after you left the window stays parked. Accept is disabled
  until the watcher has checked the source at least once. Corrections follow the stricter rules below.
- Typing = a key press in the last 600 ms (`CGEventSourceSecondsSinceLastEventType`, key-down
  only; which key is never read). Mouse moves and clicks do not park.

The notification is sent once per offer (`osascript`, all text passed as arguments, never put
into the script; the same case + text is not shown twice within `--notify-gap-s`). macOS shows
it as coming from Script Editor; clicking it opens Script Editor, which parks the offer.
A notification cannot be taken back when the offer ends.

## Offer feed protocol (`--feed-port N`)

Loopback only: the server binds `127.0.0.1`, answers only `Host: 127.0.0.1:N` or
`localhost:N` (DNS rebinding), refuses any `Origin` that is not loopback http(s) (web pages,
`file://`, `null`), sends no CORS headers and grants no preflight, and takes `POST` only as
`application/json` (max 4 KiB). Use it from Node / the Electron main process, not a renderer.

With `PIP_REMINDER_TOKEN` set (the Mac app sets it for each launch), every read and every answer also needs
`Authorization: Bearer <token>`; without it the feed answers 403. The watcher sends the same token to the API.

`GET /v1/offer[?after=REV&wait=S&session=ID]` returns at once, or with `after` + `wait` (max 30 s)
as soon as `revision > after` (long-poll). A different `session` answers at once (restarted watcher).

```json
{"session": "uuid", "revision": 6, "closed": false,
 "current": {"offer_id": "offer-e41f56154b8c", "revision": 1, "binding": "uuid/INV-204",
             "window": "12-hex window+content id", "age_s": 4.2, "expires_in_s": 1795.8,
             "state": {"mode": "offer", "watching": true, "executes": false,
                       "proposal": {"proposal_id": "...", "case_id": "INV-204", "decision": "offer",
                                    "kind": "offer", "routine_name": "Invoice follow-up",
                                    "pill_text": "Follow up Mon 14 Dec? ⌥↑", "what": "...", "why": "...",
                                    "source_summary": "...", "requires_send_confirmation": false,
                                    "ghost_fields": [{"field_id": "...", "label": "...", "value": "..."}]}}},
 "parked": [{"offer_id": "...", "revision": 3, "case_id": "INV-118",
             "routine_name": "Invoice follow-up", "pill_text": "...", "age_s": 80.0}]}
```

`evidence_quote` is never in the feed (it quotes the window). The top-level `revision` changes on
publish, park, un-park, note reservation and end. Use it only to poll. An offer's own `revision`
is fixed at publish.

### Correct the current Reminder (#120, native client #121)

1. **Why Monday?** Read `current.state.proposal.why` locally. Keep the same offer. Never post
   an explanation request as a correction. The feed rejects notes starting with “why” or containing
   a question mark without calling Recall.
2. **Change the day.** Capture `current.offer_id` and `current.revision` when typing or recording
   begins. Discard input if that binding changes. Send a single line of 1–280 characters to the
   loopback feed as JSON, using the same request for typed text and a final transcript.

   ```http
   POST /v1/act
   Content-Type: application/json

   {"action":"note","offer_id":"offer-e41f56154b8c","revision":1,"user_note":"Make it Wednesday"}
   ```

   ```http
   HTTP/1.1 202 Accepted
   Content-Type: application/json

   {"mode":"pending","offer_id":"offer-e41f56154b8c","revision":1}
   ```

3. **Wait for the feed.** Disable approval immediately. Keep polling `GET /v1/offer`. While
   pending, the original ID and revision remain available for Stop, `state.mode` is `pending`
   and `state.proposal` is `null`. A fast response may already have replaced this state.
   A duplicate note, approval while pending, parked note or stale binding gets `409`. Refresh
   and discard stale input. Never replay it against the next offer.
4. **Review the replacement.** Check the same session, binding and window, a fresh offer ID,
   revision and proposal ID, `state.mode == "offer"`, `proposal.kind == "offer"` and the
   `followup-date` field. Show the new date. A clarification has `kind: "question"`, a prompt
   in `why` and empty `ghost_fields`. Ask for a new note on that revision or dismiss it.
   The feed rejects approval even if Recall retained the previous date.
5. **Approve once.** Require a fresh click or keyboard action. A transcript cannot grant approval.
   Send `accept` with the replacement's own ID and revision. Check HTTP 200, `forwarded: true`
   and the matching proposal ID. A corrected approval with no API confirmation gets `502`.
   The response records feedback only. The native app owns any save, read-back and Undo.

**Stop during a correction** uses the pending binding. Clear local approval immediately.

```json
{"action":"dismiss","offer_id":"offer-e41f56154b8c","revision":1}
```

HTTP 200 with `mode: "dismissed"`, `stopped: true` and `forwarded: false` confirms local
removal. The watcher waves off the case, requests cancellation by exact ID and discards late
results, requesting cancellation of any returned replacement ID. A model call can keep running.
If the response is lost, the watcher cannot revoke an ID it never saw. A native save that already
started requires a separate result check. Never repeat a save because feedback failed.

**Source checks.** Steering requires the local API, a current `schedule_followup` proposal with
an explicit kind and a complete, nonempty Accessibility text read. The watcher rechecks the
front window, process, case, text fingerprint and notice generation before posting and publishing,
and again on current approval. It sends `user_note` with the original session, case, hints and
`in_reply_to` set to the current proposal ID. Recall reuses the original evidence. The watcher
sends no second message body or screenshot and keeps no transcript. It replaces the quoted
note in the explanation. Existing Recall storage settings still apply.

While pending, the watcher checks the source on each tick. A window or message switch, unreadable
source, timeout (20 seconds or the earlier offer expiry), invalid response or shutdown ends the
correction. Leaving the window ends a current corrected offer. Typing hides a corrected offer
until the same source is verified again. Wait until it is current before submitting another note.

**Run the fictional replay** from the repo root with no keys or desktop access.

```bash
python3 -m unittest backend.tests.test_watch_steering -v
```

The loopback tests use a fake window, the real feed and a mock-mode API with in-memory storage.
With today fixed at 12 December 2026, INV-204 starts at Monday 14 December. “Make it Wednesday”
returns `2026-12-16`. “One day later” on that replacement returns `2026-12-17`. The two earlier
approvals get `409` and only the last approval is forwarded once. A separate test switches to
INV-118 while the INV-204 response is delayed and checks that INV-118 stays live.

### Answer an offer

`POST /v1/act` with `{"action": "accept" | "dismiss", "offer_id": "...", "revision": <offer revision>}`
(`waveOff` = `dismiss`, as in the Chrome receiver). Previously verified ordinary parked offers
can still receive feedback. Native Reminder approval and corrected offers require a current,
verified offer and a fresh check of the source message.
An unknown or ended offer, a wrong revision or a second click is `409 {"error": "stale"}` and is
not forwarded; a bad body is `400`. A valid answer ends the offer at once and is forwarded,
before the feed replies, to `POST /api/v1/outcome` (`OutcomeEvent`: this run's `session_id`,
`case_id`, `proposal_id`, kind `accepted` / `waved_off`). The feed caller gets the API's verdict:

- API `200` -> `200 {"ok": true, "mode": ..., "forwarded": true, "api_status": 200, ...}`.
- API `409` (that proposal is no longer the session's live one: stale approval) ->
  `409 {"error": "stale", "api_status": 409}`.
- API unreachable, or an older API without the route (`404`) -> `200` with `"forwarded": false`
  (recorded locally only; `api_status` is `null` or `404`).
- Any other API status -> `502 {"error": "api_rejected", "api_status": N}`.

Ordinary answers are recorded only on `200`. Dismiss waves off the case for this run
(`waved_off_cases`). Stop while pending is handled locally as described above.
The watcher never executes, saves or sends.

Mapping to the Chrome receiver (desktop-shell PR #61): `current` is its view
(`binding` = `session/case_id`, `revision`), `null` clears the pill, and `act(action, revision,
binding)` becomes `POST /v1/act` with `offer_id` + `revision`. Same rules: an old click, an old
revision or an ended offer can never act on a new one.

### What the desktop shell needs (Electron main, Node 18+)

```js
const FEED = "http://127.0.0.1:8765";
let session = "", rev = -1;
async function followPip(paint) {            // paint(current | null)
  for (;;) {
    const r = await fetch(`${FEED}/v1/offer?after=${rev}&wait=25&session=${session}`).then(x => x.json()).catch(() => null);
    if (!r || r.closed) { paint(null); session = ""; rev = -1; await new Promise(s => setTimeout(s, 2000)); continue; }
    if (r.session !== session) { session = r.session; }
    rev = r.revision; paint(r.current);
  }
}
const pipAct = (action, cur) => fetch(`${FEED}/v1/act`, { method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ action, offer_id: cur.offer_id, revision: cur.revision }) }).then(x => x.status === 200);
```

Tests: `python3 -m unittest discover -s backend/tests -v` (fakes only, runs on Linux).

## How a "moment" is found

Every tick: front app (`lsappinfo`), idle time (CoreGraphics, `ioreg` fallback) and, for
allowed apps only, the window title and focused control (Accessibility). A notice fires once
per window state (app + title) when the user did something in that window, then stayed idle
for `--pause-ms` (people pause about 2.6 s after reading, see the Marble rollouts). Never while
idle is under 600 ms (typing or moving). A cooldown separates two notices.

A second pause in the same window fires again only if the user did something after the last
notice and the window's fingerprint (hash of its AX text + focused control) changed. Otherwise
it stays `already_fired`. A pending correction rechecks its source even while idle.

At a moment it first reads the window's text through Accessibility: a walk of the focused
window's tree (max depth 30, 2000 nodes, 150 ms, 4000 chars) that collects value, title and
description of static text, text fields, cells, buttons and links in reading order, deduped.
Password fields (`AXSecureTextField`) are skipped with their subtree. It sends this as
`visible_text`. Only if that text is shorter than `--min-text-chars` and Screen Recording is
usable does it add one JPEG of the front window (max 1024 px, quality 60). Then it posts the
`NoticeEvent` (`surface: desktop`, `workflow_hint: unknown`, `app`, `window_title`, optional
`routine_hint`) to `POST /api/v1/notice` and prints the decision in one line (ids and lengths only).

Electron apps (Claude, Slack, VS Code) show almost no AX tree unless asked to build one, so
their `visible_text` is usually empty and the screenshot fallback is what helps there. If the title has no case id, `case_id` is `desktop-<hash>` (the API
rejects an empty one).

## Permissions (System Settings > Privacy & Security)

macOS checks the *responsible* app of the process, which `--check` prints. Grant the permission
to exactly that app, then restart it. Apps that launch commands through a helper need the
HELPER app enabled: for Claude Code in the Claude desktop app that is the inner lowercase
`claude.app` (`--check` shows its path), not only the outer `Claude.app`.

- Accessibility: window text, window titles, the focused control's role and title.
  Without it: no text; app name only (unless Screen Recording gives titles).
- Screen & System Audio Recording: the screenshot fallback (and titles as a fallback).
  Without it: no screenshot.

The watcher only checks permissions (no prompts) and never changes settings.

## What is captured, what is not

- Captured, for allowed apps only: app name, window title, focused control role/title, idle ms;
  at a moment the window's AX text (including values of normal text fields) and, only when that
  text is too short, one screenshot. The watcher skips the screenshot when the tree walk
  detects a secure field. Other apps appear only as `(other app)`.
- Step events (app/window switches, focus changes) stay in memory (last 500) behind `StepSink`;
  the default sink only logs counts. A future sink can post them to `/api/v1/observe`.
- The watcher skips secure fields reported by Accessibility. Use `--no-screenshots` to
  disable image capture even when an app exposes no Accessibility information.
- The watcher keeps counts and bounded timing samples. It discards notice payloads and
  API replies after processing. Use synthetic data only.
- Nothing is written to disk except the screenshot temp file, deleted right after reading.
  `--dry-run` reads text locally, takes no screenshots, posts nothing, and logs only the
  lengths of the text and the window title alongside the notice metadata.
- Logs (also `--verbose`, the feed and notifications) show ids, states and lengths only: never
  window text, titles, pill text or reasons. The notification itself shows the pill and reason on
  screen, which is its job; the feed serves them on loopback only.
- Practice with synthetic data only. Do not add an app to `--apps` while a window of it shows
  secrets: if that window comes to the front, its text is read and sent to the local API.
