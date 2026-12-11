# Chrome practice in the floating Pip pill (#45)

**Source builds only.** Start Pip normally for standalone practice. Watch starts off. The portable app has no Chrome menu item or adapter dependency. To opt in, check **Connect Chrome practice** in the tray or start the source app with `--connect-chrome-practice`. Both use the same local `chrome-extension/bridge/desktop.cjs`. A missing adapter or an occupied session clears the check and leaves standalone practice available.

The check permits a connection for this run. It does not enable Watch. The paired extension owns the toolbar, the Watch switch and the editable field. It removes its browser pill before connecting. Its worker checks the exact active practice tab, document and URL. The desktop receives no tab list, screen content or draft text. Keep the two practice windows on the same display. The overlay uses the work area of the Electron desk's display and has no information about the browser's position.

## What an approval means

- The first Chrome view turns off the Electron desk controller. The existing non-focusable overlay hides during handoff and shows after it acknowledges the new paint. Only the overlay's own main frame can return an action.
- Main assigns a new desktop paint ID and keeps its exact Chrome revision and binding private. The renderer captures the ID on pointer-down. Edits replace the paint. An old press, duplicate click, earlier session or earlier case cannot approve the replacement.
- Check the current reply in the Chrome tab. Electron discards any legacy fixture quote and explanation, even on a known invoice. The paired adapter can omit both. Changing the reply invalidates the review. Check the revised reply and review again. Changing just the proposed field updates the review in place.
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
- The overlay tests need Playwright Chromium Headless Shell. Set `PIP_TEST_HEADLESS_SHELL` to an existing Headless Shell executable if needed. They load the real overlay and desk modules with test preloads in a temporary profile. They check one pill, disabled approval, double clicks, a paint change during a press, the simulated Chrome badge, one clearable Activity row and Watch off on return. Simulated and verified desk receipt fixtures check the Watch tooltip and badge separately.
- For both desk and Chrome, the renderer tests compare the rectangles sent to Electron with the visible controls at rest. They check that the spring animation leaves those rectangles stable, offscreen edges are clipped, hidden controls drop out and text has at least 4.5:1 contrast. These checks do not exercise native window shaping, focus or the verified executor.

### Combining with #46

Keep #46's desk and tray titles, mode-specific `record` and `interrupted` functions. Both drafts use the same `logActivity(title, detail)` helper. Keep the Chrome subscription next to the Activity list declaration. The Watch tooltip describes reply scope across modes because an idle paint does not distinguish an offline run from an opted-in browser run.

After both sets of test files are present, retain these scripts alongside the existing desktop scripts. The standalone #45 draft omits the #46 files and commands.

```json
{
  "test": "node --test test/service.test.mjs test/chrome-main.test.mjs test/chrome-receiver.test.mjs test/local-run.test.mjs",
  "test:chrome-adapter": "node --test test/chrome-adapter.test.mjs",
  "test:chrome-overlay": "node --test test/chrome-overlay.test.mjs",
  "test:local": "node --test test/local-browser.mjs",
  "test:electron": "python -I -S -B test/hidden-desktop.py"
}
```

### Adapter and receiver checks

The original desktop base was `c7fedf5` (#35). The standalone #37 merge did not contain the bridge. The paired adapter originated at `e8241af`. After #62 positioned the centered pill row, the overlay now follows the complete offset parent chain when calculating native hit regions.

The synthetic client reconnected at revision 1, reviewed at 2 and invalidated the review at 3. A replacement offer and review arrived at 4 and 5. The client changed the date to 2026-12-17 at 6 and received one forwarded approval for 6. The adapter rejected a receipt for the unedited value and accepted the matching simulated receipt at 7 once. The receiver recorded one Activity message. This check uses synthetic dates and receipts. It does not exercise reply interpretation, a real tab Save or a Chrome-launched native host.

## Native end-to-end check

1. Use a disposable test machine with the reviewed paired extension and its matching host already provisioned by the extension owner. A new profile alone does not isolate a Windows host registration. Record the exact desktop and extension commits, browser build and OS. Use a fresh browser profile with only the paired build.
2. From the repository root start the synthetic desk with `python -B chrome-extension/demo.py` and the desktop with `npm --prefix desktop-shell start`. Check **Connect Chrome practice** in the tray or use the isolated launch below. Leave the Electron desk visible and bring [the local practice desk](http://127.0.0.1:43170/docs/marble-reference/upstream/app/index.html) to the front in the disposable browser.
3. Activate the toolbar. Verify Watch starts off and there is no offer. Turn Watch on, select INV-204 and enter a new synthetic reply with a specific payment date using the paired reply editor. Check the reply. Expect one native pill and no browser pill. Click **Review**. The card should show the proposed date without quoting the old fixture. Change the reply to a different date. Confirm the old approval is unusable, check the reply and review the new proposal. Edit the proposed field to 2026-12-17 in Chrome and approve once. Check focus remains in Chrome, exactly one local Save, the edited status and the **Simulated** badge.
4. Focus the Electron desk and open Activity. Expect one INV-204 Chrome result with the edited date and a simulated label. Confirm that Chrome Watch turned off. Verify standalone practice still works and no Chrome action replayed.
5. Reconnect explicitly for each interruption. Switch tabs, change case, navigate, turn Watch off, disconnect, hide or minimize during review. Check that the old approval cannot save, that no old offer returns on restore and that no success is recorded. Try **Not now** on INV-118. Confirm one dismissal and no send. Quit both apps and discard the test environment.

### Isolated Linux launch and selectors

On a private X display with a window manager, use an empty disposable directory for `PIP_TEST_PROFILE`. From the combined checkout root, launch the source Electron binary directly. The optional `--replay` switch only affects the Electron practice backend.

```sh
desktop-shell/node_modules/.bin/electron "$PWD/desktop-shell" --replay --connect-chrome-practice --user-data-dir="${PIP_TEST_PROFILE:?Set a disposable profile directory}"
```

Wait for `chrome-extension/dist/bridge-session.json` before connecting the tab. Keep the session file private. The switch applies to the first process launch only. A second instance shows the desk and disarms the connection.

| Surface | Checks |
| --- | --- |
| Chrome paired editor | Wait for `.pip-watch` to say “Watch ON · Desktop”. Select INV-204 in `#queue`. Use `#pip-try-reply`, `#pip-practice-reply` and `#pip-check-reply`. Inspect `#date`, `#saveDate`, `#status` and `#notice`. |
| Electron `/overlay.html` | Check `body.chrome .pip-dock[data-mode=offer]` and one visible `.pip-pill`. Click `[data-action=accept]` as **Review**, then **Approve** after inspecting `.pip-card .what`. Use real pointer clicks. Scripted DOM clicks are ignored. Check `.pip-badge`. |
| Electron `/desk.html` | Choose **Skip to home** if necessary, open `nav [data-go=history]` and check `#runs .row`. |
