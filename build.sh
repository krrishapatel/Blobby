#!/bin/zsh
# Builds Blobby.app next to this script. Run: ./build.sh  then: open Blobby.app
set -e
cd "$(dirname "$0")"
mkdir -p build
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/Blobby/*.swift -o build/Blobby
APP=Blobby.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp build/Blobby "$APP/Contents/MacOS/Blobby"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.blobby.focus</string>
  <key>CFBundleName</key><string>Blobby</string>
  <key>CFBundleExecutable</key><string>Blobby</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>local.blobby.focus</string>
    <key>CFBundleURLSchemes</key><array><string>blobby</string></array>
  </dict></array>
  <key>NSAppleEventsUsageDescription</key><string>Blobby checks which tab you're on and closes the off-track ones.</string>
</dict></plist>
PLIST
# Ad-hoc sign with a fixed requirement (just the bundle id), so macOS keeps treating
# each rebuild as the same app and doesn't re-ask for permissions.
codesign --force --sign - -r='designated => identifier "local.blobby.focus"' "$APP" >/dev/null 2>&1
echo "built $APP"
