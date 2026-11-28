#Requires -RunAsAdministrator
<#
  Removes UnlockCam for Windows. Photos are kept unless you pass -DeletePhotos.
      .\uninstall.ps1
      .\uninstall.ps1 -DeletePhotos
#>
param([switch] $DeletePhotos)
$Root = Join-Path $env:ProgramData 'UnlockCam'

Get-ScheduledTask -TaskPath '\UnlockCam\' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
try {   # remove the now-empty "UnlockCam" folder from Task Scheduler
    $svc = New-Object -ComObject Schedule.Service; $svc.Connect()
    $svc.GetFolder('\').DeleteFolder('UnlockCam', 0)
} catch {}

Remove-Item (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\UnlockCam.lnk') -Force -ErrorAction SilentlyContinue

if (Test-Path $Root) {
    if ($DeletePhotos) {
        Remove-Item $Root -Recurse -Force
    } else {
        Get-ChildItem $Root -Exclude 'Photos' | Remove-Item -Recurse -Force
    }
}

Write-Host 'UnlockCam removed.' -ForegroundColor Green
if (-not $DeletePhotos -and (Test-Path "$Root\Photos")) { Write-Host "Photos kept in $Root\Photos" }
Write-Host @'
Failed sign-in logging was left on (it's harmless and other tools may use it).
To turn it off:
  auditpol /set /subcategory:"{0CCE9215-69AE-11D9-BED3-505054503030}" /failure:disable
'@
