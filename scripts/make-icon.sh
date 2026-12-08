#!/bin/bash
# Regenerate Resources/AppIcon.icns from scripts/make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
SET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$SET" Resources
for px in 16 32 64 128 256 512 1024; do
    swift scripts/make-icon.swift "$SET/$px.png" "$px"
done
cp "$SET/16.png" "$SET/icon_16x16.png";      cp "$SET/32.png" "$SET/icon_16x16@2x.png"
cp "$SET/32.png" "$SET/icon_32x32.png";      cp "$SET/64.png" "$SET/icon_32x32@2x.png"
cp "$SET/128.png" "$SET/icon_128x128.png";   cp "$SET/256.png" "$SET/icon_128x128@2x.png"
cp "$SET/256.png" "$SET/icon_256x256.png";   cp "$SET/512.png" "$SET/icon_256x256@2x.png"
cp "$SET/512.png" "$SET/icon_512x512.png";   cp "$SET/1024.png" "$SET/icon_512x512@2x.png"
rm "$SET"/[0-9]*.png
iconutil -c icns "$SET" -o Resources/AppIcon.icns
rm -rf "$(dirname "$SET")"
echo "wrote Resources/AppIcon.icns"
