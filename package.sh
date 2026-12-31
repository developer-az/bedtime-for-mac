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

update="$work/update"
mkdir "$update"
ditto "$app" "$update/Bedtime.app"
aa archive -d "$update" -o "$work/Bedtime-$version.aar" -a lzfse -exclude-field uid,gid,xat,acl,flg,btm,ctm
signed=0
echo 'If macOS asks to use the Bedtime update signing key, choose Allow, not Always Allow.'
xcrun swift -suppress-warnings sign-update.swift sign Info.plist "$work/Bedtime-$version.aar" "$work/Bedtime-update.txt" || signed=$?
if [[ "$signed" != 0 && "$signed" != 3 ]]; then exit "$signed"; fi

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
rm -f "dist/Bedtime-$version.aar" dist/Bedtime-update.txt
if [[ "$signed" == 0 ]]; then
    mv "$work/Bedtime-$version.aar" "$work/Bedtime-update.txt" dist/
    echo "Release v$version needs all three: Bedtime-$version.dmg, Bedtime-$version.aar, Bedtime-update.txt"
else
    echo 'No signing key, so no update files. Installed copies can’t update to this build.'
fi
