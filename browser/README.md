# Browser-Only Notice Detector & Ghost-Text Overlay (`browser/`)

Issue #17 · Slice `S4` · owner on the board: `@Bartuan3600` (reassigned from Mert).

Dependency-free ES modules for the Marble Invoice Desk. Contract: `contracts/schemas.json` (`NoticeEvent`, `Proposal.ghost_fields`, `ExecutionRequest`, `ExecutionReceipt`) and `contracts/openapi.yaml` (`POST /api/v1/notice`, `POST /api/v1/execute`).

## Files
| File | Role |
|---|---|
| `notice.js` | Pure guard (`shouldSendNotice`), `buildNoticeEvent`, and a clock-injectable `createNoticeDetector` state machine. |
| `ghost-overlay.js` | `createGhostSession`: muted ghost values written into the **real** fields, inline-edit tracking, accept / dismiss. |
| `api-client.js` | `createPipClient` for notice + execute with timeout and a labelled offline mock fallback. |
| `pip-browser.js` | `mountPipBrowser()`: wires DOM events, quiet pill + preview card, keyboard controls. |
| `testing/` | Fake DOM / clock / mini schema validator used only by the tests. |

## Use (in the desk page)
```html
<script type="module">
  import { mountPipBrowser } from "/browser/pip-browser.js";
  mountPipBrowser();   // watching starts OFF - toggle "Pip watching" in the small pill (or pass { watching: true })
</script>
```
Options: `baseUrl` (default `http://127.0.0.1:8000`, or `window.PIP_API_URL`), `mockMode` (default `true`, or `window.PIP_MOCK_MODE = false`), `selectors`, `offerTtlMs`, `cooldownMs`.

## Behaviour
**Notice** fires once per "Read latest reply" click, only if watching is ON, the reply is visible, the user was idle for **>= 600 ms**, was **not typing** (keystroke within the last 1 s), the invoice was **not waved off** this session, is **not in cooldown** (30 s after an offer faded/was withdrawn or was accepted) and no offer is already open. Any activity restarts the idle window; typing cancels it.

**Ask** shows only a quiet pill (`Proposal.pill_text`). Nothing is written into the form until the user opens it.

| State | Keys | Effect |
|---|---|---|
| pill shown | `⌥↑` / click | open: muted ghost values appear in the real fields (collapsed `<details>` panels are opened) |
| pill shown | `Esc` / `⌥←` | **wave-off**: this invoice is never noticed again this session (sent as `waved_off_cases`) |
| ghost open | `Tab` / `Enter` (`⌘/Ctrl+Enter` in the draft textarea) | **accept**: ghost values (plus inline edits) are committed and sent to `POST /api/v1/execute` as `edited_values` |
| ghost open | `Esc` | **dismiss**: ghost values removed, pill stays |
| ghost open | `⌥←` | **wave-off** |
| pill shown | typing / switching invoice / 15 s ignored | offer withdrawn + cooldown |

Ghost field mapping: `followup-date` -> `#date`, `reminder-draft` -> `#body` (also `[data-pip-field="<field_id>"]` / `#<field_id>`). A field the user already filled is never overwritten; the first inline edit turns a ghost into the user's own value, which overrides the ghost in `edited_values` for that invoice only.

**MOCK_MODE / offline:** if the backend is unreachable, times out or returns an invalid payload, the client uses a deterministic local mock (`source: "mock-fallback"`, receipt marked `[offline mock]`). With `mockMode: false` it degrades to `stay_silent` / a `failed` receipt instead. Pip never sends email: `draft_reminder` receipts surface the backend's Confirm & Send gate text.

## Verify
```bash
node --test browser/test_notice.mjs
```
