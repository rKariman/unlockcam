<#
  UnlockCam for Windows
  Takes a webcam photo when someone types a wrong password / PIN at the Windows
  sign-in or lock screen, stamps it with date and time, and sends it to your
  phone via ntfy (https://ntfy.sh). Alerts are queued when offline and sent once
  the PC is back online.

  Normally run by Scheduled Tasks created by install.ps1 (as SYSTEM):
    -Capture Failed   triggered by Security event 4625 (failed sign-in)
    -Flush          every 5 min, at startup and whenever a network connects

  Handy commands (run in an admin PowerShell):
    .\UnlockCam.ps1 -ListCameras     which cameras will be tried, in order
    .\UnlockCam.ps1 -Topic           show your ntfy topic
    .\UnlockCam.ps1 -NotifyTest      send a test alert to your phone
    .\UnlockCam.ps1 -Capture Test      take a test photo (and alert)
#>
[CmdletBinding()]
param(
    [ValidateSet('Failed', 'Test')] [string] $Capture,
    [switch] $Flush,
    [switch] $ListCameras,
    [switch] $Topic,
    [switch] $NotifyTest
)

$ErrorActionPreference = 'Stop'
$Root      = Join-Path $env:ProgramData 'UnlockCam'
$Photos    = Join-Path $Root 'Photos'
$Outbox    = Join-Path $Root 'outbox'
$LogFile   = Join-Path $Root 'UnlockCam.log'
$Ffmpeg    = Join-Path $Root 'bin\ffmpeg.exe'
$ConfigFile = Join-Path $Root 'config.json'
$LockFile  = Join-Path $Root 'last-shot.txt'
$SeenFile  = Join-Path $Root 'last-event.txt'   # RecordId of the last handled 4625 event
$Cooldown  = 4   # seconds: one photo per burst of failure events

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
foreach ($d in $Root, $Photos, $Outbox) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null } }

function Write-Log([string] $msg) {
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    Write-Verbose $line
}

function Get-Config {
    if (Test-Path $ConfigFile) { return Get-Content $ConfigFile -Raw | ConvertFrom-Json }
    throw "No config at $ConfigFile - run install.ps1 first."
}

# ---------------------------------------------------------------- cameras ----

# Every camera worth trying, best first:
#   1. the one named in config.json "camera" (if set)
#   2. built-in cameras   3. other webcams
# Infrared (Windows Hello) and virtual cameras (OBS, Snap...) are skipped -
# they don't show the person's face.
function Get-RankedCameras {
    $cfg = Get-Config
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = & $Ffmpeg -hide_banner -list_devices true -f dshow -i dummy 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $prev }
    $names = New-Object System.Collections.Generic.List[string]
    $inVideo = $false
    foreach ($l in $out) {
        if ($l -match 'Alternative name') { continue }
        # Newer ffmpeg:  [dshow @ ...] "Integrated Camera" (video)
        if ($l -match '"(.+?)"\s+\(video\)') { $names.Add($Matches[1]); continue }
        # Older ffmpeg: a "DirectShow video devices" section header, then names
        if ($l -match 'DirectShow video devices') { $inVideo = $true; continue }
        if ($l -match 'DirectShow audio devices') { $inVideo = $false; continue }
        if ($inVideo -and $l -match '"(.+?)"') { $names.Add($Matches[1]) }
    }
    $skip    = 'virtual|obs|snap camera|manycam|xsplit|ndi|camtwist|mmhmm|\bir\b|infrared|hello'
    $builtIn = 'integrated|built-?in|internal|front|hd user facing|facetime|hp (hd|wide|true)|lenovo|easycamera|chicony|realtek|azurewave|bison|sunplus'
    $ranked = foreach ($n in ($names | Select-Object -Unique)) {
        $r = 2
        if ($cfg.camera -and $n -like "*$($cfg.camera)*") { $r = 0 }
        elseif ($n -match $skip) { $r = 9 }
        elseif ($n -match $builtIn) { $r = 1 }
        [pscustomobject]@{ Name = $n; Rank = $r }
    }
    return @($ranked | Sort-Object Rank)
}

