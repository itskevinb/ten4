#!/bin/sh
# Build Ten4.app, sign it with a stable identity (so macOS keeps the Mic/Accessibility grants across rebuilds),
# install it to ~/Applications and relaunch it (not under an agent IDE; see the end). Identity: $SIGN_ID if set,
# else the one that signed the installed app, else the only "Apple Development" identity in the keychain.
set -e
cd "$(dirname "$0")/.."
INSTALLED=~/Applications/Ten4.app

# SHA-1 of the leaf certificate that signed the installed app, if that identity is still in the keychain.
# Runs in a subshell so its EXIT trap removes the temp dir however it ends.
installed_identity() (
    [ -d "$INSTALLED" ] || exit 0
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    (cd "$tmp" && codesign -d --extract-certificates "$INSTALLED" 2>/dev/null) || true
    [ -f "$tmp/codesign0" ] || exit 0
    sha=$(shasum -a 1 "$tmp/codesign0" | cut -d' ' -f1 | tr '[:lower:]' '[:upper:]')
    security find-identity -v -p codesigning | awk -v h="$sha" '$2 == h { print h; exit }'
)

if [ -z "$SIGN_ID" ]; then
    SIGN_ID=$(installed_identity)
    if [ -n "$SIGN_ID" ]; then
        echo "Signing with the identity that signed $INSTALLED"
    else
        # One line per identity, deduplicated by SHA-1 (the same certificate can sit in two keychains).
        dev=$(security find-identity -v -p codesigning | grep '"Apple Development' | awk '!seen[$2]++' || true)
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
mkdir -p "$APP/Contents/Resources/licenses"
cp LICENSE THIRD-PARTY-NOTICES.md "$APP/Contents/Resources/"
cp licenses/FluidAudio-LICENSE.txt "$APP/Contents/Resources/licenses/"
cp web/index.html "$APP/Contents/Resources/"
cp Resources/walkie-talkie.svg "$APP/Contents/Resources/"
for b in .build/release/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
for f in .build/release/*.framework; do [ -e "$f" ] && cp -R "$f" "$APP/Contents/Frameworks/"; done
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Ten4" 2>/dev/null || true
codesign --force --deep --sign "$SIGN_ID" "$APP"
# Stop the running copy and wait (up to ~3 s) for it to exit: a new launch while it's still shutting down
# would be handed to the old process or lose the single-instance lock and quit.
pids=$(pgrep -x Ten4 || true)
if [ -n "$pids" ]; then
    kill $pids 2>/dev/null || true
    i=0
    while [ $i -lt 30 ]; do
        alive=
        for p in $pids; do kill -0 "$p" 2>/dev/null && alive=1; done
        [ -z "$alive" ] && break
        sleep 0.1
        i=$((i + 1))
    done
    if [ -n "$alive" ]; then echo "Warning: Ten4 still running after 3 s; the relaunch may not take." >&2; fi
fi
rm -rf "$INSTALLED"
mkdir -p ~/Applications
cp -R "$APP" ~/Applications/
echo "Installed $INSTALLED"
# Under an agent IDE (Orca sets ORCA_* variables), a copy launched from here is stopped when the agent
# ends, so leave the relaunch to a person. TEN4_RELAUNCH=1 relaunches anyway.
if [ "${TEN4_RELAUNCH:-}" != 1 ] && env | grep -q '^ORCA_'; then
    echo "Ten4 installed: reopen it from Applications (an agent-launched copy is stopped when the agent ends)"
    exit 0
fi
open "$INSTALLED" || echo "Note: couldn't relaunch Ten4 (no GUI session?); open $INSTALLED yourself."
