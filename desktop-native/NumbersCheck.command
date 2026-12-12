#!/bin/sh
# Local Mac diagnostic. Open only a fresh fictional workbook, never a supplied path.
set -eu
umask 077
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ]; then
    echo "This check needs macOS, Numbers and Swift." >&2
    exit 1
fi
work=$(mktemp -d /private/tmp/Etc-Numbers.XXXXXXXX)
echo "Compiling the table check in $work"
xcrun swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete \
    -module-cache-path "$work/cache" Sources/PipCore/TableTransfer.swift \
    Sources/PipCore/NumbersDocument.swift Tests/NumbersCheck.swift -o "$work/check"

echo "This creates one fictional workbook. No Mail, Reminders or microphone."
echo "In the bottom table, enter K19 / Birch / Ira across row 2, in any order."
echo "Finish the last cell and return to Terminal for the review and Undo steps."
printf "Press Return to open a fresh sheet in Numbers, or Ctrl-C to cancel. "
read -r answer
book="$work/Workshop.numbers"
/usr/bin/osascript - "$book" <<'APPLESCRIPT'
on run argv
    set bookPath to item 1 of argv
    tell application id "com.apple.Numbers"
        activate
        set trialDoc to make new document
        tell active sheet of trialDoc
            set name to "Workshop"
            set jobs to first table
            tell jobs
                set name to "Jobs"
                set header row count to 1
                set header column count to 0
                set footer row count to 0
                set row count to 5
                set column count to 3
                set position to {40, 60}
            end tell
            set desk to make new table with properties {name:"Desk", row count:5, column count:3, position:{40, 320}}
            tell desk
                set header row count to 1
                set header column count to 0
                set footer row count to 0
            end tell
            set format of cell range of jobs to text
            set format of cell range of desk to text
            set jobRows to {{"Ticket", "Studio", "Lead"}, {"K19", "Birch", "Ira"}, {"J24", "Reed", "Asha"}, {"N36", "Cedar", "Kim"}, {"V58", "Aster", "Mika"}}
            set labels to {"Reference", "First", "Second"}
            repeat with c from 1 to 3
                set value of cell c of row 1 of desk to item c of labels
                repeat with r from 1 to 5
                    set value of cell c of row r of jobs to item c of item r of jobRows
                end repeat
            end repeat
        end tell
        save trialDoc in bookPath
    end tell
end run
APPLESCRIPT
exec "$work/check" "$book"
