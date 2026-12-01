#!/bin/sh
# Build Ten4.app, sign it with a stable identity (so macOS keeps the Mic/Accessibility grants across rebuilds),
# install it to ~/Applications and relaunch it. Identity: $SIGN_ID if set, else the one that signed the installed
# app, else the only "Apple Development" identity in the keychain.
set -e
cd "$(dirname "$0")/.."
INSTALLED=~/Applications/Ten4.app

# SHA-1 of the leaf certificate that signed the installed app, if that identity is still in the keychain.
installed_identity() {
    [ -d "$INSTALLED" ] || return 0
    tmp=$(mktemp -d)
    (cd "$tmp" && codesign -d --extract-certificates "$INSTALLED" 2>/dev/null) || true
    if [ -f "$tmp/codesign0" ]; then
        sha=$(shasum -a 1 "$tmp/codesign0" | cut -d' ' -f1 | tr '[:lower:]' '[:upper:]')
        security find-identity -v -p codesigning | awk -v h="$sha" '$2 == h { print h; exit }'
    fi
    rm -rf "$tmp"
}

if [ -z "$SIGN_ID" ]; then
    SIGN_ID=$(installed_identity)
    if [ -n "$SIGN_ID" ]; then
        echo "Signing with the identity that signed $INSTALLED"
    else
        dev=$(security find-identity -v -p codesigning | grep '"Apple Development' || true)
        count=$(printf '%s' "$dev" | grep -c . || true)
        if [ "$count" = 1 ]; then
            SIGN_ID=$(printf '%s\n' "$dev" | awk '{ print $2 }')
        elif [ "$count" = 0 ]; then
            echo "No \"Apple Development\" signing identity found. Set SIGN_ID to an identity, or SIGN_ID=- for ad-hoc." >&2
            exit 1
        else
            echo "Several \"Apple Development\" signing identities found:" >&2
            printf '%s\n' "$dev" >&2
            echo "Pick one: SIGN_ID=<its SHA-1 from the list> sh scripts/build.sh" >&2
            exit 1
        fi
    fi
fi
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
codesign --force --deep --sign "$SIGN_ID" "$APP"
pkill -x Ten4 2>/dev/null || true
rm -rf "$INSTALLED"
mkdir -p ~/Applications
cp -R "$APP" ~/Applications/
echo "Installed $INSTALLED"
open "$INSTALLED"
