<#
  UnlockCam settings window for Windows.
  Opened from the Start Menu shortcut "UnlockCam" (asks for admin rights, because
  the settings and the protection tasks are admin-only).

    UnlockCam-Settings.ps1                 open the window
    UnlockCam-Settings.ps1 -RenderTo x.png draw the window to a PNG and exit (CI / docs)
#>
param([string] $RenderTo)

$ErrorActionPreference = 'Stop'
$Root       = Join-Path $env:ProgramData 'UnlockCam'
$Photos     = Join-Path $Root 'Photos'
$ConfigFile = Join-Path $Root 'config.json'
$Engine     = Join-Path $Root 'UnlockCam.ps1'
$Ffmpeg     = Join-Path $Root 'bin\ffmpeg.exe'
$Icon       = Join-Path $Root 'UnlockCam.ico'
$AuditGuid  = '{0CCE9215-69AE-11D9-BED3-505054503030}'

# ------------------------------------------------------------- elevation ----
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $RenderTo) {
    Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden `
        -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
    exit
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Reuse the camera / config functions from the engine script without running it.
if (Test-Path $Engine) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Engine, [ref]$null, [ref]$null)
    foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        . ([scriptblock]::Create($fn.Extent.Text))
    }
}

# ------------------------------------------------------------- status -------
function Get-Status {
    $s = [ordered]@{}
    $tasks = @(Get-ScheduledTask -TaskPath '\UnlockCam\' -ErrorAction SilentlyContinue | Where-Object State -ne 'Disabled')
    $s.Tasks = ($tasks.Count -ge 2)
    $s.Audit = $false
    try {
        $csv = auditpol /get /subcategory:"$AuditGuid" /r | ConvertFrom-Csv
        $s.Audit = ($csv.'Inclusion Setting' -match 'Failure')
    } catch {}
    $cam = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam' -ErrorAction SilentlyContinue
    $s.Camera = -not ($cam -and $cam.Value -eq 'Deny')
    $loc = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location' -ErrorAction SilentlyContinue
    $s.Location = -not ($loc -and $loc.Value -eq 'Deny')
    $s.Ffmpeg = Test-Path $Ffmpeg
    $s.Config = Test-Path $ConfigFile
    return $s
}

function Read-Config {
    if (Test-Path $ConfigFile) { return Get-Content $ConfigFile -Raw | ConvertFrom-Json }
    return [pscustomobject]@{ server = 'https://ntfy.sh'; topic = '(not installed)'; camera = '' }
}

function Save-Camera([string] $name) {
    $c = Read-Config
    if ($c.PSObject.Properties.Name -contains 'camera') { $c.camera = $name }
    else { $c | Add-Member -NotePropertyName camera -NotePropertyValue $name }
    $c | ConvertTo-Json | Set-Content $ConfigFile -Encoding UTF8
}

# ------------------------------------------------------------- UI helpers ---
$font      = New-Object System.Drawing.Font('Segoe UI', 9.5)
$fontBold  = New-Object System.Drawing.Font('Segoe UI Semibold', 10.5)
$fontTitle = New-Object System.Drawing.Font('Segoe UI Semibold', 13)
$fontSmall = New-Object System.Drawing.Font('Segoe UI', 8.5)
$fontMono  = New-Object System.Drawing.Font('Consolas', 9.5)
$green  = [System.Drawing.Color]::FromArgb(22, 163, 74)
$orange = [System.Drawing.Color]::FromArgb(217, 119, 6)
$grey   = [System.Drawing.Color]::FromArgb(100, 100, 110)

function New-Label($text, $x, $y, $w, $h, $f = $font, $color = $null) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.Location = New-Object System.Drawing.Point($x, $y)
    $l.Size = New-Object System.Drawing.Size($w, $h); $l.Font = $f
    if ($color) { $l.ForeColor = $color }
    return $l
}
function New-Button($text, $x, $y, $w = 120) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size($w, 28); $b.Font = $font
    return $b
}
function New-Group($text, $y, $h) {
    $g = New-Object System.Windows.Forms.GroupBox
    $g.Text = $text; $g.Font = $fontBold
    $g.Location = New-Object System.Drawing.Point(14, $y)
    $g.Size = New-Object System.Drawing.Size(500, $h)
    return $g
}

# ------------------------------------------------------------- window -------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'UnlockCam'
$form.ClientSize = New-Object System.Drawing.Size(528, 690)
$form.FormBorderStyle = 'FixedSingle'; $form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'; $form.Font = $font
$form.BackColor = [System.Drawing.Color]::White
if (Test-Path $Icon) { try { $form.Icon = New-Object System.Drawing.Icon($Icon) } catch {} }

$headline = New-Label '' 20 14 490 26 $fontTitle
$subline  = New-Label '' 20 42 490 36 $font $grey
$form.Controls.AddRange(@($headline, $subline))

# Status
$gStatus = New-Group 'Status' 84 150
$form.Controls.Add($gStatus)
$statusRows = @()
$rowDefs = @(
    @{ Key = 'Tasks';    Title = 'Background protection';     Ok = 'On - runs at every sign-in attempt'; Bad = 'Off - click Repair';                 Fix = 'Repair' },
    @{ Key = 'Audit';    Title = 'Failed sign-in logging';     Ok = 'On';                                Bad = 'Off - needed to detect wrong passwords'; Fix = 'Repair' },
    @{ Key = 'Camera';   Title = 'Camera access';              Ok = 'Allowed for desktop apps';          Bad = 'Blocked in Windows privacy settings';  Fix = 'Open Settings' },
    @{ Key = 'Location'; Title = 'Location (for alerts)';      Ok = 'Allowed';                           Bad = 'Optional - blocked';                   Fix = 'Open Settings' }
)
$y = 24
foreach ($d in $rowDefs) {
    $icon  = New-Label '' 14 $y 22 22 $fontBold
    $title = New-Label $d.Title 38 $y 200 20 $font
    $det   = New-Label '' 238 $y 150 20 $fontSmall $grey
    $btn   = New-Button $d.Fix 390 ($y - 4) 98
    $btn.Tag = $d.Key
    $gStatus.Controls.AddRange(@($icon, $title, $det, $btn))
    $statusRows += [pscustomobject]@{ Def = $d; Icon = $icon; Detail = $det; Button = $btn }
    $y += 30
}

# Phone alerts
$gPhone = New-Group 'Phone alerts (ntfy)' 242 162
$form.Controls.Add($gPhone)
$gPhone.Controls.Add((New-Label "1. Install the ntfy app on your phone (App Store / Google Play)." 14 24 470 20))
$gPhone.Controls.Add((New-Label "2. In ntfy tap +, and enter this topic:" 14 46 470 20))
$topicBox = New-Object System.Windows.Forms.TextBox
$topicBox.Location = New-Object System.Drawing.Point(14, 70); $topicBox.Size = New-Object System.Drawing.Size(300, 24)
$topicBox.Font = $fontMono; $topicBox.ReadOnly = $true; $topicBox.UseSystemPasswordChar = $true
$btnShow = New-Button 'Show' 322 68 76
$btnCopy = New-Button 'Copy' 404 68 84
$btnTest = New-Button 'Send test alert' 14 104 140
$testMsg = New-Label '' 162 110 330 20 $fontSmall $grey
$gPhone.Controls.AddRange(@($topicBox, $btnShow, $btnCopy, $btnTest, $testMsg))
$gPhone.Controls.Add((New-Label 'Keep the topic secret: anyone who has it can see your alerts.' 14 136 470 18 $fontSmall $grey))

# Camera
$gCam = New-Group 'Camera' 412 92
$form.Controls.Add($gCam)
$camBox = New-Object System.Windows.Forms.ComboBox
$camBox.DropDownStyle = 'DropDownList'
$camBox.Location = New-Object System.Drawing.Point(14, 26); $camBox.Size = New-Object System.Drawing.Size(300, 24)
$btnPhoto = New-Button 'Take test photo' 322 24 166
$camMsg = New-Label 'Automatic tries the built-in camera first and skips infrared / virtual cameras.' 14 60 474 20 $fontSmall $grey
$gCam.Controls.AddRange(@($camBox, $btnPhoto, $camMsg))

# Recent photos
$gPhotos = New-Group 'Recent photos' 512 128
$form.Controls.Add($gPhotos)
$thumbs = New-Object System.Windows.Forms.ImageList
$thumbs.ImageSize = New-Object System.Drawing.Size(96, 72); $thumbs.ColorDepth = 'Depth24Bit'
$list = New-Object System.Windows.Forms.ListView
$list.Location = New-Object System.Drawing.Point(14, 22); $list.Size = New-Object System.Drawing.Size(474, 98)
$list.LargeImageList = $thumbs; $list.View = 'LargeIcon'; $list.BorderStyle = 'None'; $list.Font = $fontSmall
$noPhotos = New-Label 'No photos yet. Try it: lock the PC (Win+L) and type a wrong password.' 14 30 474 20 $font $grey
$gPhotos.Controls.AddRange(@($noPhotos, $list))

# Footer
$btnFolder = New-Button 'Open photos folder' 14 650 150
$btnAbout  = New-Button 'About' 170 650 80
$btnUninst = New-Button 'Uninstall...' 418 650 96
$form.Controls.AddRange(@($btnFolder, $btnAbout, $btnUninst))

# ------------------------------------------------------------- refresh ------
function Update-View {
    $st = Get-Status
    foreach ($r in $statusRows) {
        $ok = [bool]$st[$r.Def.Key]
        $r.Icon.Text = $(if ($ok) { [char]0x2714 } else { '!' })
        $r.Icon.ForeColor = $(if ($ok) { $green } else { $orange })
        $r.Detail.Text = $(if ($ok) { $r.Def.Ok } else { $r.Def.Bad })
        $r.Button.Visible = -not $ok
    }
    $allGood = $st.Tasks -and $st.Audit -and $st.Camera -and $st.Ffmpeg -and $st.Config
    if ($allGood) {
        $headline.Text = 'UnlockCam is protecting this PC'; $headline.ForeColor = [System.Drawing.Color]::Black
        $subline.Text = 'A photo is taken whenever someone types a wrong password or PIN at the sign-in or lock screen.'
    } else {
        $headline.Text = 'UnlockCam needs your attention'; $headline.ForeColor = $orange
        $subline.Text = $(if (-not $st.Config) { 'UnlockCam is not installed yet - run the installer.' } else { 'Fix the items below so photos can be taken.' })
    }

    $cfg = Read-Config
    $topicBox.Text = $cfg.topic

    $camBox.Items.Clear()
    [void]$camBox.Items.Add('Automatic (best camera)')
    $names = @()
    if ((Get-Command Get-RankedCameras -ErrorAction SilentlyContinue) -and (Test-Path $Ffmpeg) -and $st.Config) {
        try { $names = @(Get-RankedCameras | ForEach-Object Name) } catch {}
    }
    foreach ($n in $names) { [void]$camBox.Items.Add($n) }
    $camBox.SelectedIndex = 0
    if ($cfg.camera) {
        $i = $camBox.Items.IndexOf($cfg.camera); if ($i -gt 0) { $camBox.SelectedIndex = $i }
    }

    $list.Items.Clear(); $thumbs.Images.Clear()
    $files = @()
    if (Test-Path $Photos) { $files = @(Get-ChildItem $Photos -Filter *.jpg | Sort-Object Name -Descending | Select-Object -First 8) }
    foreach ($f in $files) {
        try {
            $img = [System.Drawing.Image]::FromFile($f.FullName)
            $thumbs.Images.Add($f.Name, $img.GetThumbnailImage(96, 72, $null, [IntPtr]::Zero)); $img.Dispose()
            $p = $f.BaseName -split '_'
            $label = if ($p.Count -eq 3) { "$($p[0].Substring(5)) $($p[1].Substring(0,5).Replace('-',':')) $(if ($p[2] -eq 'failed') {'wrong pw'} else {$p[2]})" } else { $f.Name }
            $item = $list.Items.Add($label, $f.Name); $item.Tag = $f.FullName
        } catch {}
    }
    $list.Visible = ($files.Count -gt 0); $noPhotos.Visible = -not $list.Visible
}

# ------------------------------------------------------------- background jobs
# Long actions run in a job so the window doesn't freeze.
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500
$script:job = $null; $script:jobDone = $null
$timer.Add_Tick({
    if ($script:job -and $script:job.State -ne 'Running') {
        $out = (Receive-Job $script:job -ErrorAction SilentlyContinue | Out-String).Trim()
        $failed = $script:job.State -eq 'Failed'
        Remove-Job $script:job -Force; $script:job = $null; $timer.Stop()
        & $script:jobDone $out $failed
        $btnTest.Enabled = $true; $btnPhoto.Enabled = $true
    }
})
function Start-EngineJob([string[]] $engineArgs, [scriptblock] $done) {
    if ($script:job) { return }
    $btnTest.Enabled = $false; $btnPhoto.Enabled = $false
    $script:jobDone = $done
    $script:job = Start-Job -ScriptBlock {
        param($engine, $a)
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $engine @a 2>&1
        if ($LASTEXITCODE) { throw "exit $LASTEXITCODE" }
    } -ArgumentList $Engine, $engineArgs
    $timer.Start()
}

# ------------------------------------------------------------- events -------
foreach ($r in $statusRows) {
    $r.Button.Add_Click({
        param($sender)
        switch ($sender.Tag) {
            'Camera'   { Start-Process 'ms-settings:privacy-webcam' }
            'Location' { Start-Process 'ms-settings:privacy-location' }
            default {
                $installer = Join-Path $PSScriptRoot 'install.ps1'
                if (-not (Test-Path $installer)) { $installer = Join-Path ${env:ProgramFiles} 'UnlockCam\install.ps1' }
                Start-Process powershell.exe -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$installer`""
                Update-View
            }
        }
    })
}
$btnShow.Add_Click({
    $topicBox.UseSystemPasswordChar = -not $topicBox.UseSystemPasswordChar
    $btnShow.Text = $(if ($topicBox.UseSystemPasswordChar) { 'Show' } else { 'Hide' })
})
$btnCopy.Add_Click({ [System.Windows.Forms.Clipboard]::SetText($topicBox.Text); $testMsg.Text = 'Topic copied.' })
$btnTest.Add_Click({
    $testMsg.Text = 'Sending... (finding location, up to 15 s)'
    Start-EngineJob @('-NotifyTest') {
        param($out, $failed)
        $testMsg.Text = $(if ($failed) { 'Could not send - are you online?' } else { 'Sent - check your phone.' })
    }
})
$camBox.Add_SelectionChangeCommitted({
    Save-Camera $(if ($camBox.SelectedIndex -le 0) { '' } else { [string]$camBox.SelectedItem })
    $camMsg.Text = 'Saved.'
})
$btnPhoto.Add_Click({
    $camMsg.Text = 'Taking a photo...'
    Start-EngineJob @('-Capture', 'Test') {
        param($out, $failed)
        $camMsg.Text = $(if ($failed) { 'Could not take a photo - see UnlockCam.log.' } else { 'Done - the photo was also sent to your phone.' })
        Update-View
    }
})
$list.Add_ItemActivate({ if ($list.SelectedItems.Count) { Start-Process $list.SelectedItems[0].Tag } })
$btnFolder.Add_Click({ New-Item -ItemType Directory -Force $Photos | Out-Null; Start-Process explorer.exe $Photos })
$btnAbout.Add_Click({ Start-Process 'https://github.com/rKariman/unlockcam' })
$btnUninst.Add_Click({
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Uninstall UnlockCam?`n`nIt stops taking photos and sending alerts. Your photos are kept.",
        'UnlockCam', 'YesNo', 'Warning')
    if ($answer -ne 'Yes') { return }
    $uninstaller = Get-ChildItem (Join-Path ${env:ProgramFiles} 'UnlockCam') -Filter 'unins*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($uninstaller) { Start-Process $uninstaller.FullName }
    else { Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'uninstall.ps1')`"" }
    $form.Close()
})
$form.Add_Activated({ if (-not $script:job) { Update-View } })

# ------------------------------------------------------------- run ----------
Update-View
if ($RenderTo) {
    # Child controls only get created when the window is shown, so show it off-screen.
    $form.StartPosition = 'Manual'
    $form.Location = New-Object System.Drawing.Point(-3000, -3000)
    $form.ShowInTaskbar = $false
    $form.Show()
    for ($i = 0; $i -lt 10; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
    $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
    $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
    $bmp.Save($RenderTo, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    "Rendered $RenderTo"
    exit 0
}
[void]$form.ShowDialog()
