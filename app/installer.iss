; PriceHistory Feed installer (Inno Setup 6). Built by app\build.ps1, which passes
; /DAppVersion=... and expects the PyInstaller folder build in dist\PriceHistoryFeed.
; Per-user by default (no admin prompt, %LOCALAPPDATA%\Programs); the first page lets
; the user pick an install for all users instead.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#define AppName "PriceHistory Feed"
#define AppExe "PriceHistoryFeed.exe"

[Setup]
AppId={{6F0B7C52-2D4E-4F7B-9B8E-3C1A5E7D9F21}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=Price History
AppComments=Keeps the Price History addon's WoW: Forever prices current. Data by Umbral Market.
VersionInfoVersion={#AppVersion}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=dist
OutputBaseFilename=PriceHistoryFeed-Setup-{#AppVersion}
SetupIconFile=build\feed.ico
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
; The app is closed by [Code] below (it listens for a quit signal); don't also ask.
CloseApplications=no

[Tasks]
Name: autostart; Description: "Start {#AppName} when I sign in to Windows"; GroupDescription: "Startup:"
Name: desktopicon; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"; Flags: unchecked

[InstallDelete]
; A new build replaces the whole runtime folder, so no stale libraries stay behind.
Type: filesandordirs; Name: "{app}\_internal"

[Files]
Source: "dist\PriceHistoryFeed\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Parameters: "--autostart on"; Flags: runhidden waituntilterminated; Tasks: autostart
Filename: "{app}\{#AppExe}"; Parameters: "--autostart off"; Flags: runhidden waituntilterminated; Tasks: not autostart
Filename: "{app}\{#AppExe}"; Description: "Start {#AppName} now"; Flags: postinstall nowait skipifsilent
; A silent run is an update started by the app itself: back to the tray, no window.
Filename: "{app}\{#AppExe}"; Parameters: "--background"; Flags: nowait; Check: WizardSilent

[Code]
const
  EVENT_MODIFY_STATE = $0002;
  SYNCHRONIZE = $00100000;
  RUN_KEY = 'Software\Microsoft\Windows\CurrentVersion\Run';

function OpenEvent(Access: DWORD; Inherit: BOOL; Name: string): THandle;
  external 'OpenEventW@kernel32.dll stdcall';
function OpenMutex(Access: DWORD; Inherit: BOOL; Name: string): THandle;
  external 'OpenMutexW@kernel32.dll stdcall';
function SetEvent(H: THandle): BOOL;
  external 'SetEvent@kernel32.dll stdcall';
function CloseHandle(H: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

function AppRunning(): Boolean;
var
  H: THandle;
begin
  H := OpenMutex(SYNCHRONIZE, False, 'Local\PriceHistoryFeed');
  Result := H <> 0;
  if Result then CloseHandle(H);
end;

{ Ask the running app to quit; copies without the quit signal (1.0) are ended. }
procedure CloseApp();
var
  H: THandle;
  I, Code: Integer;
begin
  if not AppRunning() then Exit;
  H := OpenEvent(EVENT_MODIFY_STATE, False, 'Local\PriceHistoryFeed-quit');
  if H <> 0 then
  begin
    SetEvent(H);
    CloseHandle(H);
  end;
  for I := 1 to 50 do
  begin
    if not AppRunning() then Exit;
    Sleep(200);
  end;
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/IM {#AppExe} /F', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Sleep(500);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  CloseApp();
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  CloseApp();
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Value: string;
  Code: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    { Ask what else should go (the addon, its saved settings, the app's data) and remove
      what's ticked. The app does it, before its own files go; silent uninstalls keep all. }
    if not UninstallSilent() and FileExists(ExpandConstant('{app}\{#AppExe}')) then
      Exec(ExpandConstant('{app}\{#AppExe}'), '--uninstall-prompt', '', SW_SHOW, ewWaitUntilTerminated, Code);
    { Remove the Start with Windows entry if it points at this copy. }
    if RegQueryStringValue(HKCU, RUN_KEY, 'PriceHistoryFeed', Value) and
       (Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Value)) > 0) then
      RegDeleteValue(HKCU, RUN_KEY, 'PriceHistoryFeed');
  end;
end;
