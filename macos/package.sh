#!/bin/zsh
# Builds the macOS installer: build/UnlockCam-<version>.pkg
# (universal app for Apple silicon + Intel, macOS 13+).
#   ./package.sh            version from Info.plist
#   VERSION=1.2.0 ./package.sh
set -e
cd "$(dirname "$0")"
VERSION=${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)}
export VERSION UNIVERSAL=1
./build.sh

echo "Packaging…"
rm -rf build/pkgroot build/pkgres
mkdir -p build/pkgroot/Applications build/pkgres
ditto --norsrc --noextattr build/UnlockCam.app build/pkgroot/Applications/UnlockCam.app
xattr -cr build/pkgroot                 # no ._ metadata files in the package
export COPYFILE_DISABLE=1

# Always install to /Applications (never "relocate" onto another copy of the app).
pkgbuild --analyze --root build/pkgroot build/component.plist >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO build/component.plist

pkgbuild --root build/pkgroot --component-plist build/component.plist \
  --identifier io.github.rkariman.unlockcam.pkg --version "$VERSION" \
  --install-location / --scripts installer/scripts build/UnlockCam-component.pkg >/dev/null

cp installer/resources/*.html build/pkgres/
cp ../LICENSE build/pkgres/LICENSE.txt
sed "s/__VERSION__/$VERSION/" installer/distribution.xml > build/distribution.xml
productbuild --distribution build/distribution.xml --resources build/pkgres \
  --package-path build "build/UnlockCam-$VERSION.pkg" >/dev/null
rm -f build/UnlockCam-component.pkg
echo "Built build/UnlockCam-$VERSION.pkg"
