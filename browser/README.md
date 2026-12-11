# Pip on the real Invoice Desk (`browser/`)

Issues #17 + #26 · owner on the board: `@Bartuan3600`.

One Watch switch, **one** mascot pill, one notice request per eligible read — directly on the Marble Invoice Desk,
no demo console needed. `mountPipBrowser()` reuses the browser notice detector and ghost session and paints them
with the desktop mascot UI (`desktop/pip-ui.mjs`, `desktop/pip.css`). Contract: `contracts/schemas.json` + `contracts/openapi.yaml`
(`/notice`, `/execute`, `/confirm-send`, `/undo`).

## Integration (handoff to #20)
The launcher only needs one module script. Pass the API location it already knows; Pip keeps it for every endpoint.

```html
<script type="module">
  import { mountPipBrowser } from "/browser/pip-browser.js";
  window.pip = mountPipBrowser({ baseUrl: "http://127.0.0.1:8000", mockMode: true });
</script>
```

- **CSS:** nothing to add. `mountPipBrowser` injects the ghost style and a `<link id="pip-desktop-css">` to `desktop/pip.css`
  (resolved next to the module, so it works from any page path as long as the repo root is served).
  Pass `cssHref: "/my/pip.css"` to override or `cssHref: false` if the page already links it.
- **Idempotent:** calling it twice on the same page returns the same instance (still one pill).
- **Options:** `baseUrl` (default `window.PIP_API_URL` or `http://127.0.0.1:8000`), `mockMode` (default true, or `window.PIP_MOCK_MODE = false`),
  `timeoutMs` (notice, 2.5 s), `actionTimeoutMs` (execute / confirm-send / undo, 60 s so slow live runs finish), `selectors`, `offerTtlMs`, `cooldownMs`, `watching`.
- **Left to #20:** launcher injection, the real executor, API and actually saving on the desk. Pip only writes values
  into the real fields and calls the API.

Working example (local, no keys):
```bash
python app/start_local.py   # API :8000 (MOCK_MODE=true) + static :3000
# open http://127.0.0.1:3000/docs/marble-reference/upstream/app/index.html and run in the console:
#   import("/browser/pip-browser.js").then(m => window.pip = m.mountPipBrowser({ baseUrl: "http://127.0.0.1:8000" }))
```

## Flow
| Step | What happens |
|---|---|
| Watch | Starts **OFF** (top-right switch). OFF = no API calls at all. |
| Notice | "Read latest reply" + >= 600 ms idle, not typing, not waved off, not in cooldown -> exactly one `POST /notice`. Results that arrive after typing, a case switch, Watch OFF or a re-read are dropped. |
| Offer | Mascot peeks, pill: `Follow up INV-204?  Run · Not now`. Nothing is written into the form yet. |
| Details (`⌥↑` / hover / mascot) | Card shows What · Why + the real reply quote · Source. Muted ghost values appear in the **real** fields (`#date`, `#body`); edit them inline. |
| Run (`⌥→`, button, or `Tab`/`Enter` while previewing) | One `POST /execute` with the edited values. Held keys / repeats never approve a second step. |
| INV-204 | `done` -> `Done · Undo` (only if the receipt has an `undo_token`). Undo restores the pre-run field values. |
| INV-118 | `awaiting_send_confirmation` -> `Confirm & Send · Keep draft`. `Esc` keeps the draft. Confirmation clicks and shortcuts are ignored for the first 400 ms. A sent message never shows Undo. |
| Wave off (`Esc`/`⌥←` on the offer) | That invoice stays quiet for the session. `Esc` while previewing only closes the preview. |

**Simulated vs. real:** a proposal from the offline fallback is executed locally (never sent to the API) and every
simulated outcome (local fallback or backend `mock_mode: true`) carries a visible **Simulated** badge.
An action that was submitted to the API and then times out / fails is shown as *outcome unknown* — it is never
replayed locally and never reported as success.

P-104 (mid-run ask) stays on the desktop preview: `/desktop/pill-preview.html`.

## Files
| File | Role |
|---|---|
| `notice.js` | Guard + clock-injectable notice detector. |
| `ghost-overlay.js` | Ghost values in the real fields, inline edits, accept / dismiss. |
| `api-client.js` | notice / execute / confirm-send / undo, labelled offline fallback, no replay after submit. |
| `pip-browser.js` | `mountPipBrowser()`: desk controller + desktop mascot UI. |
| `testing/` | Fake DOM / clock / schema validator (tests only). |

## Verify
```bash
node --test browser/test_notice.mjs desktop/test_pill.mjs
```
