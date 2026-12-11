# Pip website (#57)

Static product site for Pip: a responsive homepage (“A little help with your next step”), a guided tutorial on the two synthetic invoices, searchable guides and honest download status. Soft Ambient variant 4 styling with the German Shepherd Pip (warm five-colour palette, no teal). Plain HTML, CSS and ES modules: no build step, no dependencies, no network requests after load, no login, no API key, no sends.

## Run

```sh
node website/serve.mjs          # http://127.0.0.1:4190/  (loopback only, serves only the site files)
```

Routes: `#/` home · `#/tutorial` · `#/docs` (`#/docs/<guide-id>` deep links) · `#/downloads`. Modules need http, so use the server instead of opening the file directly.

## Test

```sh
npm --prefix website test       # node --test: data parity with the shared mock, tutorial flow, search, downloads, routes, a11y, palette, server
npm --prefix website run verify # headless Chrome at 1280x800 and 390x844 (touch)
```

`verify` needs a local Chrome (`CHROME=/path` to override). It checks every route for errors and horizontal overflow, Tab/skip-link/Enter navigation, the tutorial (Watch OFF -> Ctrl Shift Space -> INV-204 Alt ↑ edit/save/Undo -> INV-118 Confirm & Send stays a draft), exactly one Pip pill, guide search, download destinations and off-site requests. Screenshots and `verify-report.json` go to `SCREENSHOT_DIR` (default `website/screenshots/`, git-ignored).

## Tutorial

- Mirrors the INV-204 / INV-118 data in `demo-site/` (#36). `test/data.test.mjs` checks it against `spikes/pip/agent/cases.json`, the reference desk and `desktop/mock-backend.mjs`. It does not embed or change `demo-site/`, and it renders only one Pip pill.
- Watch starts OFF. INV-204: review, change the follow-up date, Save, Undo. INV-118: editable draft, then Confirm & Send or Keep draft. Both keep a draft; this page has no mail transport.
- Shortcuts: Ctrl Shift Space (Watch), Alt ↑ (details), Esc (close / wave off / keep draft). Enter and Tab never approve.

## Downloads

No artifact or store listing is published yet, so no download button or checksum is shown. Each card shows its real status, file name and the repo command that builds it: Windows x64 `Pip-Practice-Windows-x64.zip` (unsigned preview, `npm run judge` in `desktop-shell/`, #35), Chrome `chrome-extension/dist/pip.zip` (load unpacked, #37), macOS tracked in #38. Add a checksum to `downloads.mjs` only after a release is approved and published. Keep binaries out of Git. Hosting is a separate decision.

## Files

`index.html` · `styles.css` · `mascot.css` / `mascot.mjs` (German Shepherd Pip copied from the soft-ambient desktop pill) · `app.mjs` (DOM) · `tutorial.mjs` (pure state machine) · `docs.mjs` · `downloads.mjs` · `router.mjs` · `data.mjs` · `serve.mjs` · `verify.mjs` · `test/`
