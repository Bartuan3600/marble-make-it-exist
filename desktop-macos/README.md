# Pip for macOS

This folder builds the offline desktop prototype for Intel (`x64`) and Apple silicon (`arm64`). Each app carries its own Electron, CPython, Recall, playbooks, watcher and tutorial. Users need macOS 13 or later. They need no terminal, system Python, Node, package manager, account, API key or external service.

## Build inputs

Run commands from the repository root with Node 24 and Python 3.9 or later (`python3` on Mac, `python` on Windows). Use a clean checkout or an exact source archive. In a checkout, the build reads HEAD and rejects a conflicting SHA. In an archive without Git metadata, set `SHA` to its full, independently verified source commit and pass `--source-sha "$SHA"`. The recorded SHA identifies the supplied source. The build does not authenticate the provenance of an arbitrary source directory.

[The pins](pins.json) give the official Electron 45.7.0 and Astral python-build-standalone CPython 3.13.18 release URLs, filenames, upstream checksum lists and SHA-256 values for each chip. For a fully offline build, put the two matching archives below in `desktop-macos/build/cache/`.

| Target | Electron | Python |
| --- | --- | --- |
| Intel | `electron-v45.7.0-darwin-x64.zip` | `cpython-3.13.18+20261211-x86_64-apple-darwin-pgo+lto-full.tar.zst` |
| Apple silicon | `electron-v45.7.0-darwin-arm64.zip` | `cpython-3.13.18+20261211-aarch64-apple-darwin-pgo+lto-full.tar.zst` |

Every build checks the archive hashes. With `--offline`, missing archives fail locally and cached checksum lists are also checked when present. To populate an empty cache on a connected build machine, omit `--offline` once. The builder checks both upstream checksum lists against their pins before using the downloads. It preserves Electron, Chromium, Python and bundled library notices under `Pip.app/Contents/Resources/Licenses/`. The full Python archive supplies third-party notices that the smaller install-only archive omits.

The source is the merged #35 shell, current onboarding, Insights, Routine Builder, shared controller, backend and synthetic upstream desk. Only allowlisted files enter the app. Integration changes apply to the staged copy. To compare against the [#38 replay baseline](REPLAY.md), pass `--base /path/to/Pip.app` to both build and verify. The shared UI under `Contents/Resources/app/` must match this checkout after line ending normalization. No launchers, runtimes or user data are imported from that app.

## Offline verification and native DMG

For an Intel Mac, run the following in a native terminal. On Apple silicon use `ARCH=arm64`. Set `SHA` as described above for an exported archive.

```sh
set -e
SHA=$(git rev-parse HEAD)  # For an archive replace this line with SHA=<full commit>
ARCH=x64
node desktop-macos/build.mjs --arch "$ARCH" --offline --source-sha "$SHA"
node desktop-macos/verify.mjs --arch "$ARCH" --source-sha "$SHA"
python3 -I -B desktop-macos/test_bundle.py "$ARCH"
python3 -I -B desktop-macos/native.py --arch "$ARCH" --source-sha "$SHA" --dmg
```

The first three commands also work on Windows and other build hosts. The ZIP preserves framework links and executable modes on every host. Static validation checks the source manifest, ZIP paths, CRCs, SHA-256, native architectures, dynamic library references, plists, links, license files and exclusions. The packaging tests use the real ZIP and simulated Apple tools. A standalone `node desktop-macos/verify.mjs` in a checkout checks the staged UI, authenticated desk, real offline Recall via the host Python, replay and privacy controls. It also checks the host architecture's ZIP when present. Rebuild stale ZIPs after changing source.

The final command requires a matching native Mac outside Rosetta. It validates the ZIP and source, extracts with `ditto`, ad-hoc signs nested code inside out, checks the seal and runs a windowless smoke with a temporary home and system-only PATH. The bundled Python must report offline health. Electron must run an authenticated INV-204 offer for December 14, one simulated approval edited to December 17, and Undo. The smoke exits before creating a window, tray or permission check. The DMG is verified, mounted read-only without Finder, checked against the sealed tree, copied to a fresh directory, checked and smoke-tested again, then detached. Omit `--dmg` for the native app checks alone.

