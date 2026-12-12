# Pip Practice for macOS

`Pip.app` is the shared Electron desktop shell from `desktop-shell/`, packaged the same way as the Windows folder (`desktop-shell/portable.mjs`): the Electron runtime plus an explicit allowlist of files in `Pip.app/Contents/Resources/app`. The packaged app runs the team's JS offline replay (`desktop/mock-backend.mjs`). At runtime it needs no Node, Python, Docker, dev server, login, API key or network.

## For judges

1. Extract `Pip-macOS-arm64.zip` (double-click in Finder). You get `Pip.app`. Optional: drag it to Applications.
2. Open `Pip.app`.
3. First launch only: the app is ad-hoc signed, not notarized, so macOS blocks it the first time when it came from the internet. To allow it:
   - macOS 15 or later: click Done in the warning, open System Settings > Privacy & Security, scroll to "Pip was blocked", click **Open Anyway**, then confirm.
   - macOS 14 or earlier: right-click (Control-click) `Pip.app` > Open > Open.

   Do not turn off Gatekeeper. These steps allow only this one app.
4. Choose **Set up Pip**, go through privacy and preferences, then the tutorial. Turn on Watch (bottom right, off by default), select **INV-204**, click **Read latest reply**, open Pip's offer, change the follow-up date in the desk, click **Run** once. The receipt is badged **Simulated** and shows your date. **Undo** restores the field. For **INV-118**, edit the reminder and choose **Keep draft**: there is no send path.
5. Quit with the menu bar icon > **Quit Pip**, or close the desk window.

The footer always reads `MOCK_MODE=true · Offline replay`. Every receipt is simulated. Nothing is sent, saved to a server or uploaded. Only setup completion and three Settings switches are stored, in `~/Library/Application Support/Pip Practice/pip-settings.json`.

Not included: no live Chrome watcher (the Chrome receiver is development-only and absent from the bundle), no Python or `worker.py`, no keys, tokens or `.env`, no tests, profiles, `node_modules` or Git data. The app icon is Electron's default (the repo has no app icon asset).

## Build (on a Mac)

```bash
cd desktop-shell && npm ci --prefer-offline && cd ..   # once: pinned Electron 45.7.0 + playwright-core
node desktop-macos/build.mjs                          # dist/Pip-darwin-<arch>/Pip.app, dist/Pip-macOS-<arch>.zip + .sha256
node desktop-macos/verify.mjs                         # allowlist logic + bundle, plist, arch, scan, signature, checksum
node desktop-macos/smoke.mjs                          # optional, opens windows and takes focus
```

`build.mjs` copies `Electron.app`, removes `default_app.asar`, renames the executable to `Pip` (this makes `app.isPackaged` true, so `main.cjs` uses the offline replay and never spawns `python3`), places the same allowlist as `portable.mjs` (imported from `desktop-shell/assets.mjs`; `verify.mjs` asserts both builders ship the same set), sets `Info.plist` (Pip, `dev.pip.practice`, version from `desktop-shell/package.json`), fails on any unexpected file, ad-hoc signs (`codesign --force --deep --sign -`) and zips with `ditto`. The ZIP has no extended attributes and fixed timestamps; two builds from the same commit gave the same SHA256.

`verify.mjs` is the issue's Verify command. On Linux CI it only checks the builder logic against a temporary fake `Electron.app` (no download, no network). On a Mac with a build in `dist/` it also checks the real bundle and ZIP and prints the checksum.

`smoke.mjs` extracts the ZIP into a fresh folder, checks the signature, launches the binary with only `HOME` and `PATH=/usr/bin:/bin` for 8 seconds, then drives the extracted app with playwright-core (same steps as `desktop-shell/test/app.test.mjs`). It uses throwaway profiles and deletes the folder afterwards.

## Recorded test (build Mac)

| Item | Result |
| --- | --- |
| Source commit | `b84622236288253abace5ddb020bb5cfa1180392` (main, worktree `issue/38`) |
| Mac | macOS 27.2.1 (26B131), Apple M5, arm64 |
| Archive | `Pip-macOS-arm64.zip`, 119,069,144 bytes, SHA256 `e13294dffc219c1b20b690b8352e6e5565cc3ef67c804b25b1d503bbb23c4b7a` |
| Signing | ad-hoc, `codesign --verify --deep --strict` passes; not notarized; `spctl -a` says rejected (expected) |
| `verify.mjs` | 11/11 with the build, 3/3 with `dist/` moved aside |
| Plain launch from fresh extract, `PATH=/usr/bin:/bin` | stays up 8 s, quits on SIGTERM; only Chromium `task_policy_set` log lines |
| Automated run of the extracted app | pass: packaged, `MOCK_MODE=true`, Offline replay label, setup, Watch off by default, INV-204 one notice + one pill, edited date 2026-12-17, one execute, Simulated badge with the date, Undo; INV-118 Keep draft (`confirmed:false`, no send button); no page errors |
| Gatekeeper prompt for a downloaded ZIP | not tested (a locally built ZIP has no quarantine flag) |
| Second Mac | not tested |

Still needs a person clicking on a Mac: Finder launch and the Gatekeeper prompt, menu bar icon show/hide, click-through outside the pill, focus changes, keyboard shortcuts, single instance, quit and relaunch.

## Known test limit

`smoke.mjs` needs the Pip window to keep focus. If you click into another app during the run, the shell hides the pill by design (`desktop-shell/main.cjs`, blur handler) and the driven steps time out. Run it again without touching the Mac.
