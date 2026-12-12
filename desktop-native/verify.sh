#!/bin/sh
# The issue's Verify command: sh desktop-native/verify.sh
# On macOS: build and run the tests. Elsewhere (CI on Linux): check that the key files exist.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
cd "$here"

for file in Package.swift build.sh README.md Resources/Info.plist \
    Sources/PipCore/PillMachine.swift Sources/PipCore/Actions.swift Sources/PipCore/Reminders.swift \
    Sources/PipCore/Feed.swift Sources/Pip/PipApp.swift Tests/PipCoreTests/PillMachineTests.swift \
    Tests/PipCoreTests/ReminderRulesTests.swift fixtures/01-clear-promise.eml; do
    if [ ! -f "$file" ]; then
        echo "verify.sh: missing desktop-native/$file" >&2
        exit 1
    fi
done

if [ "$(uname -s)" = "Darwin" ]; then
    swift build
    swift test
else
    echo "verify.sh: not macOS, so the Swift build and tests were skipped; the key files exist."
fi
