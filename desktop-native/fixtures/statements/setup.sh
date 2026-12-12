#!/bin/sh
# Puts the fictional PDFs and two empty Numbers logs into one folder, for the known-work demo.
#   sh desktop-native/fixtures/statements/setup.sh <folder>      An existing log is left as it is.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
to=$(cd "$1" && pwd)
mkdir -p "$to/statements" "$to/invoices"
cp "$here"/*.pdf "$to/statements/"
cp "$here"/invoices/*.pdf "$to/invoices/"

# Numbers up to version 14 has the older ID.
id=com.apple.Numbers
[ -n "$(mdfind "kMDItemCFBundleIdentifier == $id")" ] || id=com.apple.iWork.Numbers

log() {
    if [ -e "$to/$1.numbers" ]; then echo "Kept $to/$1.numbers"; return; fi
    /usr/bin/osascript - "$to/$1.numbers" "$1" "$2" "$3" "$4" "$5" <<END
on run argv
    tell application id "$id"
        activate
        set d to make new document
        tell first table of active sheet of d
            set name to item 2 of argv
            set row count to 9
            set column count to 4
            set header row count to 1
            set header column count to 0
            set footer row count to 0
            set format of cell range to text
            repeat with i from 1 to 4
                set value of cell i of row 1 to item (i + 2) of argv
            end repeat
        end tell
        save d in POSIX file (item 1 of argv)
        close d
    end tell
end run
END
    echo "Made $to/$1.numbers"
}
log "Commission log" Statement Insurer Period Commission
log "Invoice log" Invoice Supplier Date Amount
echo "Open a PDF in $to/statements with Preview, then the log in Numbers."