# Grabs one frame (after ~1 s so exposure settles). Returns $true on a usable photo.
function Invoke-Capture([string] $camera, [string] $file) {
    if (Test-Path $file) { Remove-Item $file -Force }
    # Skip the first 30 frames so exposure/white balance can settle.
    $ffArgs = '-hide_banner -loglevel error -f dshow -i "video={0}" -vf select=gte(n\,30) -frames:v 1 -q:v 3 -y "{1}"' -f $camera, $file
    $p = Start-Process -FilePath $Ffmpeg -ArgumentList $ffArgs -NoNewWindow -PassThru
    if (-not $p.WaitForExit(15000)) { try { $p.Kill() } catch {}; return $false }
    if (-not (Test-Path $file) -or (Get-Item $file).Length -lt 5000) { return $false }
    # Reject black frames (privacy shutter closed, IR camera, camera still waking up).
    Add-Type -AssemblyName System.Drawing
    $img = [System.Drawing.Bitmap]::FromFile($file)
    try {
        $sum = 0; $n = 0
        for ($x = 0; $x -lt $img.Width; $x += [Math]::Max(1, [int]($img.Width / 20))) {
            for ($y = 0; $y -lt $img.Height; $y += [Math]::Max(1, [int]($img.Height / 20))) {
                $c = $img.GetPixel($x, $y); $sum += ($c.R + $c.G + $c.B) / 3; $n++
            }
        }
    } finally { $img.Dispose() }
    return (($sum / [Math]::Max(1, $n)) -gt 12)
}

# ---------------------------------------------------------------- stamping ---

function Add-Stamp([string] $file, [string] $evt, [datetime] $when, [string] $account) {
    Add-Type -AssemblyName System.Drawing
    $src = [System.Drawing.Image]::FromFile($file)
    $bmp = New-Object System.Drawing.Bitmap $src
    $src.Dispose()
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.TextRenderingHint = 'AntiAlias'
    $size = [Math]::Max(12, $bmp.Height / 26)
    $barH = [int]($size * 3.2)
    $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(150, 0, 0, 0))),
                     0, $bmp.Height - $barH, $bmp.Width, $barH)
    $big   = New-Object System.Drawing.Font('Segoe UI Semibold', $size, [System.Drawing.GraphicsUnit]::Pixel)
    $small = New-Object System.Drawing.Font('Segoe UI', $size * 0.75, [System.Drawing.GraphicsUnit]::Pixel)
    $tz = [TimeZoneInfo]::Local.StandardName
    $line1 = $when.ToString('dddd d MMMM yyyy  HH:mm:ss') + "  $tz"
    $label = if ($evt -eq 'failed') { 'WRONG PASSWORD ATTEMPT' } else { 'Test capture' }
    if ($account) { $label += "  (account: $account)" }
    $line2 = "$label  -  $env:COMPUTERNAME"
    $pad = $size * 0.6
    $g.DrawString($line1, $big, [System.Drawing.Brushes]::White, $pad, $bmp.Height - $barH + $pad * 0.5)
    $color = if ($evt -eq 'failed') { [System.Drawing.Brushes]::OrangeRed } else { [System.Drawing.Brushes]::Gainsboro }
    $g.DrawString($line2, $small, $color, $pad, $bmp.Height - $size * 1.25 - $pad * 0.5)
    $g.Dispose()
    $codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
    $ep = New-Object System.Drawing.Imaging.EncoderParameters 1
    $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), 85L
    $tmp = "$file.stamped.jpg"
    $bmp.Save($tmp, $codec, $ep); $bmp.Dispose()
    Move-Item $tmp $file -Force
}

# ---------------------------------------------------------------- location ---

# Best effort: Windows location (Wi-Fi based on most laptops, GPS if the PC has one).
# Needs Settings > Privacy & security > Location turned on.
function Get-PcLocation {
    try {
        Add-Type -AssemblyName System.Device
        $w = New-Object System.Device.Location.GeoCoordinateWatcher([System.Device.Location.GeoPositionAccuracy]::High)
        $w.Start($true)
        $best = $null
        $deadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $deadline) {
            $c = $w.Position.Location
            if (-not $c.IsUnknown -and (-not $best -or $c.HorizontalAccuracy -lt $best.HorizontalAccuracy)) { $best = $c }
            if ($best -and $best.HorizontalAccuracy -le 20) { break }
            Start-Sleep -Milliseconds 500
        }
        $w.Stop()
        return $best
    } catch { return $null }
}

