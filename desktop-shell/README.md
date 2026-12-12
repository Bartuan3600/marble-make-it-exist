# Pip Practice for Windows

Pip opens a first-run guide and the team's two fictional invoices in Electron. Watch starts off. The default desk, tutorial and portable build use `MOCK_MODE=true`. No login, API key, browser extension, screen recording or external service is needed.

## For judges with a Windows x64 ZIP

Extract **all** of `Pip-Practice-Windows-x64.zip` to a local folder. Open `Pip-win32-x64\Pip.exe`. No developer tools, Docker, installation or internet connection are required. The app displays **Offline replay**. This internal prototype is unsigned. Follow your device's normal security rules.

## Start from source

From the repository root in PowerShell, run

```powershell
.\desktop-shell\Start-Pip.cmd
```

Source launch requires Node 22.12+ with npm (tested on Node 24), Python 3.11+ on PATH as `python` on Windows or `python3` on macOS, and a graphical session. First launch downloads Electron and test tooling if uncached. From an existing checkout run just the last line. The launcher never pulls Git changes. On macOS, try `cd desktop-shell && npm ci --prefer-offline && npm start`. macOS is unqualified.

## Try the simulation

1. Choose **Set up Pip**, review the privacy scope, pick hover or click-only preview, and start the tutorial. You can also skip to Home and replay setup in Settings.
2. In the focused desk, turn on the bottom-right Watch switch. Select **INV-204** and **Read latest reply**. Pause for at least 600 ms.
3. Click the Pip face or hover over the offer. Inspect the reply quote, change the follow-up date in the desk, and click **Run** once. Check the Simulated badge and edited date. **Undo** restores the pre-run field. The practice invoice stays open. Only the desk's own Save buttons change its in-memory status.
4. Try **INV-118** for an editable reminder and **Keep draft**. There is no send path. **Not now** silences that invoice for this session. A withdrawn or accepted offer has the shared 30-second cooldown.
5. Turn Watch off, switch invoices, reset the desk or leave practice to dismiss a pending offer. Activity holds up to 20 results in memory. Only setup completion and the three Settings preferences persist locally. Quit and reopen for a fresh practice session.
6. Hide to tray in Settings or use the tray icon. Hiding or minimizing turns Watch off. Choose **Show practice desk** and focus the desk to return. Close the main window or use **Quit Pip** to exit.

Desk shortcuts are local to the app. **Ctrl Shift Space** toggles Watch, **Alt ↑** opens or closes details, **Alt →** runs an offer, and **Esc** dismisses details, waves off a closed offer or keeps a draft. Use Option in place of Alt on macOS. Tab and Enter never approve automatically. Settings can disable shortcuts, hover preview or motion.

## Verify a local save from source

The optional browser path needs Google Chrome and Python Playwright. On opt-in, Pip checks Python installations on PATH in order. If the first one lacks Playwright, Pip checks the next one before opening a session. A project virtual environment works. On Windows, check an interpreter with `python -I -c "import playwright.sync_api"`. The runner launches the installed Chrome channel with a new disposable profile when you approve a save. The capability check alone cannot guarantee that Chrome will start.

1. Choose **Home → Use local browser**. Wait for the **Local browser** label. If the check fails, the desk stays on Home. Opening the normal practice desk always starts in simulation.
2. Turn Watch on, select **INV-204** and choose **Read latest reply**. Inspect the offer, change **2026-12-14** to **2026-12-17** and choose **Run** once. Only this date field is eligible. The browser runs on its own offline copy of the synthetic invoice.
3. Check that the invoice changes from **Open** with an empty date to **Follow-up on 2026-12-17**. Choose **Undo** while the receipt is visible (up to 30 seconds). Reopen INV-204 and check for **Open** with an empty date. Open **Activity** to review both verified results. Leaving this page ends the local session and restores your separate practice desk.
4. Closing the preview, choosing **Not now**, switching cases or turning Watch off invalidates the offer. An interrupted or unverified action can have an unknown outcome. Pip never retries it or substitutes a simulation. Return to Home to start a fresh copy.

### Isolated end-to-end checks

After `npm ci --prefer-offline`, run these opt-in checks from `desktop-shell`. Both use disposable profiles. Neither captures the OS desktop or attaches to a running browser.

- `npm run test:local` uses headless Chrome for the served desk and supplies the Electron bridge and overlay intents in the test. The first check exercises the live Pip assets, simulation and Undo with offline replay. The second uses the real Python browser executor and checks stale approvals, cancellation, one save, the reopened invoice, Activity and rejection of a second Undo. The text result includes the Git base revision, execution path and before/after values.
- `npm run test:electron` requires Windows x64. It launches the actual Electron main process, sandboxed desk, overlay and preloads on a new Windows desktop that is never activated. The test verifies each window's desktop and owner before display, checks native hit regions, and sends input directly to the test windows. It checks Watch, desk focus, the edited approval, one Save and Undo, reopening INV-204, Activity and session close. The test writes no screenshots and removes its temporary profile on exit.

