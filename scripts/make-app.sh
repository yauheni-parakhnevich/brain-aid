#!/bin/bash
# Build Teleprompter and assemble an ad hoc signed dist/Teleprompter.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Teleprompter
APP=dist/Teleprompter.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Teleprompter "$APP/Contents/MacOS/Teleprompter"
cp Sources/Teleprompter/Info.plist "$APP/Contents/Info.plist"
codesign --force --deep --sign - --identifier com.teleprompter.app "$APP"
echo "built $APP"
