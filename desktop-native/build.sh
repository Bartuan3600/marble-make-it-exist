#!/bin/sh
# Builds Etc. in release mode and assembles desktop-native/dist/Etc.app.
#   sh desktop-native/build.sh
# Signing: the first "Apple Development" identity in the keychain if there is one (the signature
# then stays the same across rebuilds, so macOS keeps the Reminders and Accessibility grants);
# otherwise ad-hoc, with a warning. Nothing is created or changed in the keychain.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
cd "$here"

if [ "$(uname -s)" != "Darwin" ]; then
    echo "build.sh: Etc. requires macOS. This machine runs $(uname -s)." >&2
    exit 1
fi

app="$here/dist/Etc.app"
bundle_id="dev.pip.native"

swift build -c release --product Pip
bin="$(swift build -c release --show-bin-path)/Pip"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Pip"
cp "$here/Resources/Info.plist" "$app/Contents/Info.plist"
# Rehearsal only. A distribution build must never acquire this default.
if [ "${ETC_HACKATHON_VOICE:-0}" = 1 ] && [ "${ETC_RELEASE:-0}" != 1 ]; then
    /usr/libexec/PlistBuddy -c "Add :EtcHackathonVoice bool true" "$app/Contents/Info.plist"
fi
mkdir -p "$app/Contents/Resources/logos"
cp "$here"/Resources/logos/*.png "$app/Contents/Resources/logos/"

# Fictional PDFs, logs with past rows and a made-up history for the hidden live demo (LiveDemo.swift).
demo="$app/Contents/Resources/live-demo"
mkdir -p "$demo/statements" "$demo/invoices" "$demo/delivery-notes"
cp "$here"/fixtures/statements/*.pdf "$demo/statements/"
cp "$here"/fixtures/statements/invoices/*.pdf "$demo/invoices/"
cp "$here"/fixtures/live-demo/*.numbers "$here"/fixtures/live-demo/*.json "$demo/"
cp "$here"/fixtures/delivery-notes/*.pdf "$demo/delivery-notes/"

sh "$here/engine.sh" "$app/Contents/Resources"

# The icon is drawn by the app's own code, so there is no binary asset in the repo.
iconset=$(mktemp -d)/Pip.iconset
mkdir -p "$iconset"
if "$app/Contents/MacOS/Pip" --write-icon "$iconset" && iconutil -c icns "$iconset" -o "$app/Contents/Resources/Pip.icns"; then
    :
else
    echo "build.sh: warning: Etc. will use the default icon." >&2
fi
rm -rf "$(dirname "$iconset")"

identity=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -n 1)
if [ -n "${PIP_SIGN_ADHOC:-}" ]; then identity=""; fi
# Every program inside the bundle needs its own signature before the app is sealed.
sign_runtime() {
    [ -d "$app/Contents/Resources/python" ] || return 0
    find "$app/Contents/Resources/python" -type f \( -name '*.so' -o -name '*.dylib' -o -name 'python3.12' \) \
        -exec codesign --force --sign "$1" --timestamp=none {} + 2>/dev/null
}
if [ -n "$identity" ]; then
    echo "build.sh: signing with the Apple Development identity in your keychain."
    if ! sign_runtime "$identity" || ! codesign --force --sign "$identity" --identifier "$bundle_id" --timestamp=none "$app"; then
        echo "build.sh: signing with that identity failed (if macOS asked for the keychain, answer it and run again)." >&2
        echo "build.sh: falling back to an ad-hoc signature." >&2
        identity=""
    fi
fi
if [ -z "$identity" ]; then
    echo "build.sh: WARNING: ad-hoc signature. It changes with every build, so macOS will ask again" >&2
    echo "          for Reminders and Accessibility after each rebuild." >&2
    sign_runtime -
    codesign --force --sign - --identifier "$bundle_id" "$app"
fi

codesign --verify --strict "$app"
echo "Built $app"
echo "Run it:   open \"$app\""
echo "Demo:     open \"$app\" --args --demo-offer"
