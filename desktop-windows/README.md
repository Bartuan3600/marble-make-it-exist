# Pip for Windows x64 · local draft for #95

This worktree produces two **unsigned, unpublished** Windows applications. Both carry Electron, the shared practice shell and animated pill, the offline screens, CPython and local Recall. The installer targets the current user. The portable launcher extracts the application at startup. Neither needs a separate Node, Python, Docker, browser extension or terminal at runtime.

## Build and verify

Use Windows x64 with Node 24, npm, Git, Python 3.11+ for the source tests, and the .NET Framework 4.x compiler and UI Automation assemblies. The first build needs the pinned npm packages, Electron, the Python embeddable ZIP and the NSIS toolset. The build downloads missing dependencies and verifies the Python ZIP against the [Python 3.14.11 release checksum](https://www.python.org/downloads/release/python-31411/). Run from the repository root.

~~~powershell
npm --prefix desktop-windows ci --prefer-offline
npm --prefix desktop-windows run build
node desktop-windows/verify.mjs
~~~

Both the build and verification print exact paths, sizes and SHA-256 values. Generated files stay in ignored directories. The two artifacts are `desktop-windows/dist/Pip-Setup.exe` and `desktop-windows/dist/Pip.exe`. Build output `windows-artifacts.json` contains local metadata. A successful full check also writes `windows-provenance.json` with the base commit, input hashes, both archive hashes and an inventory of payload and ASAR files. Rebuild and reverify after changing packaged sources. Packaging timestamps can change the outer hashes.

The publisher is disabled. Code signing and publication are separate release steps. Do not upload these files or treat their checksums as approved downloads.

### Source checks

~~~powershell
node desktop-windows/verify.mjs --source
python -I -S -B -X utf8 -m unittest discover -s desktop-windows/test -p "test_watch_windows.py"
~~~

The source checks use Node built-ins and Python's standard library. On Linux the verifier runs the source checks with `python3`. On Windows it also compiles a fake UI Automation tree against the production reader. The test in the issue's original verification command is outside its allowed paths. Its local equivalent lives under `desktop-windows/test/`.

The source tests exercise both earlier Recall layouts and the complete #102 module group. A partial set or missing required import fails staging.

## What to try on a dedicated test machine

1. Start the portable application or use the per-user installer. Verify **Offline · bundled Recall**. The first ready frame has a 30-second budget. **Offline replay** indicates a startup fallback to the team's JavaScript simulation. Ordinary calls have a six-second limit. A failed action stops without replay.
2. Follow setup into the practice desk. Turn on the desk's Watch switch, open **INV-204**, read the reply and pause. The desk always starts on Monday, December 7, 2026. Friday payment leads to Monday, December 14. Preview the suggestion, edit the date and choose **Run**. Check **Simulated**, then **Undo**. The invoice stays open. **Save follow-up** is a separate, local desk action. **Reset** clears saved practice changes.
3. Home opens the team's welcome and judge deck, Insights and Routine Builder in an isolated offline window. **Demo Watch** changes a scripted preview. Insights and Builder use simulated data. These screens have no practice bridge or live API and cannot enable Windows Watch. Close the preview to return. File downloads in previews are blocked.
4. **Settings → Windows Watch** is a separate opt-in. Start only in a dedicated environment with synthetic data. Enter exact executable names such as `Outlook,Chrome,Excel,Slack` and confirm the scope. Any foreground window of a listed executable can qualify, including private browsing windows. Close personal windows first. Known password managers, sign-in dialogs and Remote Desktop are excluded by executable name. Keep Settings open while the synthetic app has focus. Stop explicitly, leave Settings, hide or minimize Pip, lock the screen, suspend or quit to end the session. App names and consent are never saved.

### Windows Watch boundaries

- Win32 supplies only foreground PID, window handle, executable basename and time since last input. A switch resets the shared pause detector even between windows of one process. It waits for activity and roughly two idle seconds, suppresses repeats and applies the shared cooldown.
- The self-contained helper uses Windows' .NET Framework UI Automation libraries. The raw tree walk has time, node, depth and text limits. The reader requires explicit password and visibility flags, checks ownership and ignores unknown roles, editable controls and protected subtrees. Only nonfocusable static text without a value pattern is eligible. No titles, screenshots, clipboard, key contents or action execution. Unknown provider metadata can yield no text. Providers that mislabel private content remain a risk. Use synthetic data only.
- An additional sensitive-text filter discards suspect samples. The worker dispatches a desktop NoticeEvent directly to its own in-memory `PipApp.handle("POST", "/api/v1/notice", ...)`. The UI receives only status, pause count and possible-suggestion count. No raw text, case ID or proposal is logged or sent back to the shell. No network listener is added. Only the authenticated practice service listens on an ephemeral IPv4 loopback port. The worker inherits no developer credentials, proxy settings or custom Python paths.
- The shared desk is pinned to December 7 via the practice worker's `PIP_TODAY`. The independent Watch worker uses today's date. Watch does not inject, type, approve, send or modify any Windows app. It has no connection to #46's local execution or #89's unpublished watcher work.
- Developers can exercise the optional source CLI on a dedicated synthetic Windows desktop after building the helper. `python -m backend.watch.windows --apps "Example" --dry-run` prints counts only. The alternative `--api http://127.0.0.1:8000` requires a separately owned, offline practice API. The CLI rejects remote addresses and redirects. A dry run still reads eligible text and must not be used on personal windows.

## Integration and remaining checks

The builder stages an explicit allow-list. Recall modules `checks.py`, `handover.py` and `share.py` ship as a group. A partial set or an engine importing a missing group stops the build. The previous engine needs none of them. The Windows builder adapts only staged copies of the launch, preload, review text, demo labels and Insights spacing. The date and receipt changes follow the fixes in `f90fa9e`. Changed or duplicate anchors fail staging. The original shared shell sources are unchanged. Native Watch needs the bundled helper and Windows UI Automation support.

The full verifier extracts the embedded 7z archive from each PE without executing either NSIS wrapper. It checks hashes against the unpacked folder, the application and Recall source lists, the pinned Python distribution and the Electron runtime. Each payload runs with a temporary bootstrap, its extracted Electron binary, unchanged ASAR, real bundled Python, a fresh profile and only System32 on PATH. The portable check holds the worker's first output for seven seconds. The provenance records both timings, edited text and receipt geometry. All windows render offscreen. The tray, native presentation and focus are simulated. The bootstrap permits only the practice worker and exercises preview IPC with the real desk frame. It never starts native Watch.

A clean Windows VM still needs to qualify double-click launch, installation and uninstall, tray and focus behavior, visible layout and real UI Automation providers. The app uses the default Electron executable icon. The portable folder verifier from #47 covers a different payload. Signing needs independent handling for both #95 wrappers. The website uses `website/downloads.mjs` for approved releases, outside this issue's scope. No website or release change is part of this draft.
