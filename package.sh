#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ -n "${BEDTIME_NOTARY_PROFILE:-}" && -z "${BEDTIME_SIGN_IDENTITY:-}" ]]; then
    echo 'BEDTIME_NOTARY_PROFILE requires a Developer ID Application identity in BEDTIME_SIGN_IDENTITY.' >&2
    exit 1
fi

version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
mkdir -p .build dist
work="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$work"' EXIT
volume="$work/volume"
mkdir "$volume"
app="$volume/Bedtime.app"
bash build.sh "$app"
ln -s /Applications "$volume/Applications"

if [[ -n "${BEDTIME_NOTARY_PROFILE:-}" ]]; then
    ditto -c -k --keepParent "$app" "$work/Bedtime.zip"
    xcrun notarytool submit "$work/Bedtime.zip" --keychain-profile "$BEDTIME_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
fi

dmg="$work/Bedtime-$version.dmg"
hdiutil create -volname "Bedtime" -fs HFS+ -srcfolder "$volume" -format UDZO -imagekey zlib-level=9 "$dmg"
if [[ -n "${BEDTIME_SIGN_IDENTITY:-}" ]]; then
    codesign --sign "$BEDTIME_SIGN_IDENTITY" --timestamp "$dmg"
    codesign --verify --verbose "$dmg"
fi
if [[ -n "${BEDTIME_NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$dmg" --keychain-profile "$BEDTIME_NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
else
    echo 'Local disk image: no notarization ticket.'
fi
hdiutil verify "$dmg"
mv -f "$dmg" "dist/Bedtime-$version.dmg"
shasum -a 256 "dist/Bedtime-$version.dmg"
