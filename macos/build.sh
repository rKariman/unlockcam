#!/bin/zsh
# Builds build/UnlockCam.app (compiled, bundled and ad-hoc signed).
# Used by install.sh and by CI. Doesn't install or start anything.
#
#   ./build.sh                     normal build for this Mac
#   SHOW_WARNINGS=1 ./build.sh     print compiler warnings too
#   TARGET=arm64-apple-macos13.0 ./build.sh   build for another macOS version
set -e
cd "$(dirname "$0")"
ID="io.github.rkariman.unlockcam"
APP="build/UnlockCam.app"

if ! command -v swiftc >/dev/null; then
  echo "Swift compiler not found. Install the Xcode Command Line Tools first:"
  echo "  xcode-select --install"
  exit 1
fi

flags=(-O -swift-version 5)
[[ -n "$SHOW_WARNINGS" ]] || flags+=(-suppress-warnings)
[[ -n "$TARGET" ]] && flags+=(-target "$TARGET")

echo "Building…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc "${flags[@]}" Sources/main.swift Sources/Notifier.swift -o "$APP/Contents/MacOS/UnlockCam" \
  -framework AppKit -framework AVFoundation -framework CoreLocation -framework Network
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - --identifier $ID "$APP" 2>/dev/null
echo "Built $APP"
