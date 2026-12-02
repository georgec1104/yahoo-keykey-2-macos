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
# Remove the update feed and its key as well: with them present, "Check for Updates…" would offer
# the upstream release as an update to this build. Without a feed Sparkle cannot start at all.
/usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$APP/Contents/Info.plist" 2>/dev/null || true
codesign --force --sign - "$APP"
codesign --verify --deep "$APP"
sudo rm -rf "$DEST"
sudo ditto "$APP" "$DEST"
# root:wheel and not user-writable, as upstream's own installer does (App/SystemInstall.swift):
# a bundle the user can write to would let any user-level process replace the input method.
sudo chown -R root:wheel "$DEST"
sudo chmod -R -N "$DEST"
sudo chmod -R a+rX,go-w "$DEST"
sudo xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
killall YahooKeyKey2 2>/dev/null || true
echo "Installed $DEST. Switch to another input method and back to load it."
