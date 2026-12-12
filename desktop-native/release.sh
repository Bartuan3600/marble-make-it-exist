#!/bin/sh
# Makes the file people download: desktop-native/dist/Etc-<version>-<arch>.dmg
#   sh desktop-native/release.sh
# For a download that opens without a warning, both of these are needed (paid Apple developer account):
#   - a "Developer ID Application" identity in the keychain
#   - ETC_NOTARY_PROFILE=<name>, saved once with: xcrun notarytool store-credentials <name>
# Without them it still makes a DMG, ad-hoc signed, for testing. It says which kind it made.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
app="$here/dist/Etc.app"
ETC_RELEASE=1 PIP_SIGN_ADHOC=1 sh "$here/build.sh" >/dev/null
[ -x "$app/Contents/Resources/python/bin/python3" ] || { echo "release.sh: the app has no Python runtime." >&2; exit 1; }

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
dmg="$here/dist/Etc-$version-$(uname -m).dmg"
identity=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application.*/\1/p' | head -n 1)

if [ -n "$identity" ]; then
    find "$app/Contents/Resources/python" -type f \( -name '*.so' -o -name '*.dylib' -o -name 'python3.12' \) \
        -exec codesign --force --options runtime --timestamp --sign "$identity" {} +
    codesign --force --options runtime --timestamp --entitlements "$here/Resources/Etc.entitlements" \
        --identifier dev.pip.native --sign "$identity" "$app"
fi
codesign --verify --deep --strict "$app"

# The engine inside the finished app has to answer, with nothing from this Mac's setup.
sh "$here/check-app.sh" "$app"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Etc.app"
ln -s /Applications "$stage/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname Etc. -srcfolder "$stage" -format UDZO "$dmg"

if [ -z "$identity" ]; then
    echo "release.sh: TEST BUILD: ad-hoc signed. Other Macs will block it until the person allows it." >&2
elif [ -z "${ETC_NOTARY_PROFILE:-}" ]; then
    codesign --sign "$identity" --timestamp "$dmg"
    echo "release.sh: signed but NOT notarized (ETC_NOTARY_PROFILE is not set). Other Macs will block it." >&2
else
    codesign --sign "$identity" --timestamp "$dmg"
    xcrun notarytool submit "$dmg" --keychain-profile "$ETC_NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
    spctl --assess --type open --context context:primary-signature "$dmg"
fi
(cd "$here/dist" && shasum -a 256 "$(basename "$dmg")" | tee "$dmg.sha256")
echo "Made $dmg"
