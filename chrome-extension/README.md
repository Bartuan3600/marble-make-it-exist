# Pip for the Marble practice desk

Pip adds one bottom-edge mascot and a Watch switch to an **unchanged** Invoice Desk. Only the two built-in synthetic invoices are supported. Nothing is installed automatically. Approval clicks the desk's native Save button and checks the local receipt. No mail, remote execution, real accounts, background site access or sending.

The default build works on its own. The [optional desktop companion](bridge/README.md) keeps Watch and inline edits in Chrome, with one pill for approval in the desktop app. The Electron receiver is tracked separately in #45. Both packages have the same extension ID. Use just one build in a disposable profile.

## Build and run

Use an isolated checkout of this PR or a main revision containing `chrome-extension/`. Run from the repository root with Node 22.12+ and Python 3.10+ (`python` on PATH).

```sh
npm --prefix chrome-extension ci --prefer-offline
npm --prefix chrome-extension run build
npm --prefix chrome-extension test
python -B chrome-extension/demo.py
```

The launcher binds only 127.0.0.1. It serves the original desk bytes and starts the repo's mock API with telemetry keys removed and an in-memory store. Stop with Ctrl+C. For another port pair, set `PIP_DESK_PORT` and `PIP_API_PORT` to two unused local ports before **both** build and launch. Reload the extension after rebuilding.

1. In a disposable Chromium profile, open `chrome://extensions`, turn on Developer mode, click **Load unpacked** and select `chrome-extension/dist/unpacked`. Pin Pip. The equivalent local archive is `chrome-extension/dist/pip.zip`. Extract it before loading.
2. Open [the practice desk](http://127.0.0.1:43170/docs/marble-reference/upstream/app/index.html). It starts without Pip. Click the toolbar icon. **Watch starts OFF**. Repeating the click keeps the existing switch. On unsupported pages, check the toolbar tooltip.
3. Switch Watch on. Open **INV-204** and **Read latest reply**, then pause for at least 600 ms. **Review** or Alt+↑ opens the real date field. Change it to December 17, 2026. **Approve** once. Check the desk shows `Follow-up on 2026-12-17` and `Saved locally.`
4. Pause for a second after typing. Open **INV-118**, read the reply and press **Esc** or **Not now**. Reopen this case and read again. It stays quiet for this document. Reload, activate again and review INV-118 to try editing a draft instead. Approval only saves a draft.
5. Turn Watch off to cancel. Unedited suggestions disappear, your own text stays. Reloading clears desk state, activation and dismissals.

## Browser verification for agents

The native toolbar test needs Windows, PowerShell, Python Playwright, and a compatible full Playwright Chromium build. It creates a new hidden test profile, pins Pip in it, locates that profile's toolbar through Windows UI Automation and directs a click only to that window. It never uses the foreground browser, a personal profile or global keyboard/mouse input. It stops both test servers and deletes the temporary profile. Stop the manual launcher before starting. Use the same port settings as your build.

```powershell
# In an isolated Python environment with python on PATH, if needed
python -m pip install playwright
python -m playwright install chromium
# Optional for an existing full Chromium binary
# $env:PIP_CHROMIUM = 'C:\path\to\playwright-chromium\chrome.exe'
npm --prefix chrome-extension ci --prefer-offline
npm --prefix chrome-extension run verify
```

The test checks ZIP parity, original HTML, actual toolbar activation twice, no work with Watch off, one notice, double-clicking Review without approval, a double-click plus keyboard retry yielding exactly one save, inline editing, wave-off, typing, switching, stale replies after dismissal or disabling, draft-only approval, unsupported URLs and an unreachable API. Screenshots stay in ignored `chrome-extension/artifacts/`.

Two separate coexistence checks exercise the synthetic `demo-site` marker and a late mount of the team's real `mountPipBrowser()` from #26. The latter uses the current checkout's modules served only to the fixture via Playwright. Neither check requires the demo-site branch.

To try the team's #20 launcher instead, use a clean checkout containing both changes. Set `MOCK_MODE=true`, `PORT_OFFSET=0`, `WEB_PORT=43170` and `API_PORT=43171` in the same shell and run `python app/start_local.py` instead of `demo.py`. Open the exact original desk URL above. The launcher home page already has its own Pip and is outside the extension allowlist.

## Integration boundary

- The standalone build uses only `activeTab` and `scripting`. The desktop companion adds `nativeMessaging`. Both workers check the exact URL before injection. Their CSP prohibits network requests. The isolated tab script checks the URL and top frame again and uses the desk origin allowed by #20. The build fixes the loopback destination. Requests omit credentials and reject redirects.
- The isolated script checks `GET /api/v1/health` for mock mode with telemetry disabled. Only then can it POST the allowlisted synthetic notice to `/api/v1/notice`. A missing service uses the shared **Offline mock**. An incompatible health response uses **Local fallback**. A silent, wrong-case or mismatched proposal is discarded. Every offer carries the shared **Simulated** badge.
- The extension never calls execute, confirm-send or undo. It saves in the current tab only, without retry. A simulated executor receipt cannot prove a browser save. The desk has no undo endpoint. Its Reset button resets all local records.
- `src/desk.js` isolates the app's selectors, reply snapshots, preview, commit and receipt checks. A future adapter needs its own explicit URL and data allowlist in `src/config.js` and approval tests. Keep decision logic in the shared API or shared mock.
- The build allows only named local imports from `browser/`, `desktop/` and `contracts/`. It bundles the detector, ghost edits, schema validation and desktop renderer into local JS. The extension claims `data-pip-surface="extension"` and yields to existing owners or late team UI. The dedicated launcher serves the original fixture even if another launcher later loads Pip itself.
- After updating main, rerun the build and verification above, then `node --test browser/test_notice.mjs desktop/test_pill.mjs` and `./scripts/check.sh`. Keep generated files, profiles, installed dependencies and screenshots out of commits.
