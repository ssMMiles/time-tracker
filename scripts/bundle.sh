#!/usr/bin/env bash
# Builds a universal release binary and wraps it in "build/Time Tracker.app".
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/TimeTracker"

APP="build/Time Tracker.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/TimeTracker"
cp Support/Info.plist "$APP/Contents/Info.plist"
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
codesign --force --deep --sign - "$APP"

(cd build && ditto -c -k --keepParent "Time Tracker.app" TimeTracker.zip)
echo "Built $APP and build/TimeTracker.zip"
