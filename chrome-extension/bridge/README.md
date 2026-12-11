# Optional Chrome companion

Use the [standalone build](../README.md) to try the desk today. This adapter lets the desktop receiver in [#45](https://github.com/Bartuan3600/marble-make-it-exist/issues/45) present the only pill. There is no second desktop app here. Watch and the editable field stay in the Chrome tab. Chrome owns Save. All data is synthetic.

## Reproduce the checks

From the repository root, use Node 22.12+ and Python 3.10+ on PATH. The first three commands work without Chrome or Electron.

```sh
npm --prefix chrome-extension ci --prefer-offline
npm --prefix chrome-extension run build:paired
npm --prefix chrome-extension test
```

- The build outputs `chrome-extension/dist/paired` and `chrome-extension/dist/pip-paired.zip`. Only this variant requests `nativeMessaging`. It has no host permissions or automatic injection. The host manifest and launcher are separate machine-local files in `dist/`. Rebuild if you move the checkout or Node.
- The tests start the real Node host with a test client that speaks Chrome's length-prefixed stdio protocol. They exercise the receiver, a second connection, bad origin, replay across reconnects, edited approval and receipt. They do not register or start the host through Chrome.
- On Windows with Python Playwright and its full Chromium binary, run `npm --prefix chrome-extension run verify:paired`. See [the Windows prerequisites](../README.md#browser-verification-for-agents). Stop the manual demo launcher before running either browser test.

The browser test uses a hidden profile, the actual toolbar, the untouched practice desk and the [desktop overlay](../../desktop-shell/overlay.mjs) in a separate hidden harness. A test preload supplies Chrome mode. The shared overlay hides Watch, labels Review and Approve, and disables approval when the field is empty. The temporary test extension has a single authenticated loopback connection. The test also loads the packaged native variant to verify safe disconnection on a machine without a registered host. An intercepted synthetic page exercises the hosted demo URL without contacting the public site. These tests leave the registry and personal profiles alone. They do not establish that Chrome has launched the native host or that Electron has shown a pill.

On a checkout with #36, optionally run `npm --prefix demo-site ci --prefer-offline` and `npm --prefix demo-site run build`, then set `$env:PIP_TEST_DEMO_SITE='1'` in PowerShell before `verify:paired`. This additionally presents the built site locally at the eligible practice URL and exercises the packaged extension twice. It leaves the website files unchanged.

## Desktop main-process API

Only import the adapter on explicit opt-in when available. Resolve the module from a known local path in the checkout. The normal portable app can omit this directory. A missing file, unavailable session or rejected startup should keep standalone practice usable.

```js
const chrome = await require(modulePath).startBridge({
  onView(view) {
    // null invalidates the displayed Chrome action and hides the Chrome pill.
    // Otherwise paint the existing overlay with { revision, binding, state }.
    paintChromeView(view);
  },
  onActivity({ caseId, title, detail }) {
    recordLocalActivity({ caseId, title, detail });
  }
});

// From a trusted overlay event that captured both fields when painted.
const forwarded = chrome.act(action, painted.revision, painted.binding);
```

- `startBridge` defaults to `transport: "native"`. The receiver accepts one connected tab. A second link is rejected. Each live session owns one private session file. There is no automatic transport fallback.
- `onView` receives `null` or `{revision, binding, state}`. Pass `state` to the shared renderer. Modes are `offer`, `done`, `waved_off` and `error`. Keep the Simulated badge. On an offer, label Accept **Review** when `detailsOpen` is false and **Approve** when true. Disable approval unless `canApprove` is true. Omit the overlay Watch switch. Do not cover the field or take focus. Suppress the Electron desk's own proposal before painting a Chrome view.
- `chrome.act(action, revision, binding)` accepts `openDetails`, `toggleDetails`, `accept` and `waveOff`. Details and the first Accept open the preview. Only Accept on a valid review can approve. Consume one gesture once and ignore double clicks. A true return means forwarded. Only a verified tab receipt or a wave-off produces an Activity entry. No send, Undo, automatic retry or desktop execute call.
- Call `chrome.pause()` before returning to the Electron desk, hiding or minimizing. This drops the connection, clears the view and turns Watch off. Restore must wait for another explicit opt-in. Call `chrome.close()` on quit. It closes the listener and removes only its own session file.

### What binds an approval

1. A toolbar click enables the exact loopback practice URL. Watch starts off. Turning it on opens a private port from the top-frame isolated script. The worker checks the extension ID, document, active tab, URL and port name. The port is scoped to this document. The worker rechecks that exact tab before returning a click. It never enumerates browsing history or exports tab IDs.
2. The desktop issues a fresh random UUID per connection. Each view has a positive, strictly increasing revision within that connection. The opaque `binding` combines this connection and the synthetic case ID. The desktop must echo **both values from the original paint**. Never substitute the newest values for a delayed click. The bridge rejects a missing, consumed, old or mismatched pair. Reconnect can repeat revision 2 with a different binding. The #35 overlay uses a separate increasing UI sequence. Map each UI sequence to its original adapter pair in the main process. Discard that mapping on invalidation or a new paint.
3. The worker and tab independently check the session and revision. The tab also rechecks ownership, visible case, preview identity and exact field value. A field edit changes the revision. A reply edit immediately revokes the old review and publishes idle (`onView(null)`) before another offer. The protocol carries only synthetic case/field IDs, a validated date when applicable, validity, source and state metadata. The native host never receives reply or draft text. The overlay omits `evidence_quote` and points to the current reply in Chrome.
4. Approval consumes the review before clicking the native Save control. The tab checks the resulting status and receipt. Stale responses, a case change, a competing UI, tab change, navigation, disconnect or Watch off cannot revive the old approval.

## Native setup boundary

A real integrated run needs an opted-in Electron receiver and a host registration on a **disposable test machine**. The build never performs registration. Follow the [Chrome host registration guide](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging#native-messaging-host-location) for that test environment, using the generated `dist/org.marble.pip_practice.json` with its exact allowed extension origin. A separate profile alone does not isolate Windows registry changes. Do not register this on a personal machine.

The service worker opens only `org.marble.pip_practice`. Chrome launches the generated wrapper, which runs `bridge/host.cjs`. Its stdio messages are bounded, length-prefixed JSON. The host forwards validated views to one authenticated ephemeral listener on 127.0.0.1. In native mode this listener rejects browser origins. The desktop and host default to the same `chrome-extension/dist/bridge-session.json`. Keep this private and out of packages, web roots and logs. A custom absolute `sessionFile` requires the same path via `PIP_BRIDGE_SESSION` in the host environment. An existing file blocks startup. After a crash, confirm the prior receiver has exited before removing its stale file.

For a real check, follow the [source-only receiver setup](../../desktop-shell/CHROME-RECEIVER.md#native-end-to-end-check) and start `python -B chrome-extension/demo.py`. Load only `dist/paired` in the disposable browser and use the [practice desk](http://127.0.0.1:43170/docs/marble-reference/upstream/app/index.html). Activate the toolbar, switch on `.pip-watch` and wait for **Watch ON · Desktop**. Select INV-204, click `#pip-try-reply`, fill `#pip-practice-reply` and click `#pip-check-reply`. These controls and `#pip-reply-status` are inside the open shadow root of `#pip-reply-editor`. Playwright locators cross it directly.

Use the [two-date walkthrough](../README.md#build-and-run). Review and approve in the overlay, edit `#date` in Chrome, then verify one `#saveDate` click and one simulated Activity entry. Repeat with a changed reply, tab switch or disconnect during review and expect no late save. Record both revisions. Stop both apps and discard the test environment.

### Test transport only

For a hidden receiver integration test, pass `transport: "loopback"` and an absolute `sessionFile` under a fresh `chrome-extension/artifacts/bridge-<random>/session.json`. From `chrome-extension/`, run `node build.mjs --loopback-test artifacts/bridge-<random>/extension`. Load only this disposable extension for that test. It embeds the ephemeral capability in its worker and only allows the receiver's exact loopback port. The listener requires the matching extension origin and token. No ZIP is produced. Stop the receiver and remove that private directory after the run. The automated test handles this lifecycle in `tests/paired.py`.
