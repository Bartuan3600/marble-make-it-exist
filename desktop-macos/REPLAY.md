# Offline replay baseline for #38

The [standalone installer](README.md) is the default Mac build. This developer check preserves the smaller shared-shell baseline used to compare the desktop UI. It uses JS replay, has no Python or native Watch and produces no DMG. The M5 results below apply to Kai's original replay ZIP only.

On a Mac with the pinned shell dependencies, run the following from the repository root.

~~~sh
npm --prefix desktop-shell ci --prefer-offline
node desktop-macos/build-replay.mjs
node desktop-macos/verify-replay.mjs
~~~

The optional command `node desktop-macos/smoke.mjs` opens windows on the current desktop. Reserve it for an unused test session with no personal data. It requires the replay ZIP. Use the main guide's native checks for the standalone DMG.

## Original #104 test on the replay build

| Item | Result |
| --- | --- |
| Source commit | `b84622236288253abace5ddb020bb5cfa1180392` (main, worktree `issue/38`) |
| Mac | macOS 27.2.1 (26B131), Apple M5, arm64 |
| Archive | `Pip-macOS-arm64.zip`, 119,069,144 bytes, SHA256 `e13294dffc219c1b20b690b8352e6e5565cc3ef67c804b25b1d503bbb23c4b7a` |
| Signing | ad-hoc, `codesign --verify --deep --strict` passes; not notarized; `spctl -a` says rejected (expected) |
| `verify.mjs` at 8671747 | 11/11 with the build, 3/3 with `dist/` moved aside |
| Plain launch from fresh extract, `PATH=/usr/bin:/bin` | stays up 8 s, quits on SIGTERM; only Chromium `task_policy_set` log lines |
| Automated run of the extracted app | pass: packaged, `MOCK_MODE=true`, Offline replay label, setup, Watch off by default, INV-204 one notice + one pill, edited date 2026-12-17, one execute, Simulated badge with the date, Undo; INV-118 Keep draft (`confirmed:false`, no send button); no page errors |
| Gatekeeper prompt for a downloaded ZIP | not tested (a locally built ZIP has no quarantine flag) |
| Second Mac | not tested |

Still needs a person clicking on a Mac: Finder launch and the Gatekeeper prompt, menu bar icon show/hide, click-through outside the pill, focus changes, keyboard shortcuts, single instance, quit and relaunch.

## Known test limit

`smoke.mjs` needs the Pip window to keep focus. If you click into another app during the run, the shell hides the pill by design (`desktop-shell/main.cjs`, blur handler) and the driven steps time out. Run it again without touching the Mac.
