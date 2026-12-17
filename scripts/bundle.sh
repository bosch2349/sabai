#!/bin/bash
# Builds Sabai.app into ./dist.
#   scripts/bundle.sh            — ad-hoc signed, for this Mac only
#   scripts/bundle.sh --release  — Developer ID signed and notarized, as a .dmg that opens on other Macs
# The release reads the Google client secret from this Mac's Keychain into the app's Info.plist. It is never in git.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=0.1.0
BUILD="$(date +%Y%m%d%H%M)"
APP=dist/Sabai.app
DMG="dist/Sabai-$VERSION-$BUILD.dmg"
[ -z "$(git status --porcelain .)" ] || echo "note: this build includes uncommitted changes"
RELEASE=false; [ "${1:-}" = --release ] && RELEASE=true

swift build -c release --arch arm64 --arch x86_64 --product UniversalAssistant
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/UniversalAssistant"
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sabai"
cp Resources/AppIcon.icns LICENSE "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Sabai</string>
  <key>CFBundleIdentifier</key><string>com.sabainow.Sabai</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Sabai</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><false/>
  <key>NSAppleEventsUsageDescription</key><string>Sabai reads the current browser tab's URL and the files selected in Finder to use as context for your questions.</string>
  <key>NSMicrophoneUsageDescription</key><string>Sabai listens only after you press the microphone button, and stops when you press it again.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Sabai turns your words into text on this Mac. Your voice is not sent anywhere.</string>
</dict></plist>
PLIST

if ! $RELEASE; then codesign --force --sign - "$APP"; echo "built $APP"; exit 0; fi

CLIENT_ID="$(sed -n 's/.*clientID = "\([^"]*\)".*/\1/p' Sources/AssistantCore/Mail/GoogleConstants.swift)"
# The secret goes through a pipe, so it never shows in a process list.
security find-generic-password -s Sabai-Google-OAuth -a "$CLIENT_ID" -w | python3 -I -c '
import plistlib, sys
path, secret = sys.argv[1], sys.stdin.read().strip()
if not secret: sys.exit("The Google client secret is not in the Keychain.")
with open(path, "rb") as f: info = plistlib.load(f)
info["SabaiGoogleClientSecret"] = secret
with open(path, "wb") as f: plistlib.dump(info, f)' "$APP/Contents/Info.plist"

IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application.*2W2TXJ5M6H/ {print $2; exit}')"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate."; exit 1; }
codesign --force --options runtime --timestamp --entitlements Resources/Sabai.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
PROFILE="${NOTARY_PROFILE:-sabai}"
notarize() { xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait | tee /dev/stderr | grep "status: Accepted" >/dev/null; }   # not grep -q: it would close the pipe early and look like a failure

STAGE="$(mktemp -d)"; ZIP="$(mktemp -d)/Sabai.zip"; trap 'rm -rf "$STAGE" "$(dirname "$ZIP")"' EXIT
ditto -c -k --keepParent "$APP" "$ZIP"; notarize "$ZIP"; xcrun stapler staple "$APP"   # so the app also opens offline
ditto "$APP" "$STAGE/Sabai.app"; ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Sabai -srcfolder "$STAGE" -format UDZO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
echo "built $DMG"
