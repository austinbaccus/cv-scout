; Makes dist\CV-Scout-Setup.exe from dist\app. build.ps1 runs it with Inno Setup 6.
; It installs for the user who runs it, so it needs no administrator.

[Setup]
AppId={{7B0C7E0B-52C5-4B0E-9C0F-5D1D7C4E8A36}
AppName=CV Scout
AppVersion={#Version}
AppVerName=CV Scout {#Version}
AppPublisher=CV Scout
AppPublisherURL=https://github.com/austinbaccus/cv-scout
VersionInfoVersion={#Version}
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\CV Scout
DisableDirPage=yes
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
OutputDir=dist
OutputBaseFilename=CV-Scout-Setup
SetupIconFile=src\App\icon.ico
UninstallDisplayIcon={app}\CV Scout.exe
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
; The app is asked to quit in another way, below.
CloseApplications=no

[InstallDelete]
; What an older version had and this one doesn't.
Type: files; Name: "{app}\*.dll"
Type: filesandordirs; Name: "{app}\docs"
Type: filesandordirs; Name: "{app}\instructions"
Type: filesandordirs; Name: "{app}\shared"

[Files]
Source: "dist\app\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{userprograms}\CV Scout"; Filename: "{app}\CV Scout.exe"

[Run]
Filename: "{app}\CV Scout.exe"; Description: "Open CV Scout"; Flags: nowait postinstall skipifsilent
Filename: "{app}\CV Scout.exe"; Flags: nowait; Check: IsUpdate

[Code]
const
  { The app has it for as long as it runs. }
  Running = 'CVScoutIsRunning';

{ Whether the app itself started this, to update. }
function IsUpdate: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/UPDATE') = 0 then Result := True;
end;

function HasQuit(Seconds: Integer): Boolean;
var
  Tries: Integer;
begin
  Tries := Seconds * 4;
  while CheckForMutexes(Running) and (Tries > 0) do
  begin
    Sleep(250);
    Tries := Tries - 1;
  end;
  Result := not CheckForMutexes(Running);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Patience: Integer;
begin
  Result := '';
  Patience := 0;
  if IsUpdate then Patience := 60;
  if not HasQuit(Patience) then
    Result := 'CV Scout is running. Right click its icon in the corner of the taskbar, choose Quit, and try again.';
end;

function InitializeUninstall: Boolean;
begin
  Result := HasQuit(0);
  if not Result then
    MsgBox('CV Scout is running. Right click its icon in the corner of the taskbar, choose Quit, and try again.', mbInformation, MB_OK);
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if (Step = usPostUninstall) and not UninstallSilent then
    MsgBox('Your jobs, applications and documents are still in ' + ExpandConstant('{localappdata}\CV Scout') + '. Delete that folder if you no longer want them.', mbInformation, MB_OK);
end;
