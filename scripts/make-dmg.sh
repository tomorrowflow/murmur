#!/bin/bash
# Packages build/Murmur.app (run ./build.sh first) into build/Murmur-<version>.dmg
# with an Applications shortcut for drag-to-install.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Murmur.app"
[ -d "$APP" ] || { echo "❌ $APP not found. Run ./build.sh first."; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
DMG="build/Murmur-$VERSION.dmg"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/Murmur.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/First launch.txt" <<'EOF'
1. Drag Murmur into Applications.
2. Open Terminal and run:

   xattr -dr com.apple.quarantine /Applications/Murmur.app

   Murmur is not notarized, so without this step macOS reports it as damaged.
3. Open Murmur and allow Microphone and Accessibility when asked.
   Models download on first use. API keys and the Hugging Face token are
   not included; enter them again in Settings.
EOF

rm -f "$DMG"
hdiutil create -quiet -volname "Murmur" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
echo "✅ $DMG ($(du -h "$DMG" | cut -f1))"