# ---------------------------------------------------------------- alerts -----

function ConvertTo-Ascii([string] $s) {
    $n = $s.Normalize([Text.NormalizationForm]::FormD)
    -join ($n.ToCharArray() | Where-Object { [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne 'NonSpacingMark' } |
           ForEach-Object { if ([int]$_ -lt 128) { $_ } else { '?' } })
}

function Add-ToOutbox([string] $evt, [datetime] $when, [string] $photo, [string] $note) {
    $job = [pscustomobject]@{ event = $evt; time = $when.ToString('o'); photo = $photo; note = $note }
    $name = '{0}_{1}.json' -f $when.ToString('yyyyMMddHHmmssfff'), $evt
    $job | ConvertTo-Json | Set-Content -Path (Join-Path $Outbox $name) -Encoding UTF8
}

function Send-Alert($job, [int] $queued) {
    $cfg = Get-Config
    # PowerShell 7 already turns ISO strings from JSON into DateTime; 5.1 doesn't.
    $when = if ($job.time -is [datetime]) { $job.time } else {
        [datetime]::Parse($job.time, [Globalization.CultureInfo]::InvariantCulture,
                          [Globalization.DateTimeStyles]::RoundtripKind) }
    $fmt = 'ddd d MMM, HH:mm:ss'
    $label = switch ($job.event) { 'failed' { 'WRONG PASSWORD at the sign-in screen' } 'test' { 'Test alert' } default { $job.event } }
    $lines = @("$label at $($when.ToString($fmt))")
    if (((Get-Date) - $when).TotalSeconds -gt 120) { $lines += "Delivered late - the PC was offline until $((Get-Date).ToString($fmt))" }
    if ($job.note) { $lines += $job.note }
    $headers = @{
        'X-Title'    = ConvertTo-Ascii "$($env:COMPUTERNAME): $label"
        'X-Priority' = $(if ($job.event -eq 'failed') { '5' } else { '3' })
        'X-Tags'     = $(if ($job.event -eq 'failed') { 'rotating_light,camera' } else { 'computer' })
    }
    $loc = Get-PcLocation
    if ($loc) {
        $lat = $loc.Latitude.ToString('F6', [Globalization.CultureInfo]::InvariantCulture)
        $lon = $loc.Longitude.ToString('F6', [Globalization.CultureInfo]::InvariantCulture)
        $lines += "GPS: $lat, $lon (accuracy +/- $([int]$loc.HorizontalAccuracy) m)"
        $google = "https://www.google.com/maps/search/?api=1&query=$lat%2C$lon"
        $headers['X-Click'] = $google
        $headers['X-Actions'] = "view, Google Maps, $google"
    } else {
        $lines += 'Location unavailable (turn on Location in Windows privacy settings)'
    }
    if ($queued -gt 1) { $lines += "$($queued - 1) more queued alert(s) coming" }

    $uri = "$($cfg.server.TrimEnd('/'))/$($cfg.topic)"
    if ($job.photo -and (Test-Path $job.photo)) {
        $headers['X-Message']  = ConvertTo-Ascii ($lines -join '\n')   # ntfy turns \n into newlines
        $headers['X-Filename'] = Split-Path $job.photo -Leaf
        Invoke-WebRequest -Uri $uri -Method Put -InFile $job.photo -Headers $headers -UseBasicParsing -TimeoutSec 60 | Out-Null
    } else {
        $body = [Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))
        Invoke-WebRequest -Uri $uri -Method Put -Body $body -Headers $headers -UseBasicParsing -TimeoutSec 60 | Out-Null
    }
}

