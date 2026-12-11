# Desktop Companion — Pip Mascot & Bottom Pill (`desktop/`)

Owned by **Sparsh (`@Bartuan3600`)** · Issue #18 (`2. Mascot`).
Follows [docs/kai-ui/README.md](../docs/kai-ui/README.md) and [contracts/openapi.yaml](../contracts/openapi.yaml) / [contracts/schemas.json](../contracts/schemas.json).

## Run it
```bash
python app/start_local.py            # API :8000 (MOCK_MODE=true) + static :3000
# open http://127.0.0.1:3000/desktop/pill-preview.html
```
Query params: `?api=auto` (default: live backend, falls back to the offline mock if it is down) ·
`?api=mock` (fully offline, no server needed) · `?api=live` (backend only) · `&base=http://127.0.0.1:8000`.
The page has a small demo console (INV-204, INV-118, P-104, "user typing", plus the trust demos below) to trigger NoticeEvents.

## Behavior
| Mode | Mascot | Pill |
|---|---|---|
| `off` (default, watch switch OFF) | hidden/sleeping | nothing — no API calls at all |
| `watching` | hidden | nothing (quiet; typing / <600 ms idle / waved-off cases never even call the API) |
| `offer` | peeks up | `Follow up INV-204?  Run · Not now  ⌥→` (≤ 6 words) |
| `running` | bobbing | `Step 2 of 3` + thin progress bar · `agent · INV-204` |
| `asking` (`needs_user_input`) | wide eyes | `Route P-104 to Vendor review?  Yes · No` |
| `confirm_send` (`awaiting_send_confirmation`) | wide eyes | `Draft ready · send?  Confirm & Send · Keep draft` |
| `done` | happy | `Done · 3 s  <receipt>  Undo` (Undo only if an `undo_token` exists and nothing was sent) |
| `waved_off` / `undone` / `error` | sinks away | short fading note, then back to watching |

**Details card** (hover the pill 0.3 s, click the mascot, or `⌥↑`): **What** (with real values / ghost fields) · **Why** + quoted evidence · **Source** (`From N past runs`, `Draft only, not sent`, `⌥↓ other`).

**Keys** (only while Pip is visible, always with ⌥ except Esc). `⌥→` is the **one** accept key in every hint, label and test (no Tab/Enter alias, no `⌥↑` hint): `⌥→` accept / yes / send · `⌥←`/`Esc` wave off (case is silenced for the rest of the session; in Confirm & Send it means *keep as draft*) · `⌥↑` details · `⌥↓` cycle alternative · `⌥Space` add a note (sent as `edited_values.operator_note`).

**Safety:** nothing is ever sent without an explicit Confirm & Send. Keyboard `⌥→` on the send prompt is ignored for the first 400 ms (no accidental double-press send). Turning watch OFF discards any in-flight result. Backend errors during Notice keep Pip silent.

## Trust layer (issue #42)
- **Silence stays silent.** A `stay_silent` proposal (e.g. "We paid this on Tuesday" → `payment_already_made`) shows **nothing**: no pill, no "held back" note. It is only recorded in **History** ("stayed quiet: says already paid"). Open it with the **History** button (top right, next to Watch).
- **Question pill.** A medium-sure offer is worded as a question ("No exact day. Draft reminder?") and renders its `alternatives` as clickable choices (safe default first). `⌥→` takes the default, `⌥↓` / a click picks another one.
- **Quiet notes, never a pop-up.** `Learned: already paid -> stay quiet · Undo` (proposal `kind: learned_note`) and `Done: follow-up Mon 14 Dec · Undo` are one muted line above the mascot and fade after 12 s. Undo works (`undo_learning` outcome / the normal `/undo`).
- **Repeat prompt.** `kind: repeat_offer` shows "Same for the other 3?" with Yes, same / No. Nothing runs as a batch: `onRepeat(targets)` hands the cases to the host, each case still asks first. There is **no** "Save as routine?" pop-up; suggested routines appear in the **Routines** list as "new, asks first" and can be deleted.
- **⌥Space typed note.** The note is sent as `user_note` (≤ 280 chars, with `in_reply_to`) in the next NoticeEvent; the **updated offer** replaces the old one *before* anything runs. Notes Pip does not understand stay a question and are still passed on as `edited_values.operator_note`. Optional voice (mic button, Web Speech API) feeds the same path and simply is not shown when the browser has no speech recognition.
- **Routines / History panel.** Plain-sentence routine cards (from `backend/recall/routines/*.json`), learned items (Keep / Undo), suggested routines (badge "new, asks first", Delete).
- **Outcome reports** (`POST /api/v1/outcome`) are **opt-in** (`createPipController({ reportOutcomes: true })`, `mountPipBrowser({ reportOutcomes: true })`): `main`'s server has no such route yet and the desktop shell only allows notice/execute/confirm-send/undo. Keep / Undo on a learned item always report. A 404 never flips an `auto` session to the mock.

