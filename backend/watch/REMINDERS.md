# Apple Mail to Reminders

The Mac app checks what EventKit actually saved. The backend checks that the result belongs
to the approved offer. The watcher and backend cannot create or remove a Reminder.

## Launch

Use the local API and watcher processes for this demo. Generate 32 random bytes on the Mac
for each launch. Pass their 64-character hex representation as `PIP_REMINDER_TOKEN` to both
child processes. Keep the value in memory. Use the same private `PIP_DIARY_PATH` for the
API across launches to retain receipts. Without a file, they last for this API process.

With the token set, the API answers only requests that carry it (`GET /api/v1/health` stays open), so does
the offer feed, and the model can no longer be switched over HTTP. Local calls never use a system proxy.

Leave the token unset for the usual feedback-only watcher. With it set, the watcher only
accepts definite invoice follow-ups for this demo. Other actions cannot use this bridge.

## Approve once

1. Retain the current offer's `offer_id` and **its own** `revision`, plus the displayed
   proposal's `proposal_id`, `case_id` and `followup-date` value. A correction replaces them.
2. After an explicit click or shortcut, POST the existing accept to the watcher's `/v1/act`.
   Only a current offer can reserve a Reminder. The watcher rereads the original window,
   case and message before forwarding. A change, an incomplete read or a parked offer
   returns HTTP 409. A new review is required. The notice cooldown never grants approval.
   Save once only for HTTP 200 with `ok`, `forwarded`, `mode: "accepted"` and matching IDs.
   The reply's revision is the board counter. Keep the original offer revision for receipts.
   The watcher handles the backend session. Never call `/execute` for this save.
3. Use EventKit to read back the item, list, title and due date. Keep the original values and
   item ID on the Mac for Undo. Measure from approval to read-back with a monotonic clock.

### When approval stops

The watcher checks the live message against the proposed day, including after a
correction. It uses the same local invoice rules as Recall. This check is independent
of reminder history, dismissal and notification limits. A missing or unreadable
source, changed window, failed check or expired offer cannot authorize a save.

An HTTP 409 from `POST /v1/act` retires the submitted approval. The optional
`warning` explains a verified conflict without returning mail text. For example,
if payment moved to Friday 18 December, a Monday 14 December reminder is too early.

```json
{"error":"stale","revision":3,"warning":{"kind":"date_mismatch","suggestion":"2026-12-21"}}
```

- `date_mismatch` may suggest a new ISO day. A suggestion grants no permission.
- `wrong_case` means the latest reply names another invoice.
- `reply_rules_out` means this reply conflicts with a follow-up. Only the optional
  `reason` value `payment_already_made` indicates a reported payment.
- Missing or unknown warnings get the usual generic refusal.

Never retry the old approval, turn a warning into a save, or treat a board revision
as an offer. Wait for a fresh proposal and approval. The original offer may have
disappeared before a click, in which case there is no warning.

## Report what happened

POST JSON to `http://127.0.0.1:<API_PORT>/_native/reminder` with
`Authorization: Bearer <launch value>` and `Content-Type: application/json`. Use a native
client with redirects disabled. The API rejects browser origins. A fictional example follows.

```json
{
  "kind": "finished",
  "offer_id": "offer-70aca45d70de",
  "revision": 4,
  "proposal_id": "prop-45ea8f17d36b4883aff5c81d383f18cb",
  "case_id": "INV-204",
  "item_id": "fictional-item",
  "due_date": "2026-12-16",
  "verified": true,
  "elapsed_ms": 418
}
```

- **Saved** — Send `finished` only after a match. Omit `elapsed_ms` if unavailable.
- **Definitely no write** — For a denial before writing, send `kind: "not_saved"` and only
  the four fields `offer_id`, `revision`, `proposal_id`, `case_id`. This allows a new offer.
  If the result is uncertain, reconcile with EventKit first. A pending case stays quiet in
  this watcher session. Never repeat a save because a response was lost.
- **Undo** — Look up the original item even after switching Mail messages. Leave it intact
  if it changed. After verifying removal, send the same identifiers, original due date and
  `verified: true` with `kind: "undone"` and no elapsed time.

A successful result returns `ok`, `kind`, `verified_count` and the original measured time
when applicable. The count covers verified Reminder saves in this diary minus verified
removals. It grants no permissions. The diary stores a hash of the item ID. Never include
a title, email or transcript in the result. Retry only the receipt on a lost acknowledgement.
A 409 means the binding or state conflicts. Stop and inspect the actual item.

## Reproduce for #118

Run `python3 -m unittest backend.tests.test_native_reminders backend.tests.test_mistake_guard -v`. The tests use real
loopback servers, fictional input, SQLite and simulated EventKit results. On the recording
Mac, independently verify one saved Wednesday item, Undo after switching messages, and
refusal to remove a manually changed item. These native checks need Kai's #119 build.