Outputs under `desktop-macos/dist/<arch>/` include the unsealed transport ZIP `Pip-macOS.app.zip`, the ad-hoc app in `verified-*/Pip.app`, `Pip-macOS-<arch>.dmg` and SHA-256 sidecars for the archives. The DMG contains an Applications link and installation instructions. Build cache, artifacts and output stay ignored.

### Apple silicon DMG on an Intel Mac

With the Apple silicon inputs and the same verified `SHA`, run the following on the Intel Mac.

```sh
set -e
node desktop-macos/build.mjs --arch arm64 --offline --source-sha "$SHA"
node desktop-macos/verify.mjs --arch arm64 --source-sha "$SHA"
python3 -I -B desktop-macos/test_bundle.py arm64
python3 -I -B desktop-macos/native.py --arch arm64 --source-sha "$SHA" --dmg --package-only
```

**Package only. The target app has not been launch-tested.** This explicit mode requires a Mac with a different chip and `--dmg`. It preserves the static checks, local sealing, image verification, hidden read-only mount, fresh copy comparisons and detach. Neither app copy nor any target executable runs. Output is `desktop-macos/dist/arm64/Pip-macOS-arm64-package-only.dmg` with a checksum and a `package-only-*/Pip.app` directory. The console and install note identify the limitation. Run the normal flow on an Apple silicon Mac for launch evidence. For an Intel package on Apple silicon, substitute `x64`.

All signatures are local ad-hoc only. No command changes system protections, removes quarantine, uses a signing identity, notarizes or uploads. Gatekeeper can block distribution. Native Finder launch, interactive tray and overlay behavior, real permission transitions, and installation on a second clean Mac require separate QA.

## Optional headless UI test

Use an installed Chromium headless shell and the Playwright dependency from the shell lockfile. The test can reuse `desktop-shell/node_modules`. Alternatively copy `desktop-shell/package.json` and `desktop-shell/package-lock.json` to `desktop-macos/build/tools/` and run `npm ci --prefer-offline --ignore-scripts --no-audit --no-fund` there. This optional preparation may need a populated npm cache or network. No test dependency ships.

```sh
PIP_HEADLESS_SHELL=/path/to/chrome-headless-shell node desktop-macos/verify.mjs --arch "$ARCH" --source-sha "$SHA" --ui
```

A fresh headless context uses synthetic inputs and mocked native bridges with the staged local service. It checks onboarding, permission state, Insights, Builder export, tutorial, edited receipt, Undo and draft-only behavior, and rejects external page requests. Screenshots go to `desktop-macos/artifacts/`.

## Watch and practice

The onboarding demo switches and practice Watch are simulations. The tutorial uses December 7, 2026 regardless of the host clock. Recall runs in memory with mock execution. If its worker is unavailable, the practice shell labels its replay fallback. The verification smoke requires the Python worker.

For a transfer test, check the DMG checksum on the destination Mac, then verify the installed desk says **Offline · Local Recall**. If macOS blocks launch, record the prompt and stop. No team build is notarized.

Mac Watch starts off. For a separately authorized demo, use synthetic data and close private windows first. Open Mac Watch settings, check Accessibility, select specific apps for this session and confirm the native prompt. Screen Recording is unnecessary. The watcher uses real time, checks the selected name and bundle ID, and reads accessible text in the front window, including ordinary fields. It excludes secure fields and drops windows with secure-field hits, detected secrets or recognized private titles from evaluation. Title detection cannot identify every private window. Only fixed routine signals reach the overlay. It takes no screenshots, sends no text externally and cannot approve actions in real apps.

Turn Watch off in the menu bar or app. Hiding, minimizing, entering practice, locking the screen, suspending or quitting stops it. The automated checks never enable real Watch or interact with other apps.
