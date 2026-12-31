#!/bin/bash
# Builds a fresh release bundle and packages it into build/Murmur-<version>.dmg
# with an Applications shortcut for drag-to-install. The build leaves the copy in
# /Applications alone; the version comes from Info.plist, so the DMG always matches it.
#
# When the app is signed with a Developer ID certificate, the DMG is signed too,
# sent to Apple for notarization and stapled, so it opens on any Mac without
# warnings. That needs notarytool credentials stored once in the Keychain:
#   xcrun notarytool store-credentials murmur-notary \
#       --apple-id <apple-id> --team-id <team-id> --password <app-specific-password>
# Set MURMUR_NOTARY_PROFILE to use another profile name.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Murmur.app"
PROFILE="${MURMUR_NOTARY_PROFILE:-murmur-notary}"
./build.sh release --no-install
[ -d "$APP" ] || { echo "❌ $APP not found after the build."; exit 1; }
codesign --verify --strict "$APP" || { echo "❌ $APP is not validly signed. Run ./build.sh again."; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
DMG="build/Murmur-$VERSION.dmg"
SIGNER=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)

NOTARIZE=0
if [[ "$SIGNER" == "Developer ID Application"* ]]; then
    if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
        NOTARIZE=1
    else
        echo "⚠️  No notarytool profile \"$PROFILE\" (see the top of this script). The DMG will not be notarized."
    fi
else
    echo "⚠️  Signed with \"${SIGNER:-ad hoc}\", not Developer ID. The DMG will not be notarized."
fi

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Murmur.app"
ln -s /Applications "$STAGE/Applications"
{
    echo "1. Drag Murmur into Applications."
    if [ "$NOTARIZE" -eq 0 ]; then
        echo "2. Open Terminal and run:"
        echo ""
        echo "   xattr -dr com.apple.quarantine /Applications/Murmur.app"
        echo ""
        echo "   This copy is not notarized, so without this step macOS blocks it."
    else
        echo "2. Open Murmur from Applications."
    fi
    echo "3. Allow Microphone and Accessibility when asked. Models download on first"
    echo "   use. API keys and the Hugging Face token are not included; enter them"
    echo "   again in Settings."
} > "$STAGE/First launch.txt"

rm -f "$DMG"
hdiutil create -quiet -volname "Murmur" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"

if [ "$NOTARIZE" -eq 1 ]; then
    codesign --sign "$SIGNER" --timestamp "$DMG"
    echo "📤 Notarizing (usually a few minutes)..."
    xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple -q "$DMG"
    spctl -a -t open --context context:primary-signature "$DMG"
    echo "✅ Notarized and stapled"
fi
echo "✅ $DMG ($(du -h "$DMG" | cut -f1))"