## Agent verification

These default checks run without opening any app windows. They exercise the real loopback service, Python API and bundled replay using the shared controller and test DOM.

```powershell
cd desktop-shell
npm ci --prefer-offline
npm test
# optional Windows build, no launch
npm run portable
```

Only run these visible tests on a dedicated desktop. They open windows, take focus and use disposable profiles. Do not run these commands while someone is working on the computer.

```powershell
$env:PIP_TEST_PORTABLE = '1'
npm run test:desktop
npm run judge
.\dist\Pip-win32-x64\Pip.exe
```

The optional Chrome coexistence test uses an installed Chrome with a fresh temporary profile, no extensions and a synthetic page. Set `$env:PIP_TEST_CHROME = '1'` before `npm run test:desktop` to include it. It backgrounds the owned desk via native hide and inactive show while a response is delayed, then sends input to the Chrome page. A duplicate launch exercises the same restore handler as the tray menu. The native Windows region check queries only the test overlay's window handle. The screenshots in ignored `artifacts/` come only from the app's two synthetic renderers.

`npm run portable` builds an unsigned Windows folder locally. Keep **the entire folder** together. It needs no Python, npm or network at runtime. It uses the team's offline replay and cannot start the browser worker. Do not upload the build or test profiles.

`npm run judge` rebuilds, creates a ZIP in `dist/`, prints SHA256, extracts it to a new directory and runs the setup and edited-invoice exercise against that executable. Only the test driver needs developer tools. The app under test has a disposable profile and a System32-only PATH.

## Integration boundary

- The reviewed upstream practice HTML is loaded from the repo. Its script is served under a strict script policy. The case-pack picker is disabled and removed. Any change to that document requires a review of its inputs and an updated digest in `assets.mjs`.
- `mountPipBrowser({ui:false, cssHref:false})` owns detection, edits and approval. The existing overlay returns revision-checked intents. The desktop service accepts only desktop notices. Any Chrome-connected tab remains responsible for its own save and verification under #45.
- Electron adds separate desk and overlay credentials to the app's ephemeral `127.0.0.1` origin. Only the desk can request local capabilities. Source mode starts a separate in-memory `PipApp` over private stdio on opt-in. The worker checks `GET /api/v1/health` for browser capability, mock mode off and telemetry off. No provider keys, external URLs, send operation or Docker session are used. The packaged app uses `createMockBackend` only.
- The service binds one offer to the local session, INV-204 and a monotonically increasing notice revision. The renderer gets opaque references. Real proposal and Undo tokens stay in the service. Execution has a 90-second deadline, with a 95-second client limit. The worker reads `/api/v1/cancel` while execution is in progress. A late reply cannot revive a cancelled offer.
- The shared runner handles the only browser write. This opt-in uses #82's `browser_screen` path. Repeat suggestions stay advisory. The shell checks the run, mode, execution path, completed Save and on-screen verification steps, receipt and exact record. After Save and Undo the worker also reads `GET /api/v1/runs/{run_id}` privately. The stored run must match the response before the desk reflects it. Undo requires the same run, a consumed token and the exact previous session record. The runner closes the disposable page after execution, so Undo restores the session record and desk display. There is no second browser write.
- `npm run compat` verifies the origin, fetches only main, compares relevant files and runs the shared and shell tests when they match. On drift it prints a review list and exits. It never checks out, resets, rebases, pulls or overwrites local edits.

### Windows and macOS package boundary

Only source runs can load the local browser adapter and its separate worker. The stock Electron entry point selects offline replay for `app.isPackaged` or `--replay`. Keep the asset list in `assets.mjs`, including `desktop/pip-live.mjs`, when staging the desk. Offline practice requires no additional #46 package files. The source-only `--connect-chrome-practice` flag routes approvals back to the paired tab as described in [Chrome practice](CHROME-RECEIVER.md).

Bundling a Recall process alone does not enable local browser actions. To offer them in a future installer, the main process would need to supply an explicit `openBrowser()` capability backed by an owned bundled worker with Playwright and a compatible browser. That build would also need `local-run.mjs` and `local-client.mjs`. Keep the replay backend as the default and avoid using the source PATH lookup for packaged apps.

## Verify the shared main without this draft

In a separate clean checkout of main with Node 24 and Python 3.11+, run the following from the root. This is the baseline at `0b464c4102b4953d55f623bd030fb7a2d0a69327` including #20 and #26.

```powershell
$env:MOCK_MODE = 'true'
node --test browser/test_notice.mjs desktop/test_pill.mjs
python app/start_local.py --open
```

Stop the web launcher with Ctrl+C. The Windows desktop shell starts its own service and needs none of these ports.
