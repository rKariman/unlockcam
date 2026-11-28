; Inno Setup script for the UnlockCam Windows installer (UnlockCam-Setup-<version>.exe).
; Build:  iscc /DAppVersion=1.0.0 windows\installer\UnlockCam.iss
; CI builds it automatically (see .github/workflows/windows-tests.yml).

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
AppId={{6F0B8A0E-5C1D-4E43-9B7E-2B3C55A1D9C4}
AppName=UnlockCam
AppVersion={#AppVersion}
AppVerName=UnlockCam {#AppVersion}
AppPublisher=UnlockCam (open source)
AppPublisherURL=https://github.com/rKariman/unlockcam
AppSupportURL=https://github.com/rKariman/unlockcam/issues
DefaultDirName={commonpf}\UnlockCam
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
LicenseFile=..\..\LICENSE
SetupIconFile=..\assets\UnlockCam.ico
UninstallDisplayIcon={app}\UnlockCam.ico
UninstallDisplayName=UnlockCam
WizardStyle=modern
OutputDir=..\..\dist
OutputBaseFilename=UnlockCam-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes

[Files]
Source: "..\UnlockCam.ps1";          DestDir: "{app}"; Flags: ignoreversion
Source: "..\UnlockCam-Settings.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\install.ps1";            DestDir: "{app}"; Flags: ignoreversion
Source: "..\uninstall.ps1";          DestDir: "{app}"; Flags: ignoreversion
Source: "..\assets\UnlockCam.ico";   DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE";             DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion

[Run]
Filename: "powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{commonappdata}\UnlockCam\UnlockCam-Settings.ps1"""; \
  Description: "Open UnlockCam"; Flags: postinstall nowait skipifsilent runhidden

[UninstallRun]
Filename: "powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\uninstall.ps1"""; \
  Flags: runhidden waituntilterminated; RunOnceId: "UnlockCamUninstall"

[Code]
// Runs install.ps1 (scheduled tasks, ffmpeg, auditing, Start Menu shortcut)
// and stops with a clear message if it fails.
procedure CurStepChanged(CurStep: TSetupStep);
var
  ResultCode: Integer;
  LogPath: String;
begin
  if CurStep = ssPostInstall then
  begin
    LogPath := ExpandConstant('{app}\install.log');
    WizardForm.StatusLabel.Caption := 'Setting up protection (this can take a minute: it downloads ffmpeg)...';
    if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
                '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\install.ps1') +
                '" -LogFile "' + LogPath + '"',
                ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ResultCode)
       or (ResultCode <> 0) then
    begin
      SuppressibleMsgBox('UnlockCam could not finish setting up protection.' + #13#10#13#10 +
                         'Details are in:' + #13#10 + LogPath + #13#10#13#10 +
                         'You can try again from the UnlockCam window (Repair).',
                         mbError, MB_OK, IDOK);
    end;
  end;
end;
