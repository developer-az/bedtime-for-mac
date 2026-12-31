#!/bin/bash
set -euo pipefail
app="${1:-Bedtime.app}"
if [[ "$app" != /* ]]; then app="$(cd "$(dirname "$0")" && pwd)/$app"; fi
cd "$(dirname "$0")"

mkdir -p .build
work="$(mktemp -d "$PWD/.build/build.XXXXXX")"
trap 'rm -rf "$work"' EXIT
staged="$work/Bedtime.app"
contents="$staged/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
plutil -lint Info.plist
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 6 -warnings-as-errors -O -target "$arch-apple-macosx14.0" \
        Bedtime.swift TimerPopover.swift SleepReceipt.swift Updater.swift SelfCheck.swift UpdateCheck.swift -o "$work/Bedtime-$arch"
done
xcrun lipo -create "$work/Bedtime-arm64" "$work/Bedtime-x86_64" -output "$contents/MacOS/Bedtime"
architectures="$(xcrun lipo -archs "$contents/MacOS/Bedtime")"
if [[ " $architectures " != *" arm64 "* || " $architectures " != *" x86_64 "* ]]; then
    echo "Expected universal Bedtime, found: $architectures" >&2
    exit 1
fi
cp Info.plist "$contents/Info.plist"
cp Resources/Bedtime.icns "$contents/Resources/Bedtime.icns"
if [[ -n "${BEDTIME_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$BEDTIME_SIGN_IDENTITY" --options runtime --timestamp "$staged"
else
    codesign --force --sign - "$staged"
fi
codesign --verify --strict "$staged"
mkdir -p "$(dirname "$app")"
ditto "$staged" "$app"
