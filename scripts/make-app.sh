#!/bin/bash
# Build BrainAid and assemble an ad hoc signed dist/BrainAid.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product BrainAid
APP=dist/BrainAid.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/BrainAid "$APP/Contents/MacOS/BrainAid"
cp Sources/BrainAid/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate: scripts/make-icon.sh
codesign --force --deep --sign - --identifier com.brain-aid.app "$APP"
echo "built $APP"
