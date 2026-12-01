#!/usr/bin/env bash
set -euo pipefail

# Builds this fork from source and installs it to /Applications, for teammates without an Apple Developer ID build.
# Usage (from the repo root):  ./scripts/install_team.sh
# Needs the Xcode Command Line Tools (`xcode-select --install`). The app is ad-hoc signed: macOS may ask for the
# microphone, system audio and Accessibility permissions again after each reinstall.

cd "$(dirname "$0")/.."

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Swift isn't installed. Run: xcode-select --install" >&2
  exit 1
fi

SKIP_SIGN=1 SKIP_INSTALL=1 ./scripts/build_swift_app.sh

APP=dist/OpenOats.app
codesign --force --sign - "$APP/Contents/MacOS/oats"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

osascript -e 'tell application "OpenOats" to quit' >/dev/null 2>&1 || true
sleep 1
rm -rf /Applications/OpenOats.app
cp -R "$APP" /Applications/
xattr -dr com.apple.quarantine /Applications/OpenOats.app 2>/dev/null || true
open /Applications/OpenOats.app
echo "Installed /Applications/OpenOats.app"
