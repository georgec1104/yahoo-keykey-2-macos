#!/bin/bash
# Install the locally built app (run ./tools/build-app.sh first) over the system copy.
# This fork runs with Sparkle automatic updates OFF, so an upstream release never replaces
# the local build; build-app.sh resets those keys, so they are set again here before signing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/YahooKeyKey2.app"
DEST="/Library/Input Methods/YahooKeyKey2.app"
[ -d "$APP" ] || { echo "Build first: ./tools/build-app.sh" >&2; exit 1; }
plutil -replace SUEnableAutomaticChecks -bool NO "$APP/Contents/Info.plist"
plutil -replace SUAutomaticallyUpdate -bool NO "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --deep "$APP"
sudo rm -rf "$DEST"
sudo ditto "$APP" "$DEST"
sudo xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
killall YahooKeyKey2 2>/dev/null || true
echo "Installed $DEST. Switch to another input method and back to load it."
