# Pip Practice for Windows

Pip opens a first-run guide and the team's two fictional invoices in Electron. Watch starts off. No login, API key, browser extension, screen recording or external service is needed. This build forces `MOCK_MODE=true`.

## For judges with a Windows x64 ZIP

Extract **all** of `Pip-Practice-Windows-x64.zip` to a local folder. Open `Pip-win32-x64\Pip.exe`. No developer tools, Docker, installation or internet connection are required. The app displays **Offline replay**. This internal prototype is unsigned. Follow your device's normal security rules.

## Get the desktop branch

From a clean location with private repo access, use PowerShell. Until the draft merges, the shell lives on `issue/32`. To test the underlying surfaces on main without the shell, see the last section.

```powershell
git clone --branch issue/32 --single-branch https://github.com/Bartuan3600/marble-make-it-exist.git pip-desktop-test
cd pip-desktop-test
.\desktop-shell\Start-Pip.cmd
```

Source launch requires Node 22.12+ with npm (tested on Node 24), Python 3.11+ on PATH as `python` on Windows or `python3` on macOS, and a graphical session. First launch downloads Electron and test tooling if uncached. From an existing checkout run just the last line. The launcher never pulls Git changes. On macOS, try `cd desktop-shell && npm ci --prefer-offline && npm start`. macOS is unqualified.

## Try it

1. Choose **Set up Pip**, review the privacy scope, pick hover or click-only preview, and start the tutorial. You can also skip to Home and replay setup in Settings.
2. In the focused desk, turn on the bottom-right Watch switch. Select **INV-204** and **Read latest reply**. Pause for at least 600 ms.
3. Click the green face or hover over the offer. Inspect the reply quote, change the follow-up date in the desk, and click **Run** once. Check the Simulated badge and edited date. **Undo** restores the pre-run field. The practice invoice stays open. Only the desk's own Save buttons change its in-memory status.
4. Try **INV-118** for an editable reminder and **Keep draft**. There is no send path. **Not now** silences that invoice for this session. A withdrawn or accepted offer has the shared 30-second cooldown.
5. Turn Watch off, switch invoices, reset the desk or leave practice to dismiss a pending offer. Activity holds up to 20 results in memory. Only setup completion and the three Settings preferences persist locally. Quit and reopen for a fresh practice session.
6. Hide to tray in Settings or use the tray icon. Hiding or minimizing turns Watch off. Choose **Show practice desk** and focus the desk to return. Close the main window or use **Quit Pip** to exit.

Desk shortcuts are local to the app. **Ctrl Shift Space** toggles Watch, **Alt ↑** opens or closes details, **Alt →** runs an offer, and **Esc** dismisses details, waves off a closed offer or keeps a draft. Use Option in place of Alt on macOS. Tab and Enter never approve automatically. Settings can disable shortcuts, hover preview or motion.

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

`npm run portable` builds an unsigned Windows folder locally. Keep **the entire folder** together. It needs no Python, npm or network at runtime. It uses the team's offline replay. Development launch uses the Python application with a temporary in-memory store. All receipts are simulated. Do not upload the build or test profiles.

`npm run judge` rebuilds, creates a ZIP in `dist/`, prints SHA256, extracts it to a new directory and runs the setup and edited-invoice exercise against that executable. Only the test driver needs developer tools. The app under test has a disposable profile and a System32-only PATH.

## Integration boundary

- The reviewed upstream practice HTML is loaded from the repo. Its script is served under a strict script policy. The case-pack picker is disabled and removed. Any change to that document requires a review of its inputs and an updated digest in `assets.mjs`.
- From main `9c8afb99d489619214b5eb028cf67478e47a658a` (#26), `mountPipBrowser({ui:false, cssHref:false})` owns the notice detector, fields, state and API calls. Only the native overlay calls `mountPip`. It reuses the shared CSS. Revision-checked intents return to that same controller. The adapter marks notices as desktop and requests as mock. There is no second launcher injection, global keyboard listener or desktop capture.
- A per-launch, authenticated loopback listener serves only listed assets and four checked routes. The two sandboxed renderers have different capabilities. The development adapter calls the team's `PipApp.handle` over private stdio with a minimal environment. Packaged mode calls the team's `createMockBackend`. No client-side retry or send confirmation is allowed.
- With #20 on main, the Python adapter uses the shared proposal registry, approval checks and reversible mock executor. The shell never injects the web launcher, attaches to existing browser sessions, starts Docker or chooses the real execution modes. On the draft's earlier base the same adapter calls the original mock API.
- `npm run compat` verifies the origin, fetches only main, compares relevant files and runs the shared and shell tests when they match. On drift it prints a review list and exits. It never checks out, resets, rebases, pulls or overwrites local edits.

## Verify the shared main without this draft

In a separate clean checkout of main with Node 24 and Python 3.11+, run the following from the root. This is the baseline at `0b464c4102b4953d55f623bd030fb7a2d0a69327` including #20 and #26.

```powershell
$env:MOCK_MODE = 'true'
node --test browser/test_notice.mjs desktop/test_pill.mjs
python app/start_local.py --open
```

Stop the web launcher with Ctrl+C. The Windows desktop shell starts its own service and needs none of these ports.

To check the draft against newer main without touching existing checkouts, start in a new directory. This copies only the draft's desktop folder into a fresh main clone.

```powershell
git clone https://github.com/Bartuan3600/marble-make-it-exist.git pip-main-desktop-test
cd pip-main-desktop-test
git restore --source origin/issue/32 -- desktop-shell
cd desktop-shell
npm ci --prefer-offline
npm run compat
```
