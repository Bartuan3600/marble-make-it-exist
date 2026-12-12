#!/bin/sh
# Replay the real loopback protocol on every platform. Live Apple app tests are separate.
set -eu
cd "$(dirname "$0")"

for file in Package.swift build.sh engine.sh release.sh check-app.sh README.md Resources/Info.plist \
    Sources/PipCore/PillMachine.swift Sources/PipCore/Actions.swift Sources/PipCore/Reminders.swift \
    Sources/PipCore/NativeReminderAPI.swift Sources/PipCore/Feed.swift Sources/Pip/PipApp.swift \
    Sources/PipCore/TableTransfer.swift Sources/PipCore/NumbersDocument.swift \
    Sources/PipCore/ReviewReminder.swift Tests/PipCoreTests/ReviewReminderTests.swift \
    Sources/PipCore/OfferInput.swift Sources/PipCore/Steering.swift Sources/PipCore/MacVoice.swift \
    Tests/PipCoreTests/OfferInputTests.swift Tests/PipCoreTests/NumbersTests.swift Tests/TransferCheck.swift \
    Tests/PipCoreTests/NativeReminderTests.swift Tests/PipCoreTests/ReminderRulesTests.swift \
    fixtures/01-clear-promise.eml fixtures/02-already-paid.eml fixtures/03-withdrawn.eml \
    fixtures/04-quoted.eml fixtures/05-wrong-invoice.eml fixtures/06-uncertain.eml; do
    if [ ! -s "$file" ]; then
        echo "verify.sh: missing desktop-native/$file" >&2
        exit 1
    fi
done

for script in build.sh engine.sh release.sh check-app.sh; do sh -n "$script"; done
sh Tests/check-engine.sh
"${PYTHON:-python3}" -B Tests/verify_mail.py
if [ "$(uname -s)" = "Darwin" ]; then
    swift build
    swift test
    swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -parse-as-library \
        Sources/PipCore/TableTransfer.swift Sources/PipCore/TableMemory.swift Sources/PipCore/ModelAccess.swift \
        Sources/PipCore/FeedClient.swift Sources/PipCore/Feed.swift Sources/PipCore/Steering.swift Sources/PipCore/PillMachine.swift \
        Tests/TransferCheck.swift -o .build/TransferCheck
    .build/TransferCheck
else
    echo "Mail replay passed with simulated windows and receipts. Swift build and tests require macOS."
fi
