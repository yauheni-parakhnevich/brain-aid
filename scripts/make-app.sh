#!/bin/bash
# Build Teleprompter and assemble an ad hoc signed dist/Teleprompter.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Teleprompter
APP=dist/Teleprompter.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Teleprompter "$APP/Contents/MacOS/Teleprompter"
cp Sources/Teleprompter/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate: scripts/make-icon.sh
codesign --force --deep --sign - --identifier com.teleprompter.app "$APP"
echo "built $APP"
