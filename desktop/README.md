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
The page has a small demo console (INV-204, INV-118, P-104, "user typing") to trigger NoticeEvents.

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

**Keys** (only while Pip is visible, always with ⌥ except Esc): `⌥→` accept / yes / send · `⌥←`/`Esc` wave off (case is silenced for the rest of the session; in Confirm & Send it means *keep as draft*) · `⌥↑` details · `⌥↓` cycle alternative · `⌥Space` add a note (sent as `edited_values.operator_note`).

**Safety:** nothing is ever sent without an explicit Confirm & Send. Keyboard `⌥→` on the send prompt is ignored for the first 400 ms (no accidental double-press send). Turning watch OFF discards any in-flight result. Backend errors during Notice keep Pip silent.

## Files
| File | What |
|---|---|
| `pill-state.mjs` | Pure state machine + `pillView()` / `cardView()` view models (no DOM) |
| `api-client.mjs` | Client for `/api/v1/notice`, `/execute`, `/confirm-send`, `/undo` with `mock` (default) / `live` / `auto` modes |
| `mock-backend.mjs` | Offline MOCK_MODE replay mirroring `backend/recall` + `backend/executor` |
| `keys.mjs` | ⌥ key map |
| `contract-validate.mjs` | Zero-dep JSON-schema subset validator for `contracts/schemas.json` |
| `pip-ui.mjs`, `pip.css` | DOM renderer: watch switch, half-cut mascot, slim pill, 3-part card |
| `pill-preview.html` | Demo page |
| `test_pill.mjs` | Tests |

## Tests
```bash
node --test desktop/test_pill.mjs
```
22 tests: state machine, watch default OFF, quiet watching, wave-off (Esc + ⌥←) per-case suppression, Confirm & Send gating, mid-run ask, Undo, alternatives, notes, stale results, every request/response validated against `contracts/schemas.json`, plus an end-to-end run against the real `backend/api/server.py` (auto-skipped when `python3` is missing).
