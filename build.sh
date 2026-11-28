#!/bin/bash
set -eu
cd "$(dirname "$0")"
# Stage outside File Provider folders so Finder metadata cannot affect signing.
stage="$(mktemp -d "${TMPDIR:-/tmp}/roll-build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/RollStudio.app"
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
cp -R Resources/PreviewClock.mp4 Resources/RollStudio.icns Resources/ru.lproj "$app/Contents/Resources/"
cp Info.plist "$app/Contents/Info.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "${TMPDIR:-/tmp}/roll-swift-cache" -O -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/RollStudio"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto --noextattr --norsrc "$app" "../RollStudio.app"
xattr -d com.apple.FinderInfo "../RollStudio.app" 2>/dev/null || true