**What is live on `main` vs. pending (brain side):** contract #39 (PR #48) and the engine methods of PR #54 (`list_routines`, `update_routine`, `delete_routine`, `confirm_learning`, `undo_learning`) are merged, but **no HTTP route** serves `/outcome`, `/routines`, `/learned`, `/observe`, and the contract has **no** update/delete endpoint. Until then the Routines view and History run on the offline mock (labelled "Offline demo data (mock)"), live delete answers `no_endpoint`, and edit-by-sentence is pending. `backend/recall/engine.py` still prints the old `⌥↑` hint (`PILL_KEY_OPEN`); the pill replaces any key hint by `⌥→` so the UI shows one accept key.

## Offline rules come from the routine cards
`mock-backend.mjs` and `../browser/api-client.js` contain **no hardcoded reply regexes**. Their rules are a generated block ("BEGIN/END GENERATED offline rules") built from `offline-rules.mjs` (JS port of `backend/recall` dates/cards/engine/notes) plus `backend/recall/routines/*.json`:
```bash
node desktop/gen-routines.mjs          # rewrite both blocks after the cards change
node desktop/gen-routines.mjs --check  # exit 1 if stale (the tests run this too)
```
It is a block inside the two files, not a new module, because `backend/api/server.py` ASSETS, chrome-extension, desktop-shell and demo-site ship fixed file lists. The mock's "today" is 2026-12-11 (`globalThis.PIP_TODAY` or `createMockBackend({ today })` override it); closed days (24/25/26/31 Dec, 1 Jan) are skipped.

## Files
| File | What |
|---|---|
| `pill-state.mjs` | Pure state machine + `pillView()` / `cardView()` view models (no DOM), trust layer (History, quiet notes, Routines panel) and optional Web Speech |
| `api-client.mjs` | Client for `/api/v1/notice`, `/execute`, `/confirm-send`, `/undo` with `mock` (default) / `live` / `auto` modes |
| `mock-backend.mjs` | Offline MOCK_MODE replay mirroring `backend/recall` + `backend/executor` (generated rules block) |
| `offline-rules.mjs`, `gen-routines.mjs` | Source of the generated rules block + the generator (dev/test only, not shipped) |
| `keys.mjs` | ⌥ key map |
| `contract-validate.mjs` | Zero-dep JSON-schema subset validator for `contracts/schemas.json` |
| `pip-ui.mjs`, `pip.css` | DOM renderer: watch switch, half-cut mascot, slim pill, 3-part card |
| `pill-preview.html` | Demo page |
| `test_pill.mjs` | Tests |

## Tests
```bash
node --test desktop/test_pill.mjs
```
39 tests (+ 57 in `browser/test_notice.mjs`): state machine, watch default OFF, quiet watching, wave-off (Esc + ⌥←) per-case suppression, Confirm & Send gating, mid-run ask, Undo, alternatives, notes, stale results, every request/response validated against `contracts/schemas.json`, plus the #42 trust-layer tests (cards reproduced by the offline rules, paid / resend / dates, History, question pill, notes + Undo, repeat prompt, one accept key, `user_note`, voice, Routines view), plus an end-to-end run against the real `backend/api/server.py` (auto-skipped when `python3` is missing).
