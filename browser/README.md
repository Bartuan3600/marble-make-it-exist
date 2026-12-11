# Browser-Only Notice Detector & Ghost-Text Overlay (`browser/`)

Owned by **Mert (`@mert-ayv`)** (Slice `S4`).

## Scope
When a task happens purely inside a browser tab (Marble Invoice Desk):
1. `notice.js` tracks reply visibility, `>= 600 ms` idle window, `user_typing === false`, and per-case wave-off suppression before calling `POST /api/v1/notice`.
2. `ghost-overlay.js` renders faded ghost-text values inside the real form fields (`followup-date` / `reminder-draft`) once the user opens Pip's offer, keeping inline edits synced for `POST /api/v1/execute`.

## Verify
```bash
node --test browser/test_notice.mjs
```
