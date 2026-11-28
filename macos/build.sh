#!/bin/zsh
# Builds build/UnlockCam.app (compiled, bundled and ad-hoc signed).
# Used by install.sh and by CI. Doesn't install or start anything.
#
#   ./build.sh                     normal build for this Mac
#   SHOW_WARNINGS=1 ./build.sh     print compiler warnings too
#   TARGET=arm64-apple-macos13.0 ./build.sh   build for another macOS version
#   UNIVERSAL=1 ./build.sh         Apple silicon + Intel, macOS 13+ (for the .pkg)
#   VERSION=1.2.0 ./build.sh       stamp a version into the app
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

sources=(Sources/main.swift Sources/Notifier.swift Sources/SettingsUI.swift)
frameworks=(-framework AppKit -framework AVFoundation -framework CoreLocation -framework Network -framework SwiftUI)

echo "Building…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
if [[ -n "$UNIVERSAL" ]]; then
  for arch in arm64 x86_64; do
    swiftc "${flags[@]}" -target $arch-apple-macos13.0 "${sources[@]}" -o build/UnlockCam-$arch "${frameworks[@]}"
  done
  lipo -create build/UnlockCam-arm64 build/UnlockCam-x86_64 -output "$APP/Contents/MacOS/UnlockCam"
  rm -f build/UnlockCam-arm64 build/UnlockCam-x86_64
else
  swiftc "${flags[@]}" "${sources[@]}" -o "$APP/Contents/MacOS/UnlockCam" "${frameworks[@]}"
fi
cp Info.plist "$APP/Contents/Info.plist"
if [[ -n "$VERSION" ]]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
fi
# App icon, drawn by a script (no binary image files in the repo).
mkdir -p "$APP/Contents/Resources"
rm -rf build/AppIcon.iconset
swift tools/make-icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier $ID "$APP" 2>/dev/null
echo "Built $APP"
