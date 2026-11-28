#!/bin/zsh
# Smoke tests for a built build/UnlockCam.app (run ./build.sh first).
# Needs no camera, permissions or network, so it runs in CI as well as locally.
# Uses a throwaway HOME, so it never touches your real UnlockCam settings.
cd "$(dirname "$0")/.."
APP="build/UnlockCam.app"
BIN="$APP/Contents/MacOS/UnlockCam"
ID="io.github.rkariman.unlockcam"
pass=0; fail=0
check() {  # check "name" command...
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then print -P "%F{green}PASS%f  $name"; ((pass++))
  else print -P "%F{red}FAIL%f  $name"; ((fail++)); fi
}
contains() { grep -Eq -- "$2" <<< "$1"; }   # contains "text" 'regex'
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }

[[ -x "$BIN" ]] || { echo "No build found - run ./build.sh first"; exit 1; }

echo "== Bundle"
check "Info.plist is valid"                    plutil -lint Info.plist
check "bundle identifier is $ID"               test "$(plist CFBundleIdentifier)" = "$ID"
check "has camera usage text"                  test -n "$(plist NSCameraUsageDescription)"
check "has location usage text"                test -n "$(plist NSLocationUsageDescription)"
check "runs without a Dock icon (LSUIElement)" test "$(plist LSUIElement)" = "true"
check "executable name matches the binary"     test "$(plist CFBundleExecutable)" = "UnlockCam"
check "code signature is valid"                codesign --verify --strict "$APP"
check "signed with identifier $ID"             sh -c "codesign -dv '$APP' 2>&1 | grep -q 'Identifier=$ID'"

echo "== Commands"
TMPHOME=$(mktemp -d)
trap 'rm -rf "$TMPHOME"' EXIT
cfg="$TMPHOME/Library/Application Support/UnlockCam/config.json"
out=$(HOME="$TMPHOME" CFFIXED_USER_HOME="$TMPHOME" "$BIN" --topic 2>/dev/null)
check "--topic prints a random 32-character topic" contains "$out" 'ntfy topic: +unlockcam-[0-9a-f]{32}$'
check "--topic uses ntfy.sh by default"        contains "$out" 'ntfy server: https://ntfy\.sh'
check "--topic matches the saved config"       contains "$(cat "$cfg" 2>/dev/null)" "$(grep -oE 'unlockcam-[0-9a-f]{32}' <<< "$out")"
check "config.json created"                    test -f "$cfg"
check "config.json is private (600)"           test "$(stat -f %Lp "$cfg")" = "600"
out2=$(HOME="$TMPHOME" CFFIXED_USER_HOME="$TMPHOME" "$BIN" --topic 2>/dev/null)
check "topic stays the same on the next run"   test "$out" = "$out2"
cams=$(HOME="$TMPHOME" CFFIXED_USER_HOME="$TMPHOME" "$BIN" --list-cameras 2>/dev/null); rc=$?
check "--list-cameras runs"                    test $rc -eq 0
check "--list-cameras prints the camera order" contains "$cams" 'Cameras UnlockCam will try'
tried=$(awk '/will try/{f=1;next} /^Skipped/{f=0} f' <<< "$cams")
check "--list-cameras never offers OBS/virtual cams" sh -c '! printf "%s" "$1" | grep -qiE "virtual|obs"' _ "$tried"

png="$TMPHOME/settings.png"
HOME="$TMPHOME" CFFIXED_USER_HOME="$TMPHOME" "$BIN" --render-ui "$png" >/dev/null 2>&1
check "settings window renders"                test -s "$png"
w=$(sips -g pixelWidth "$png" 2>/dev/null | awk '/pixelWidth/{print $2}')
check "settings window is full width (520pt)"  test "$w" = "520" -o "$w" = "1040"   # 1x or Retina

echo
echo "$pass passed, $fail failed"
(( fail == 0 ))
