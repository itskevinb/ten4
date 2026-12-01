#!/bin/sh
# Build Ten4.app, sign it with the Apple Development identity (stable signature, so
# macOS keeps the Mic/Accessibility grants across rebuilds) and install to ~/Applications.
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Ten4.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp .build/release/Ten4 "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp web/index.html "$APP/Contents/Resources/"
cp Resources/walkie-talkie.svg "$APP/Contents/Resources/"
for b in .build/release/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
for f in .build/release/*.framework; do [ -e "$f" ] && cp -R "$f" "$APP/Contents/Frameworks/"; done
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Ten4" 2>/dev/null || true
codesign --force --deep --sign "${SIGN_ID:-Apple Development}" "$APP"
pkill -x Ten4 2>/dev/null || true
rm -rf ~/Applications/Ten4.app
mkdir -p ~/Applications
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/Ten4.app"
