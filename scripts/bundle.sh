#!/bin/bash
# Builds Freefall and assembles build/Freefall.app.
#
#   scripts/bundle.sh                      release build, ad-hoc signed
#   CONFIG=debug scripts/bundle.sh         debug build
#   SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
#
# macOS ties Screen Recording and Accessibility permissions to an app's code signature. An ad-hoc
# signature changes on every build, so macOS asks again after each rebuild. Sign with a stable
# identity (SIGN_IDENTITY) while developing to keep the permissions you granted.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP="build/Freefall.app"

swift build -c "$CONFIG" --product Freefall
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/Freefall" "$APP/Contents/MacOS/Freefall"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# WebRTC for voice conversations. ditto keeps the framework's symlinks; the binary finds it through
# its @executable_path/../Frameworks rpath (see Package.swift).
ditto "$BIN_DIR/LiveKitWebRTC.framework" "$APP/Contents/Frameworks/LiveKitWebRTC.framework"

# Inside out: the embedded framework first, then the app.
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP/Contents/Frameworks/LiveKitWebRTC.framework"
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "Built $APP (signed with: $SIGN_IDENTITY)"
echo "Open it with: open $APP"
