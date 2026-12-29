#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

contents=Bedtime.app/Contents
mkdir -p "$contents/MacOS"
plutil -lint Info.plist
xcrun swiftc -swift-version 6 -O -target "$(uname -m)-apple-macosx14.0" \
    Bedtime.swift TimerPopover.swift SelfCheck.swift -o "$contents/MacOS/Bedtime"
cp Info.plist "$contents/Info.plist"
codesign --force --sign - Bedtime.app
