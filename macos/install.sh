#!/bin/zsh
# Builds UnlockCam from source, installs it to ~/Applications and starts it.
# Run again only after changing the code. Once installed it keeps running by
# itself: it starts at every login, survives sleep, and restarts if it dies.
set -e
cd "$(dirname "$0")"
ID="io.github.rkariman.unlockcam"
APP="$HOME/Applications/UnlockCam.app"

if ! command -v swiftc >/dev/null; then
  echo "Swift compiler not found. Install the Xcode Command Line Tools first:"
  echo "  xcode-select --install"
  exit 1
fi

echo "Building…"
mkdir -p build
swiftc -O -swift-version 5 -suppress-warnings Sources/main.swift Sources/Notifier.swift -o build/UnlockCam \
  -framework AppKit -framework AVFoundation -framework CoreLocation -framework Network

# Stop the running agent so the new build is picked up.
launchctl bootout gui/$(id -u)/$ID 2>/dev/null || true

mkdir -p "$HOME/Applications"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
cp build/UnlockCam "$APP/Contents/MacOS/UnlockCam"
codesign --force --sign - --identifier $ID "$APP" 2>/dev/null

# Installs the login agent and starts it (same as double-clicking the app).
"$APP/Contents/MacOS/UnlockCam" --register

echo
echo "✅ UnlockCam installed → $APP"
echo "   macOS will now ask for Camera and Location access — click Allow on both."
echo
echo "── Phone alerts (ntfy) ─────────────────────────────────────────"
"$APP/Contents/MacOS/UnlockCam" --topic
echo
echo "Then send yourself a test alert:"
echo "  ~/Applications/UnlockCam.app/Contents/MacOS/UnlockCam --notify-test"
