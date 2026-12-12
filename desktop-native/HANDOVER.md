# Pip native: hand-over (issue #119, 12 Dec)

Split: Kai's side owns `Sources/Pip/**`. Maxi's agent owns `Sources/PipCore/**`, `Tests/**`, `fixtures/**`, `build.sh`, `verify.sh`, `README.md`.

## Build, run, test
- `sh desktop-native/build.sh` builds and signs `desktop-native/dist/Pip.app` (first "Apple Development" identity, else ad-hoc with a warning).
- `open desktop-native/dist/Pip.app --args --demo-offer` shows a demo offer 1.5 s after start. Without the flag Pip starts the mock API and the watcher for Mail.
- `cd desktop-native && swift test`: 88 tests, 0 failures. Log: `~/Library/Application Support/Pip/logs/pip.log`.

## Done (seen running)
- Honey Liquid Glass pill, why card and dog over black and over white; ink on pill 10.2:1, on chips 7.7:1.
- Dog figurine with magnifier in the offer state; greeting when Watching turns on; menu-bar menu opens and toggles Watching.
- Slot placement (centre / right / left, AX focus frame, visibleFrame, full screen); hotkeys ⌃⏎ ⌃⎋ ⌃/ register; children stop on quit and on SIGTERM.
- Signing: requirement is bundle id + certificate, so the Accessibility grant survives rebuilds.

## Written but not seen on screen
- Dog states question, working (glasses), done (smile, hop), leaving, goodbye; nod on yes; the flip itself; Reduce Motion and Reduce Transparency paths.
- Feed to pill to Reminder end to end (needs the Reminders prompt answered by the user). Only covered by tests with fakes.

## Not done
- `README.md` and `fixtures/*.eml` (6 mails). `verify.sh` checks for both, so it fails until they exist.
- Teammates' wording: pill text max 6 words, "Done · N s" with measured seconds and receipt line, wave-off note, History subtitle.
- Quality pass: Swift 6 language mode (now `.v5`; a clean release build has 1 warning, at `Sources/Pip/AppModel.swift:191`); `try!` in `PipCore/Feed.swift` and `PipCore/Reminders.swift`; `URL(string:)!` in `PipCore/FeedClient.swift`; 30 Hz mouse poll in `Pip/PillPanel.swift`; 4 s Accessibility recheck loop in `PipCore/Supervisor.swift`.
- Window pass (Today / Routines / History / Settings exist, only the accent colour was touched).

## Known issues
- Glass does not follow a view rotation: the head's tilt is baked into the glass outline (`DogPart.moved`). Keep it that way.
- A glass tint turns grey in this never-active panel, so honey is a drawn layer on plain glass (`Theme.honeyWash`).
- Backend, not fixed: withdrawn promise still gives an offer (`backend/recall/routines/invoice-follow-up.json:129-134`); draft says "Hi INV-118," (`backend/recall/engine.py` ~1157); feed has no `action_type` / `evidence_quote` (`backend/watch/offers.py:133-149`); Pip's own key press parks the offer (`backend/watch/core.py:568-592`); no API route for quiet moments.

## File map
- `Sources/Pip/Theme.swift` colours, glass, motion timing. `Dog.swift` states, poses, paths, figurine, accessories. `DogImage.swift` menu glyph, app icon.
- `Sources/Pip/PillView.swift` pill, chips, why card. `PillPanel.swift` panel, show / hide / greet / goodbye, placement, mouse. `FrontApp.swift` front window and AX focus frame.
- `Sources/Pip/Keys.swift`, `HotKeys.swift` the three keys. `AppModel.swift` wiring. `MainWindow.swift`, `PipApp.swift` window and menu bar.
- `Sources/PipCore/` `PillMachine` (states, mood), `PillDriver`, `Placement`, `Feed`, `FeedClient`, `Actions`, `Reminders`, `EventKitStore`, `Receipts`, `Backend`, `Supervisor`.
- `Tests/PipCoreTests/` machine, placement, reminder rules, feed decoding, driver, backend. `Resources/Info.plist`, `build.sh`, `verify.sh`.
