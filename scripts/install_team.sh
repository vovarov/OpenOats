#!/usr/bin/env bash
set -euo pipefail

# Builds Cashew (our OpenOats fork) from source and installs it to /Applications/Cashew.app.
# Usage (from the repo root):  ./scripts/install_team.sh
# Needs the Xcode Command Line Tools (`xcode-select --install`).
# Signs with a local certificate (created once by setup_signing.sh), so macOS keeps the Microphone, System Audio
# and Accessibility permissions across updates: allow them once after the first install.

cd "$(dirname "$0")/.."

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Swift isn't installed. Run: xcode-select --install" >&2
  exit 1
fi

./scripts/setup_signing.sh
IDENTITY="OpenOats Local Signing"

SKIP_SIGN=1 SKIP_INSTALL=1 ./scripts/build_swift_app.sh

APP=dist/Cashew.app
# No hardened runtime: it's for notarized Developer ID builds, and its library validation would refuse the bundled
# Sparkle framework under a self-signed certificate.
codesign --force --sign "$IDENTITY" "$APP/Contents/MacOS/oats"
codesign --force --deep --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

for name in Cashew OpenOats; do osascript -e "tell application \"$name\" to quit" >/dev/null 2>&1 || true; done
sleep 1
rm -rf /Applications/OpenOats.app /Applications/Cashew.app # OpenOats.app: this fork's name before Cashew
cp -R "$APP" /Applications/
xattr -dr com.apple.quarantine /Applications/Cashew.app 2>/dev/null || true
open /Applications/Cashew.app
echo "Installed /Applications/Cashew.app"
