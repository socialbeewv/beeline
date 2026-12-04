#!/bin/bash
# Builds Beeline and installs it to ~/Applications. Safe to run again after changes.
set -euo pipefail
cd "$(dirname "$0")"

echo "Building Beeline..."
if ! xcrun --find swift >/dev/null 2>&1; then
  if [ "${BEELINE_UPDATE:-}" = "1" ]; then echo "Command Line Tools missing"; exit 1; fi
  echo ""
  echo "Apple's free Command Line Tools are needed. An install window is opening."
  echo "Click Install, wait for it to finish, then run this again."
  xcode-select --install || true
  exit 1
fi

swift build -c release

APP="$HOME/Applications/Beeline.app"
pkill -x Beeline 2>/dev/null || true
for i in 1 2 3 4 5; do pgrep -x Beeline >/dev/null || break; sleep 1; done
pkill -9 -x Beeline 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Beeline "$APP/Contents/MacOS/Beeline"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/* "$APP/Contents/Resources/"
codesign --force --sign - "$APP"

open "$APP"
echo ""
echo "Done. Look for the gold B in your menu bar."
echo "macOS will ask for Accessibility: turn Beeline on in System Settings."