# Sends every queued alert, oldest first. Stops at the first failure (offline).
function Send-Outbox {
    $mutex = New-Object System.Threading.Mutex($false, 'Global\UnlockCamOutbox')
    try { $got = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $got = $true }
    if (-not $got) { $mutex.Dispose(); return }   # another run is already flushing
    try {
        $files = @(Get-ChildItem $Outbox -Filter *.json | Sort-Object Name)
        $i = 0
        foreach ($f in $files) {
            $job = Get-Content $f.FullName -Raw | ConvertFrom-Json
            try {
                Send-Alert $job ($files.Count - $i)
                Remove-Item $f.FullName -Force
                Write-Log "alert sent: $($job.event) $($job.time)"
                $i++
            } catch {
                Write-Log "alert send failed (will retry): $($_.Exception.Message)"
                break
            }
        }
    } finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

# ---------------------------------------------------------------- events -----

# Only count failures typed at this PC: interactive (2), unlock (7) and
# cached interactive (11) sign-ins. Network/RDP brute-force noise is ignored.
function Get-RecentLocalFailure {
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4625; StartTime = (Get-Date).AddSeconds(-90) } -MaxEvents 20
    } catch { return $null }
    # Each failure only counts once, even if several task runs see it.
    $seen = 0L
    if (Test-Path $SeenFile) { try { $seen = [long](Get-Content $SeenFile -Raw).Trim() } catch {} }
    $hit = $null
    foreach ($e in ($ev | Sort-Object RecordId)) {
        if ($e.RecordId -le $seen) { continue }
        $seen = $e.RecordId
        $logonType = [int]$e.Properties[10].Value
        if ($logonType -in 2, 7, 11) {
            $hit = [pscustomobject]@{ Time = $e.TimeCreated; Account = [string]$e.Properties[5].Value }
        }
    }
    Set-Content $SeenFile $seen
    return $hit
}

function Invoke-Snap([string] $evt, [string] $account) {
    $now = Get-Date
    $last = [datetime]::MinValue
    if (Test-Path $LockFile) { try { $last = [datetime]::Parse((Get-Content $LockFile -Raw).Trim()) } catch {} }
    if (($now - $last).TotalSeconds -lt $Cooldown) { return }   # same burst of failure events
    Set-Content $LockFile $now.ToString('o')

    $file = Join-Path $Photos ('{0}_{1}.jpg' -f $now.ToString('yyyy-MM-dd_HH-mm-ss'), $evt)
    $ok = $false
    foreach ($cam in Get-RankedCameras) {
        if ($cam.Rank -ge 9) { continue }
        if (Invoke-Capture $cam.Name $file) { Write-Log "photo from '$($cam.Name)'"; $ok = $true; break }
        Write-Log "camera '$($cam.Name)' gave no usable photo - trying next"
    }
    if ($ok) {
        Add-Stamp $file $evt $now $account
        Write-Log "saved $file"
    } else {
        Write-Log 'no camera produced a photo - sending alert without one'
        $file = $null
    }
    $note = if ($account) { "Account tried: $account" } else { $null }
    Add-ToOutbox $evt $now $file $note
    Send-Outbox
}

# ---------------------------------------------------------------- main -------

try {
    if ($ListCameras) {
        $cams = Get-RankedCameras
        'Cameras UnlockCam will try, in order:'
        $i = 1; foreach ($c in $cams | Where-Object Rank -lt 9) { "  $i. $($c.Name)"; $i++ }
        $skipped = $cams | Where-Object Rank -ge 9
        if ($skipped) { 'Skipped (infrared/virtual):'; foreach ($c in $skipped) { "  - $($c.Name)" } }
        ''
        "To force one, add  `"camera`": `"<part of its name>`"  to $ConfigFile"
    }
    elseif ($Topic) {
        $cfg = Get-Config
        "ntfy server: $($cfg.server)"
        "ntfy topic:  $($cfg.topic)"
        ''
        'On your phone: install the ntfy app, tap +, enter the topic above.'
        "Or open this link on the phone: $($cfg.server.TrimEnd('/'))/$($cfg.topic)"
        'Keep the topic secret - anyone who knows it can read your alerts.'
    }
    elseif ($NotifyTest) {
        Send-Alert ([pscustomobject]@{ event = 'test'; time = (Get-Date).ToString('o'); photo = $null;
                                      note = 'If you can read this, UnlockCam alerts work.' }) 1
        'Test alert sent - check your phone.'
    }
    elseif ($Capture -eq 'Failed') {
        $f = Get-RecentLocalFailure
        if ($f) { Write-Log "failed sign-in detected (account: $($f.Account))"; Invoke-Snap 'failed' $f.Account }
    }
    elseif ($Capture -eq 'Test') {
        Invoke-Snap 'test' $null
        "Done - see $Photos and $LogFile"
    }
    elseif ($Flush) {
        Send-Outbox
    }
    else {
        Get-Help $PSCommandPath
    }
} catch {
    Write-Log "error: $($_.Exception.Message)"
    throw
}
