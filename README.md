# UnlockCam 📸

**Takes a photo of whoever types a wrong password on your Mac — and sends it to your phone.**

UnlockCam runs quietly in the background on macOS. Every time someone types the
wrong password on the lock screen, it snaps a webcam photo, stamps it with the
date, time and computer name, and pushes it to your phone as a notification —
with the Mac's location and a map link.

```
🚨 MacBook: WRONG PASSWORD on the lock screen
WRONG PASSWORD on the lock screen at Sat 28 Nov, 19:22:20
Mac is at: Via Example 2, 20100, Milan, Italy
GPS: 45.464211, 9.191383 (accuracy +/- 35 m)
📎 2026-11-28_19-22-20_failed.jpg        [Google Maps] [Apple Maps]
```

## Features

- 📷 **Photo on every wrong password** typed on the lock screen
- 🔓 **Photo on every unlock and login** too (saved locally, no notification)
- 🕒 **Stamped photos** — date, time, timezone, event, user and computer name
- 📱 **Push alerts to your phone** via [ntfy](https://ntfy.sh) — free, no account
- 📍 **Location in every alert** — street address + map buttons
- 📴 **Works offline** — alerts are queued and sent as soon as the Mac is back online
  (late alerts say so, and show where the Mac is *now*)
- ♾️ **Always on** — starts at every login, survives sleep, restarts itself if it crashes
- 🪶 **Tiny** — a single native Swift app, no dependencies, no Dock icon

## Requirements

- A Mac with a camera, running **macOS 13 Ventura or newer**
- **Xcode Command Line Tools** (for the Swift compiler). If you don't have them:
  ```bash
  xcode-select --install
  ```
- An iPhone or Android phone for alerts (optional)

## Install

```bash
git clone https://github.com/rKariman/unlockcam.git
cd unlockcam
./install.sh
```

The installer builds the app, puts it in `~/Applications/UnlockCam.app` and starts it.
macOS will then ask for two permissions — **click Allow on both**:

| Permission | Why |
|---|---|
| **Camera** | to take the photo |
| **Location** | to put the Mac's location in the alert (optional — alerts still work without it) |

> Didn't see the prompts? Open **System Settings › Privacy & Security › Camera**
> (and **Location Services**) and turn on **UnlockCam**.

That's it — it now runs forever in the background. You never need to run
`install.sh` again unless you change the code. If it ever gets turned off,
just **double-click UnlockCam** in `~/Applications` and it re-enables itself.

## Set up phone alerts (ntfy)

[ntfy](https://ntfy.sh) is a free, open-source push notification service. There's
no sign-up: your Mac publishes to a secret **topic** (like a private channel name)
and your phone subscribes to the same topic.

UnlockCam creates a random, unguessable topic for you on first run.

**1. Get your topic.** The installer prints it at the end. To see it again:

```bash
~/Applications/UnlockCam.app/Contents/MacOS/UnlockCam --topic
```

It looks like `unlockcam-3f9a1c…` (32 random characters).

**2. Install the ntfy app on your phone.**

- iPhone: [ntfy on the App Store](https://apps.apple.com/app/ntfy/id1625396347)
- Android: [ntfy on Google Play](https://play.google.com/store/apps/details?id=io.heckel.ntfy) or [F-Droid](https://f-droid.org/packages/io.heckel.ntfy/)

**3. Subscribe to your topic.** In the app tap **+** (“Subscribe to topic”), paste
your topic name, leave the server as `ntfy.sh`, and tap **Subscribe**.

> 💡 Turn on notifications for the ntfy app when your phone asks. Wrong-password
> alerts are sent with the **highest priority**, so they come through loud.
> On iPhone you can also allow ntfy to break through Focus modes.

**4. Send a test alert:**

```bash
~/Applications/UnlockCam.app/Contents/MacOS/UnlockCam --notify-test
```

You should get *“Test alert”* on your phone within a few seconds, including your
Mac's location.

**5. Try it for real:** lock your Mac (<kbd>Ctrl</kbd>+<kbd>Cmd</kbd>+<kbd>Q</kbd>),
type a wrong password once, then unlock. Your phone gets the photo within ~20
seconds (it waits a few seconds for the most accurate location).

### ⚠️ Keep your topic secret

On the public `ntfy.sh` server, **anyone who knows your topic name can read your
alerts** — including the photos. The random topic UnlockCam generates is
impossible to guess, so just don't share it. Photos you send are deleted from
ntfy.sh after a few hours.

### Optional: use your own ntfy server

Want the photos to never touch a public server? [Self-host ntfy](https://docs.ntfy.sh/install/)
(it runs fine on a Raspberry Pi) and point UnlockCam at it by editing
`~/Library/Application Support/UnlockCam/config.json`:

```json
{
  "server" : "https://ntfy.your-domain.com",
  "topic" : "unlockcam-3f9a1c…"
}
```

Then restart UnlockCam:

```bash
launchctl kickstart -k gui/$(id -u)/io.github.rkariman.unlockcam
```

> iPhone note: for instant notifications from a self-hosted server, set
> `upstream-base-url: "https://ntfy.sh"` in your server config
> ([details](https://docs.ntfy.sh/config/#ios-instant-notifications)) —
> only a wake-up ping goes through ntfy.sh, never your photos.

## Where things are

| What | Where |
|---|---|
| Photos + `captures.csv` index | `~/Pictures/UnlockCam/` |
| Settings (ntfy server/topic) | `~/Library/Application Support/UnlockCam/config.json` |
| Alerts waiting for internet | `~/Library/Application Support/UnlockCam/outbox/` |
| Log | `~/Library/Logs/UnlockCam.log` |
| The app | `~/Applications/UnlockCam.app` |

Photos are named like `2026-11-28_19-22-20_failed.jpg` — the event is one of
`failed`, `unlock` or `login`.

## Good to know (limitations)

- **The very first password after a cold boot can't be caught if FileVault is on.**
  That screen unlocks the encrypted disk *before macOS starts*, so no app can run
  there. Waking from sleep or a locked screen — the usual theft situation — works.
  (Keep FileVault on: it protects your data far more than a photo would.)
- **The green camera light turns on for ~1 second.** It's hardwired and can't be hidden.
- **No internet = no instant alert.** A Mac has no SIM card. Alerts are queued and
  sent the moment it gets online again. For location while offline, turn on
  **Find My Mac** (System Settings › your name › iCloud › Find My Mac) — it uses
  Apple's Bluetooth network and also enables Activation Lock.
- **Location is Wi-Fi based** — Macs have no GPS chip, so expect roughly ±20–60 m.
  Wi-Fi must be switched on (it doesn't need to be connected).
- **Unlock photos don't distinguish password, Touch ID or Apple Watch unlocks.**
- **Rebuilding resets permissions.** Every `./install.sh` produces a new ad-hoc
  signed build, so macOS may ask for Camera/Location again. Just click Allow.

## Troubleshooting

**No photos at all** — check the log: `tail -20 ~/Library/Logs/UnlockCam.log`.
If it says `no camera permission`, enable UnlockCam under
*Privacy & Security › Camera*. If the permission seems stuck, reset it and re-run
the installer:

```bash
tccutil reset Camera io.github.rkariman.unlockcam
./install.sh
```

**Is it running?**

```bash
launchctl print gui/$(id -u)/io.github.rkariman.unlockcam | grep state
```

**No phone alert** — run `--notify-test` (above). If that works but real alerts
don't arrive, look for `alert sent` / `alert send failed` in the log, and check
the `outbox` folder for queued alerts.

## Uninstall

```bash
./uninstall.sh
```

Your photos in `~/Pictures/UnlockCam` are kept. The script prints the command to
also delete settings and queued alerts.

## How it works

- A per-user **LaunchAgent** starts the app at login with `KeepAlive`, so launchd
  restarts it if it ever exits.
- **Wrong passwords** are detected by streaming the unified log for the lock
  screen's own `authFailWithMessage` event from `loginwindow` (other auth-failure
  messages also fire during normal unlocks, so they're ignored).
- **Unlocks** come from the `com.apple.screenIsUnlocked` distributed notification.
- Photos are taken with **AVFoundation** after a ~1 s warm-up so exposure settles.
  They're first written to the app's own folder (macOS can block writes to
  `~/Pictures` while the screen is locked) and copied to `~/Pictures` afterwards.
- Alerts go into an **on-disk outbox** that's flushed whenever the network comes
  up (`NWPathMonitor`), every minute, and right after a new alert. Each alert
  grabs a fresh **CoreLocation** fix and reverse-geocodes it to a street address.

All the code is in two files: [`Sources/main.swift`](Sources/main.swift) and
[`Sources/Notifier.swift`](Sources/Notifier.swift).

## Use it responsibly

UnlockCam is meant for **your own Mac**. If other people use your computer, let
them know it takes photos — recording people without their knowledge can be
illegal where you live.

## License

[MIT](LICENSE)
