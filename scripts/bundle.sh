#!/bin/bash
# Builds Freefall and assembles build/Freefall.app.
#
#   scripts/bundle.sh                      release build, ad-hoc signed
#   CONFIG=debug scripts/bundle.sh         debug build
#   SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
#   INSTALL=1 SIGN_IDENTITY=… scripts/bundle.sh   also install to ~/Applications/Freefall.app
#
# macOS ties Screen Recording and Accessibility permissions to an app's code signature. An ad-hoc
# signature changes on every build, so macOS asks again after each rebuild. Sign with a stable
# identity (SIGN_IDENTITY) while developing to keep the permissions you granted.
#
# INSTALL=1 quits any running Freefall and replaces ~/Applications/Freefall.app (or INSTALL_DIR) in
# place, so builds from every checkout become the same app: System Settings lists one Freefall, and
# Freefall's drag tile always points at that copy. Ad-hoc builds still lose permissions there.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
INSTALL="${INSTALL:-0}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
APP="build/Freefall.app"
BUNDLE_ID="io.github.ajevans99.Freefall"

swift build -c "$CONFIG" --product Freefall
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/Freefall" "$APP/Contents/MacOS/Freefall"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# WebRTC for voice conversations. ditto keeps the framework's symlinks; the binary finds it through
# its @executable_path/../Frameworks rpath (see Package.swift).
ditto "$BIN_DIR/LiveKitWebRTC.framework" "$APP/Contents/Frameworks/LiveKitWebRTC.framework"

# Inside out: the embedded framework first, then the app.
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP/Contents/Frameworks/LiveKitWebRTC.framework"
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "Built $APP (signed with: $SIGN_IDENTITY)"

if [ "$INSTALL" != "1" ]; then
  echo "Open it with: open $APP"
  exit 0
fi

if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "warning: ad-hoc signed. macOS will ask for permissions again after every install." >&2
fi

# Quit politely (the standard quit Apple event, which needs no Automation permission) and wait.
is_running() {
  [ "$(osascript -e "application id \"$BUNDLE_ID\" is running" 2>/dev/null)" = "true" ]
}
for _ in $(seq 1 50); do
  is_running || break
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  sleep 0.2
done
if is_running; then
  echo "error: Freefall is still running. Quit it and try again." >&2
  exit 1
fi

TARGET="$INSTALL_DIR/Freefall.app"
mkdir -p "$INSTALL_DIR"
rm -rf "$TARGET"
ditto "$APP" "$TARGET"
codesign --verify --strict "$TARGET"
echo "Installed $TARGET"
echo "Open it with: open \"$TARGET\""
