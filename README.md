# UnlockCam 📸

[![macOS build](https://github.com/rKariman/unlockcam/actions/workflows/macos-build.yml/badge.svg)](https://github.com/rKariman/unlockcam/actions/workflows/macos-build.yml)
[![Windows tests](https://github.com/rKariman/unlockcam/actions/workflows/windows-tests.yml/badge.svg)](https://github.com/rKariman/unlockcam/actions/workflows/windows-tests.yml)

**Takes a photo of whoever types a wrong password on your computer — and sends it to your phone.**

Works on **macOS** and **Windows**. UnlockCam runs quietly in the background.
Every time someone types the wrong password, it snaps a webcam photo, stamps it
with the date, time and computer name, and pushes it to your phone as a
notification — with the computer's location and a map link.

```
🚨 MacBook: WRONG PASSWORD on the lock screen
WRONG PASSWORD on the lock screen at Sat 28 Nov, 19:22:20
Mac is at: Via Example 2, 20100, Milan, Italy
GPS: 45.464211, 9.191383 (accuracy +/- 35 m)
📎 2026-11-28_19-22-20_failed.jpg        [Google Maps] [Apple Maps]
```

## Features

- 📷 **Photo on every wrong password** at the lock / sign-in screen
- 🕒 **Stamped photos** — date, time, timezone, event and computer name
- 📱 **Push alerts to your phone** via [ntfy](https://ntfy.sh) — free, no account
- 📍 **Location in every alert** with map buttons
- 📴 **Works offline** — alerts are queued and sent as soon as the computer is back online
- 🎥 **Finds the right camera** — prefers the built-in webcam, skips virtual (OBS…)
  and infrared cameras, falls back to the next camera if one fails, or uses the
  one you choose
- ♾️ **Always on** — starts by itself, survives sleep and restarts

|  | macOS | Windows |
|---|:-:|:-:|
| Photo on wrong password | ✅ | ✅ (password and PIN) |
| Photo on every unlock / login | ✅ | — |
| Shows which account was tried | — | ✅ |
| Works at the first sign-in after boot | ❌ with FileVault¹ | ✅ (unless BitLocker pre-boot PIN is on) |
| Street address in alert | ✅ | coordinates + map link |
| Built with | Swift (native app) | PowerShell + ffmpeg |

¹ See [Good to know](#good-to-know-limitations).

---

## Install on macOS

**Needs:** macOS 13 Ventura or newer, and the Xcode Command Line Tools:

```bash
xcode-select --install
```

Then:

```bash
git clone https://github.com/rKariman/unlockcam.git
cd unlockcam/macos
./install.sh
```

The installer builds the app into `~/Applications/UnlockCam.app` and starts it.
macOS then asks for **Camera** and **Location** access — **click Allow on both**.
(Didn't see the prompts? *System Settings › Privacy & Security › Camera* and
*Location Services* → turn on **UnlockCam**.)

It now runs forever in the background — you don't need `install.sh` again unless
you change the code. If it's ever turned off, double-click **UnlockCam** in
`~/Applications`.

**Commands** (`UC=~/Applications/UnlockCam.app/Contents/MacOS/UnlockCam`):

| | |
|---|---|
| `$UC --topic` | show your ntfy topic |
| `$UC --notify-test` | send a test alert to your phone |
| `$UC --list-cameras` | which cameras will be tried, in order |

**Files:** photos in `~/Pictures/UnlockCam/`, settings in
`~/Library/Application Support/UnlockCam/config.json`, log in
`~/Library/Logs/UnlockCam.log`.

**Uninstall:** `./uninstall.sh` (photos are kept).

---

## Install on Windows

> 🧪 **The Windows version is new and not yet widely tested.** If something
> doesn't work, please [open an issue](https://github.com/rKariman/unlockcam/issues)
> with the last lines of `C:\ProgramData\UnlockCam\UnlockCam.log`.

**Needs:** Windows 10 or 11, a webcam, and an **administrator** account.
[ffmpeg](https://ffmpeg.org) is installed automatically with `winget` if you don't have it.

1. [Download the ZIP](https://github.com/rKariman/unlockcam/archive/refs/heads/main.zip)
   (or `git clone`) and extract it.
2. Open **PowerShell as administrator** (Start → type *PowerShell* → *Run as administrator*).
3. Go to the `windows` folder and run the installer:

```powershell
cd "$HOME\Downloads\unlockcam-main\windows"
Set-ExecutionPolicy -Scope Process Bypass -Force
.\install.ps1
```

The installer:
- copies UnlockCam to `C:\ProgramData\UnlockCam` (locked so only admins can change it)
- turns on Windows' logging of failed sign-ins (needed to detect them)
- creates two scheduled tasks under *Task Scheduler › UnlockCam*: one runs on every
  failed sign-in, one sends queued alerts (every 5 min, at startup and when a
  network connects)
- prints your cameras and your ntfy topic

Make sure **Settings › Privacy & security › Camera › "Let desktop apps access your
camera"** is on. For location in alerts, also turn on **Location**.

**Commands** (admin PowerShell, `$UC = "$env:ProgramData\UnlockCam\UnlockCam.ps1"`):

| | |
|---|---|
| `& $UC -Topic` | show your ntfy topic |
| `& $UC -NotifyTest` | send a test alert to your phone |
| `& $UC -ListCameras` | which cameras will be tried, in order |
| `& $UC -Capture Test` | take a test photo (and send it) |

**Files:** everything is in `C:\ProgramData\UnlockCam\` — `Photos\`,
`config.json`, `UnlockCam.log`, `outbox\` (alerts waiting for internet).

**Uninstall:** `.\uninstall.ps1` in an admin PowerShell (photos are kept; add
`-DeletePhotos` to remove them too).

---

## Set up phone alerts (ntfy)

[ntfy](https://ntfy.sh) is a free, open-source push notification service. There's
no sign-up: your computer publishes to a secret **topic** (like a private channel
name) and your phone subscribes to the same topic. UnlockCam creates a random,
unguessable topic for you when you install it.

**1. Get your topic.** The installer prints it. To see it again use the
`--topic` (Mac) / `-Topic` (Windows) command above. It looks like
`unlockcam-3f9a1c…` (32 random characters).

**2. Install the ntfy app on your phone:**
[iPhone](https://apps.apple.com/app/ntfy/id1625396347) ·
[Android (Google Play)](https://play.google.com/store/apps/details?id=io.heckel.ntfy) ·
[Android (F-Droid)](https://f-droid.org/packages/io.heckel.ntfy/)

**3. Subscribe.** In the app tap **+** (*Subscribe to topic*), paste your topic,
leave the server as `ntfy.sh`, tap **Subscribe**. Allow notifications when asked.
Wrong-password alerts use the **highest priority**, so they come through loud.

**4. Send a test alert** with `--notify-test` / `-NotifyTest`. It should arrive in
a few seconds.

**5. Try it for real:** lock your computer (Mac: <kbd>Ctrl</kbd>+<kbd>Cmd</kbd>+<kbd>Q</kbd>,
Windows: <kbd>Win</kbd>+<kbd>L</kbd>), type a wrong password once, then unlock.
The photo arrives within ~20 seconds (it waits a moment for the best location).

> ### ⚠️ Keep your topic secret
> On the public `ntfy.sh` server **anyone who knows your topic can read your
> alerts**, including the photos. The random topic can't be guessed — just don't
> share it. Photos are deleted from ntfy.sh after a few hours.

### Using several computers

Put the **same topic** in each computer's `config.json` to get all alerts in one
subscription, or keep separate topics and subscribe to each.

### Optional: your own ntfy server

Want photos to never touch a public server? [Self-host ntfy](https://docs.ntfy.sh/install/)
(runs fine on a Raspberry Pi) and set `"server"` in `config.json`:

```json
{
  "server": "https://ntfy.your-domain.com",
  "topic": "unlockcam-3f9a1c…",
  "camera": ""
}
```

Then restart UnlockCam — Mac: `launchctl kickstart -k gui/$(id -u)/io.github.rkariman.unlockcam`;
Windows: nothing to do, it's read on every run.

> iPhone + self-hosted: set `upstream-base-url: "https://ntfy.sh"` in your server
> config ([details](https://docs.ntfy.sh/config/#ios-instant-notifications)) —
> only a wake-up ping goes via ntfy.sh, never your photos.

---

## Choosing the camera

Computers often have more than one "camera": the built-in webcam, a USB webcam,
a phone used as a webcam, virtual cameras from OBS or Snap Camera, and on many
Windows laptops a separate **infrared camera** for Windows Hello (it only shows
a dark grey image).

UnlockCam tries them **in this order**, and if one fails or returns a black
image (closed privacy shutter, camera busy…) it moves on to the next:

1. the camera named in `config.json` → `"camera"` (if you set one)
2. built-in cameras
3. other webcams (USB, phone)
4. *never:* virtual and infrared cameras (unless you name one in the config)

See the order on your computer with `--list-cameras` / `-ListCameras`:

```
Cameras UnlockCam will try, in order:
  1. FaceTime HD Camera
  2. Galaxy A52 Camera
Skipped (virtual/infrared):
  - OBS Virtual Camera
```

To force a specific camera, put part of its name in `config.json`, e.g.
`"camera": "Logitech"`.

---

## Good to know (limitations)

- **Mac + FileVault: the very first password after a cold boot can't be caught.**
  That screen unlocks the encrypted disk *before macOS starts*, so no app can run.
  Waking from sleep or a locked screen — the usual theft situation — works.
  Keep FileVault on anyway: it protects your data far more than a photo would.
  (Windows doesn't have this problem unless you use a BitLocker pre-boot PIN.)
- **The camera light turns on for about a second.** It's hardwired and can't be hidden.
- **No internet = no instant alert.** Laptops have no SIM card. Alerts are queued
  and sent the moment the computer is online again — late alerts say so and show
  where the computer is *now*. For tracking while offline, turn on **Find My Mac**
  / **Find my device** (Windows).
- **Location is Wi-Fi based** on most laptops (no GPS chip) — expect roughly
  ±20–60 m. Wi-Fi must be switched on (it doesn't need to be connected).
- **Windows: picture passwords / fingerprint / face failures** may not be logged
  as failed sign-ins, so they may not trigger a photo. Passwords and PINs do.
- **Mac: rebuilding resets permissions.** Each `./install.sh` makes a new ad-hoc
  signed build, so macOS may ask for Camera/Location again. Just click Allow.

## Troubleshooting

**macOS**
- Log: `tail -20 ~/Library/Logs/UnlockCam.log`
- `no camera permission` → *Privacy & Security › Camera* → enable UnlockCam. If stuck:
  `tccutil reset Camera io.github.rkariman.unlockcam && ./install.sh`
- Is it running? `launchctl print gui/$(id -u)/io.github.rkariman.unlockcam | grep state`

**Windows**
- Log: `Get-Content $env:ProgramData\UnlockCam\UnlockCam.log -Tail 20` (admin PowerShell)
- Test the camera on its own: `& $UC -Capture Test`
- No photo but the log says *failed sign-in detected* → check camera privacy
  settings and `-ListCameras`.
- Nothing in the log at all → check the tasks exist in *Task Scheduler › UnlockCam*
  and that failed sign-ins appear in *Event Viewer › Windows Logs › Security*
  (event ID **4625**).

**Both:** no phone alert → run the notify test. If that works but real alerts
don't arrive, look for `alert sent` / `alert send failed` in the log and check
the `outbox` folder.

## How it works

**macOS** (`macos/Sources`, Swift)
- A per-user LaunchAgent starts the app at login with `KeepAlive`.
- Wrong passwords: streams the unified log for the lock screen's own
  `authFailWithMessage` event from `loginwindow`.
- Unlocks: the `com.apple.screenIsUnlocked` notification.
- Photos via AVFoundation; written to the app's own folder first (macOS can block
  `~/Pictures` while locked), then copied to `~/Pictures`.
- Location via CoreLocation + reverse geocoding.

**Windows** (`windows/UnlockCam.ps1`, PowerShell)
- A scheduled task (as SYSTEM) triggers on Security event **4625**; only
  interactive, unlock and cached sign-ins (logon types 2, 7, 11) count, so network
  / RDP brute-force noise is ignored.
- Photos via ffmpeg (DirectShow), stamped with System.Drawing.
- Location via the Windows Location API.

**Both:** alerts go into an on-disk **outbox** that's flushed when the network
comes up, periodically, and right after a new alert.

## Tests

Both versions are checked by GitHub Actions on every change.

**macOS** — build the app and run the smoke tests (no camera, permissions or
network needed; uses a throwaway home folder, so your real settings aren't touched):

```bash
./macos/build.sh
./macos/tests/smoke-test.sh
```

They check the app bundle and its signature, the `--topic` and `--list-cameras`
commands, and that the config file is created privately. CI also compiles for
**macOS 13 on Apple silicon and Intel** to make sure nothing newer slips in.

**Windows** — runs anywhere PowerShell runs (no camera, admin rights or ffmpeg
needed). It checks that the scripts parse, the camera list parsing and ranking,
alert formatting, the offline queue, and the Task Scheduler XML the installer creates:

```bash
pwsh -File windows/tests/Run-Tests.ps1
```

On Windows you can also run it with the built-in `powershell` (5.1); CI runs both.

## Use it responsibly

UnlockCam is meant for **your own computer**. If other people use it, let them
know it takes photos — recording people without their knowledge can be illegal
where you live.

## License

[MIT](LICENSE)
