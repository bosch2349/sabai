#!/bin/bash
# Builds the reading tool for the Claude app (a desktop extension) into ./dist, signed and notarized. It holds no keys.
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD="$(date +%Y%m%d%H%M)"
OUT="$PWD/dist/Sabai-Reader-test-$BUILD.mcpb"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/server/SabaiReader.app"
swift build -c release --arch arm64 --arch x86_64 --product SabaiReader
mkdir -p "$APP/Contents/MacOS" dist
cp "$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/SabaiReader" "$APP/Contents/MacOS/SabaiReader"
cp Resources/claude-extension/manifest.json LICENSE "$STAGE/"
sips -s format png -Z 256 Resources/AppIcon.icns --out "$STAGE/icon.png" >/dev/null
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>SabaiReader</string>
  <key>CFBundleIdentifier</key><string>com.sabainow.SabaiReader</string>
  <key>CFBundleName</key><string>Sabai Reader</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application.*2W2TXJ5M6H/ {print $2; exit}')"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate."; exit 1; }
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
ditto -c -k --keepParent "$APP" "$STAGE/app.zip"
xcrun notarytool submit "$STAGE/app.zip" --keychain-profile "${NOTARY_PROFILE:-sabai}" --wait | tee /dev/stderr | grep "status: Accepted" >/dev/null
xcrun stapler staple "$APP"
(cd "$STAGE" && zip -qrX "$OUT" manifest.json icon.png LICENSE server)   # an .mcpb is a zip with manifest.json at the top
echo "built $OUT"
