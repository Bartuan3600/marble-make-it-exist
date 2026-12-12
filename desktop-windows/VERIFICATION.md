# Windows build verification

Run the build and verification commands in [README.md](README.md) from a clean checkout. Use the resulting local `dist/windows-provenance.json` to identify the exact revision and SHA-256 values for both unsigned executables. The report also lists each packaged file, ASAR member, dependency and timing result. Any rebuild or signing step changes the evidence.

## What the verifier exercises

- The source suite tests permission and app selection, a simulated UI Automation tree including password metadata, Watch shutdown, the cold worker handshake, offline behavior and the complete Recall dependency list.
- The verifier extracts both NSIS payloads without installing them. It compares both against the unpacked folder, the source allowlists, pinned Python and Electron distributions and the exact application archive. It runs the Watch tests again with the embedded interpreter.
- The extracted Electron binary and application archive run offscreen with a temporary user profile, a system-only PATH and the actual packaged Recall worker. One run holds the worker handshake for seven seconds. The practice desk verifies the December 14 suggestion, blank field warning, edit to December 17, simulated receipt and Undo. A separate local save, reopen and reset exercise persistence. Onboarding, Settings, Activity, Insights and Builder are also checked.
- The launch harness closes the desk through Electron and checks for a clean exit after the renderer is destroyed. It simulates native presentation, tray and focus. It permits only a single practice worker and never enables live Watch.

## Remaining checks before distribution

Check the installer, uninstall, double-click portable launch, visible presentation, trusted input, focus and tray on a clean Windows x64 machine with synthetic data. Separately test consent and text filtering with real UI Automation providers. The app uses the Electron icon. Signing and release approval are separate. The stock folder checks in #47 do not cover either self-extracting wrapper.
