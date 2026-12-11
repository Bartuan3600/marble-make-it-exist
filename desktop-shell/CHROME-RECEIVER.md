# Chrome practice in the floating Pip pill (#45)

**Source builds only.** Start Pip normally for standalone practice. Watch starts off. The portable app has no Chrome menu item or adapter dependency. The source app loads the known sibling `chrome-extension/bridge/desktop.cjs` only when you check **Connect Chrome practice** in the tray. A missing adapter or an occupied session clears the check and leaves standalone practice available.

The check permits a connection for this run. It does not enable Watch. The paired extension owns the toolbar, the Watch switch and the editable field. It removes its browser pill before connecting. Its worker checks the exact active practice tab, document and URL. The desktop receives no tab list, screen content or draft text. Keep the two practice windows on the same display. The overlay uses the work area of the Electron desk's display and has no information about the browser's position.

## What an approval means

- The first Chrome view turns off the Electron desk controller. The existing non-focusable overlay hides during handoff and shows after it acknowledges the new paint. Only the overlay's own main frame can return an action.
- Main assigns a new desktop paint ID and keeps its exact Chrome revision and binding private. The renderer captures the ID on pointer-down. Edits replace the paint. An old press, duplicate click, earlier session or earlier case cannot approve the replacement.
- **Review** opens the preview. Edit in Chrome. **Approve** requires a valid review. A successful `act` only forwards the gesture. Chrome alone clicks Save and checks the receipt. Only the adapter's matching Activity callback records a simulated result or dismissal. There is no desktop executor call, send, retry or synthetic success on disconnect.
- A null view clears the offer and invalidates the action. The same listener can receive a new offer after an idle period or another explicit Watch connection. Returning to the Electron desk, showing it from the tray, hiding, minimizing or unchecking the menu item pauses and closes the adapter. Restore does not rearm it. Quit closes it too.
- **Undo is unavailable in Chrome.** The paired adapter has no Undo action or reversible receipt. A Chrome draft stays local. The standalone mock desk keeps its own Undo. Chrome uses click-to-review and the browser's Watch control, so the desk's hover shortcut and keyboard hints are omitted.

## Reproducible checks

From `desktop-shell`, run the required suite without opening any windows.

```powershell
npm ci --prefer-offline
npm test
```

The receiver fixtures include delayed clicks from offer 1 and review 2 after reconnecting with the same revisions and a different binding. The main harness runs the main module with in-memory Electron windows, tray and IPC. It exercises ownership, sender checks, pause, shutdown, late input, portable mode and standalone recovery. The existing service tests cover Python mock and offline replay.

Two additional checks are opt-in.

```powershell
npm run test:chrome-adapter
npm run test:chrome-overlay
```

- The adapter test uses the sibling adapter by default. Before integration, point `PIP_TEST_CHROME_ADAPTER` at the absolute path of a reviewed adapter's `desktop.cjs` for this test only. It passes a disposable session file under local ignored `artifacts/` and uses an ephemeral loopback port. A synthetic client replaces the browser and host. It checks rejection of a second connection, reconnect, an edited approval, an incorrect receipt, duplicate receipt, one Activity message, disconnection and desk recovery. No registration is involved.
- The overlay test needs Playwright Chromium Headless Shell. Set `PIP_TEST_HEADLESS_SHELL` to an existing Headless Shell executable if needed. It loads the real overlay and desk modules with test preloads in a temporary profile. It checks one pill, disabled approval, double clicks, a paint change during a press, the simulated Chrome badge, one clearable Activity row and Watch off on return. Simulated and verified desk receipt fixtures check the Watch tooltip and badge separately. It does not test native focus, window geometry or the verified executor.

### Combining with #46

Keep #46's mode-specific `record` and `interrupted` functions. Both drafts use the same `logActivity(title, detail)` helper. Keep the Chrome subscription next to the Activity list declaration. The Watch tooltip describes reply scope across modes because an idle paint does not distinguish an offline run from an opted-in browser run.

After both sets of test files are present, retain these scripts alongside the existing desktop scripts. The standalone #45 draft omits the #46 files and commands.

```json
{
  "test": "node --test test/service.test.mjs test/chrome-main.test.mjs test/chrome-receiver.test.mjs test/local-run.test.mjs",
  "test:chrome-adapter": "node --test test/chrome-adapter.test.mjs",
  "test:chrome-overlay": "node --test test/chrome-overlay.test.mjs",
  "test:local": "node --test test/local-browser.mjs"
}
```

### Local draft evidence

Desktop base `c7fedf5c0dc371bca1557d6e58f11ecf6a74cdab` (#35) plus the local #45 edits. The adapter check used the extension team's read-only `e8241af17ec38192f9175637ff0c59f45197b0a3`. The standalone #37 merge at `8e0ebbdf3acbfcf79af9fc3a486411067da470d6` did not contain the bridge.

The synthetic client reconnected at revision 1, reviewed at 2, changed the date to 2026-12-17 at 3 and received one forwarded approval for 3. The adapter rejected a receipt for the unedited value and accepted the matching simulated receipt at 4 once. The receiver recorded one Activity message. No real tab Save or Chrome-launched native host was exercised.

## Separate end-to-end check still required

1. Use a disposable test machine with the reviewed paired extension and its matching host already provisioned by the extension owner. A new profile alone does not isolate a Windows host registration. Record the exact desktop and extension commits, browser build and OS. Use a fresh browser profile with only the paired build.
2. From the repository root start the synthetic desk with `python -B chrome-extension/demo.py` and the desktop with `npm --prefix desktop-shell start`. Leave the practice window visible. Check **Connect Chrome practice** in the tray. Open [the local practice desk](http://127.0.0.1:43170/docs/marble-reference/upstream/app/index.html) in the disposable browser.
3. Activate the toolbar. Verify Watch starts off and there is no offer. Turn Watch on, read INV-204 and pause. Expect one native pill and no browser pill. Click **Review**. Check that the input remains accessible, edit the date to 2026-12-17 in Chrome and approve once. Check focus remains in Chrome, exactly one local Save, the edited status and the **Simulated** badge.
4. Focus the Electron desk and open Activity. Expect one INV-204 Chrome result with the edited date and a simulated label. Confirm that Chrome Watch turned off. Verify standalone practice still works and no Chrome action replayed.
5. Reconnect explicitly for each interruption. Switch tabs, change case, navigate, turn Watch off, disconnect, hide or minimize during review. Check that the old approval cannot save, that no old offer returns on restore and that no success is recorded. Try **Not now** on INV-118. Confirm one dismissal and no send. Quit both apps and discard the test environment.
