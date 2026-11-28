#!/bin/zsh
# Removes UnlockCam. Your photos (~/Pictures/UnlockCam) are kept.
ID="io.github.rkariman.unlockcam"
launchctl bootout gui/$(id -u)/$ID 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$ID.plist"
rm -rf "$HOME/Applications/UnlockCam.app"
pkill -f 'log stream --style compact --predicate process == "loginwindow"' 2>/dev/null || true
echo "UnlockCam removed. Photos in ~/Pictures/UnlockCam were kept."
echo "To also delete settings, queued alerts and the ntfy topic:"
echo "  rm -rf ~/Library/Application\\ Support/UnlockCam ~/Library/Logs/UnlockCam.log"
