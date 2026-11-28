#Requires -RunAsAdministrator
<#
  Installs UnlockCam for Windows.
  Run from an ADMIN PowerShell in this folder:
      Set-ExecutionPolicy -Scope Process Bypass -Force; .\install.ps1
  Safe to run again (keeps your ntfy topic and photos).

  The .exe installer runs it as:  install.ps1 -LogFile <path>
  (writes everything to the log and exits with 1 on failure).
#>
param([string] $LogFile)
$ErrorActionPreference = 'Stop'
$Root   = Join-Path $env:ProgramData 'UnlockCam'
$Bin    = Join-Path $Root 'bin'
$Script = Join-Path $Root 'UnlockCam.ps1'
$Config = Join-Path $Root 'config.json'

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

if ($LogFile) { Start-Transcript -Path $LogFile -Force | Out-Null }
trap {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    if ($LogFile) { Stop-Transcript | Out-Null }
    exit 1
}

# ------------------------------------------------------------ files ----------
Step 'Installing files'
New-Item -ItemType Directory -Force -Path $Root, $Bin, (Join-Path $Root 'Photos'), (Join-Path $Root 'outbox') | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'UnlockCam.ps1') $Script -Force
Copy-Item (Join-Path $PSScriptRoot 'UnlockCam-Settings.ps1') (Join-Path $Root 'UnlockCam-Settings.ps1') -Force
$ico = @((Join-Path $PSScriptRoot 'assets\UnlockCam.ico'), (Join-Path $PSScriptRoot 'UnlockCam.ico')) | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($ico) { Copy-Item $ico (Join-Path $Root 'UnlockCam.ico') -Force }

# The script runs as SYSTEM, so ordinary users must not be able to change it:
# admins/SYSTEM full control, everyone else read-only.
icacls $Root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null

# ------------------------------------------------------------ ffmpeg ---------
Step 'Checking for ffmpeg (used to take the photo)'
$ff = Get-Command ffmpeg -ErrorAction SilentlyContinue
if (-not $ff) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'ffmpeg not found and winget is unavailable. Install ffmpeg from https://www.gyan.dev/ffmpeg/builds/ , add it to PATH, then re-run.'
    }
    Write-Host 'Installing ffmpeg with winget...'
    winget install --id Gyan.FFmpeg -e --accept-source-agreements --accept-package-agreements
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $ff = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if (-not $ff) {
        $ff = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $ff) { throw 'ffmpeg installed but not found - open a new PowerShell window and run install.ps1 again.' }
        $ffPath = $ff.FullName
    }
}
if (-not $ffPath) {
    $ffPath = $ff.Source
    $item = Get-Item $ffPath
    if ($item.LinkType -and $item.Target) { $ffPath = @($item.Target)[0] }   # winget creates a symlink
}
# Chocolatey's "ffmpeg.exe" is a small launcher that breaks when copied: use the real one.
if ($ffPath -match 'chocolatey\\bin') {
    $real = Get-ChildItem (Join-Path (Split-Path (Split-Path $ffPath)) 'lib') -Recurse -Filter ffmpeg.exe -ErrorAction SilentlyContinue |
            Where-Object FullName -notmatch '\\shims?\\' | Select-Object -First 1
    if ($real) { $ffPath = $real.FullName }
}
# SYSTEM can't see per-user installs, so keep a private copy.
Copy-Item $ffPath (Join-Path $Bin 'ffmpeg.exe') -Force
Write-Host "Using ffmpeg from $ffPath"

# ------------------------------------------------------------ config ---------
Step 'Setting up phone alerts (ntfy)'
if (-not (Test-Path $Config)) {
    $bytes = New-Object byte[] 16
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $topic = 'unlockcam-' + (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
    [pscustomobject]@{ server = 'https://ntfy.sh'; topic = $topic; camera = '' } |
        ConvertTo-Json | Set-Content $Config -Encoding UTF8
}
# The topic is a secret: only admins/SYSTEM may read the config.
icacls $Config /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null

# ------------------------------------------------------------ auditing -------
Step 'Turning on Windows logging of failed sign-ins'
# Subcategory "Logon" by GUID, so it works on every Windows language.
auditpol /set /subcategory:'{0CCE9215-69AE-11D9-BED3-505054503030}' /failure:enable | Out-Null

# ------------------------------------------------------------ camera privacy -
$cam = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam' -ErrorAction SilentlyContinue
if ($cam -and $cam.Value -eq 'Deny') {
    Write-Warning 'Camera access is turned OFF for this PC. Turn on Settings > Privacy & security > Camera > "Camera access" and "Let desktop apps access your camera".'
}

# ------------------------------------------------------------ tasks ----------
Step 'Creating scheduled tasks'
$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
function New-TaskXml([string] $triggers, [string] $arguments, [string] $policy) {
@"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Author>UnlockCam</Author><Description>UnlockCam - https://github.com/rKariman/unlockcam</Description></RegistrationInfo>
  <Triggers>$triggers</Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>$policy</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
    <Priority>4</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec><Command>$ps</Command><Arguments>-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "$Script" $arguments</Arguments></Exec>
  </Actions>
</Task>
"@
}
$q = '&lt;QueryList&gt;&lt;Query Id="0" Path="{0}"&gt;&lt;Select Path="{0}"&gt;*[System[(EventID={1})]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;'

$failedTriggers = "<EventTrigger><Enabled>true</Enabled><Subscription>$($q -f 'Security', 4625)</Subscription></EventTrigger>"
Register-ScheduledTask -TaskName 'UnlockCam - Wrong password' -TaskPath '\UnlockCam\' -Force `
    -Xml (New-TaskXml $failedTriggers '-Capture Failed' 'Queue') | Out-Null

$start = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$flushTriggers = @"
<BootTrigger><Enabled>true</Enabled><Delay>PT1M</Delay></BootTrigger>
<TimeTrigger><Enabled>true</Enabled><StartBoundary>$start</StartBoundary><Repetition><Interval>PT5M</Interval></Repetition></TimeTrigger>
<EventTrigger><Enabled>true</Enabled><Delay>PT15S</Delay><Subscription>$($q -f 'Microsoft-Windows-NetworkProfile/Operational', 10000)</Subscription></EventTrigger>
"@
Register-ScheduledTask -TaskName 'UnlockCam - Send queued alerts' -TaskPath '\UnlockCam\' -Force `
    -Xml (New-TaskXml $flushTriggers '-Flush' 'IgnoreNew') | Out-Null

# ------------------------------------------------------------ shortcut -------
Step 'Adding UnlockCam to the Start Menu'
$lnk = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\UnlockCam.lnk'
$sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sc.TargetPath = $ps
$sc.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $Root 'UnlockCam-Settings.ps1')`""
$sc.IconLocation = (Join-Path $Root 'UnlockCam.ico')
$sc.Description = 'UnlockCam settings'
$sc.WindowStyle = 7   # minimized: no console flash
$sc.Save()

# ------------------------------------------------------------ done -----------
Step 'Cameras'
& $Script -ListCameras

Step 'Phone alerts'
& $Script -Topic

Write-Host "`nUnlockCam is installed and active." -ForegroundColor Green
Write-Host @"

Next:
  1. Subscribe to the topic above in the ntfy app on your phone.
  2. Send a test alert:   & '$Script' -NotifyTest
  3. Take a test photo:   & '$Script' -Capture Test
  4. Try it for real: lock the PC (Win+L), type a wrong password/PIN, then sign in.

Photos: $Root\Photos      Log: $Root\UnlockCam.log
"@

if ($LogFile) { Stop-Transcript | Out-Null }
exit 0
