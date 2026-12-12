; Ohm for Windows, installed for the person running Setup, with no
; administrator: the app in %LOCALAPPDATA%\Ohm\Application, its Start menu
; shortcut, its Uninstall entry, and its registration as a browser.
;
; Scripts/package-windows.py stages the Application folder (the engine,
; the core, the interface and update.json) and compiles this script:
;
;   ISCC /DOhmVersion=0.10.170 /DOhmBuild=1170 /DOhmSource=<staged folder>
;        /DOhmOutput=<folder> /DOhmOutputName=<name> Ohm.iss
;
; Ohm's registration follows Chromium's own layout (ShellUtil in
; chrome/installer/util) with the install mode windows-branding.patch gives
; Ohm and no per-user suffix, so the engine finds itself registered and
; reads whether it is the default browser the way Chromium does: the client
; "Ohm", the ProgIDs "OhmHTM" and "OhmPDF", and the app user model ID
; "Ohm" its windows carry. It declares the links and documents the Mac app
; declares, plus the images Chromium opens.
;
; An update runs this silently (/VERYSILENT /update=1 /relaunch=1) once Ohm
; has quit: Setup waits for Ohm's processes to end, installs, and opens
; Ohm again. Uninstalling keeps the person's browsing data
; (%LOCALAPPDATA%\Ohm\User Data) unless they ask to delete it, or pass
; /deletedata=1 to a silent uninstall.

#ifndef OhmVersion
  #error Pass /DOhmVersion=<marketing version>
#endif
#ifndef OhmBuild
  #error Pass /DOhmBuild=<build number>
#endif
#ifndef OhmSource
  #error Pass /DOhmSource=<staged Application folder>
#endif
#ifndef OhmOutput
  #define OhmOutput "."
#endif
#ifndef OhmOutputName
  #define OhmOutputName "Ohm-Setup"
#endif

#define OhmRoot "{localappdata}\Ohm"
#define OhmExe "chrome.exe"
#define OhmClient "Software\Clients\StartMenuInternet\Ohm"
#define OhmCapabilities OhmClient + "\Capabilities"

[Setup]
AppId=Ohm
AppName=Ohm
AppVersion={#OhmVersion}
AppVerName=Ohm {#OhmVersion}
AppPublisher=the original authors (see NOTICE)
AppPublisherURL=https://ohm.invalid/
AppSupportURL=https://github.com/0xCUB3/ohm/issues
AppUpdatesURL=https://ohm.invalid/
VersionInfoVersion={#OhmVersion}.{#OhmBuild}
VersionInfoProductVersion={#OhmVersion}
VersionInfoDescription=Ohm Setup
VersionInfoCompany=the original authors (see NOTICE)
VersionInfoCopyright=Copyright the original authors (see NOTICE)
DefaultDirName={#OhmRoot}\Application
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
WizardStyle=modern
SetupIconFile=..\..\OhmEngines\Chromium\Layers\Windows\Overlay\chrome\app\theme\ohm\win\ohm.ico
UninstallDisplayIcon={app}\{#OhmExe},0
UninstallDisplayName=Ohm
SetupMutex=OhmSetup
; Setup itself waits for Ohm to quit, so the Restart Manager's own page
; never asks to close it.
CloseApplications=no
RestartApplications=no
ChangesAssociations=yes
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes
OutputDir={#OhmOutput}
OutputBaseFilename={#OhmOutputName}
#ifdef OhmSignTool
SignTool=ohm
SignedUninstaller=yes
#endif

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
SetupAppTitle=Install Ohm
SetupWindowTitle=Install Ohm
FinishedHeadingLabel=Ohm is installed
FinishedLabelNoIcons=Ohm is ready to use.
FinishedLabel=Ohm is ready to use.

[InstallDelete]
; The interface's bundles and the engine's version manifest are named for
; their build, so an update removes the last build's first.
Type: filesandordirs; Name: "{app}\interface"
Type: files; Name: "{app}\*.*.*.*.manifest"
Type: filesandordirs; Name: "{app}\locales"

[Files]
Source: "{#OhmSource}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
; The icon is named outright: Start draws a
; shortcut that carries an app user model ID from its own icon, and shows a
; generic one when the shortcut leaves the icon to its target.
Name: "{userprograms}\Ohm"; Filename: "{app}\{#OhmExe}"; WorkingDir: "{app}"; IconFilename: "{app}\{#OhmExe}"; IconIndex: 0; AppUserModelID: "Ohm"

[Registry]
; The ProgIDs a link or document Ohm opens is handed to, each naming the
; app and its app user model ID.
Root: HKCU; Subkey: "Software\Classes\OhmHTM"; ValueType: string; ValueName: ""; ValueData: "Ohm HTML Document"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\OhmHTM"; ValueType: string; ValueName: "AppUserModelId"; ValueData: "Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#OhmExe},0"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#OhmExe}"" --single-argument %1"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\Application"; ValueType: string; ValueName: "AppUserModelId"; ValueData: "Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\Application"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: "{app}\{#OhmExe},0"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\Application"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\Application"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Browse the web with Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmHTM\Application"; ValueType: string; ValueName: "ApplicationCompany"; ValueData: "the original authors (see NOTICE)"

Root: HKCU; Subkey: "Software\Classes\OhmPDF"; ValueType: string; ValueName: ""; ValueData: "Ohm PDF Document"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\OhmPDF"; ValueType: string; ValueName: "AppUserModelId"; ValueData: "Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#OhmExe},0"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#OhmExe}"" --single-argument %1"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\Application"; ValueType: string; ValueName: "AppUserModelId"; ValueData: "Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\Application"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: "{app}\{#OhmExe},0"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\Application"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\Application"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Browse the web with Ohm"
Root: HKCU; Subkey: "Software\Classes\OhmPDF\Application"; ValueType: string; ValueName: "ApplicationCompany"; ValueData: "the original authors (see NOTICE)"

; Open With lists Ohm for each document it opens.
Root: HKCU; Subkey: "Software\Classes\.htm\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.html\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.shtml\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.xht\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.xhtml\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.mht\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.mhtml\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.svg\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.webp\OpenWithProgids"; ValueType: string; ValueName: "OhmHTM"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueType: string; ValueName: "OhmPDF"; ValueData: ""; Flags: uninsdeletevalue

; The browser client Windows' Default apps lists, and what it can open.
Root: HKCU; Subkey: "{#OhmClient}"; ValueType: string; ValueName: ""; ValueData: "Ohm"; Flags: uninsdeletekey
Root: HKCU; Subkey: "{#OhmClient}\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#OhmExe},0"
Root: HKCU; Subkey: "{#OhmClient}\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#OhmExe}"""
Root: HKCU; Subkey: "{#OhmCapabilities}"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Ohm"
Root: HKCU; Subkey: "{#OhmCapabilities}"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Browse the web with Ohm"
Root: HKCU; Subkey: "{#OhmCapabilities}"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: "{app}\{#OhmExe},0"
Root: HKCU; Subkey: "{#OhmCapabilities}\Startmenu"; ValueType: string; ValueName: "StartMenuInternet"; ValueData: "Ohm"
Root: HKCU; Subkey: "{#OhmCapabilities}\URLAssociations"; ValueType: string; ValueName: "http"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\URLAssociations"; ValueType: string; ValueName: "https"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".htm"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".html"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".shtml"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".xht"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".xhtml"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".mht"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".mhtml"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".svg"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".webp"; ValueData: "OhmHTM"
Root: HKCU; Subkey: "{#OhmCapabilities}\FileAssociations"; ValueType: string; ValueName: ".pdf"; ValueData: "OhmPDF"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Ohm"; ValueData: "{#OhmCapabilities}"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\{#OhmExe}"; Description: "Open Ohm"; Flags: nowait postinstall skipifsilent
; An update opens Ohm again where it left off.
Filename: "{app}\{#OhmExe}"; Flags: nowait; Check: RelaunchesOhm

[UninstallDelete]
Type: filesandordirs; Name: "{app}"
Type: filesandordirs; Name: "{#OhmRoot}\Update"

[Code]
const
  // How long an update waits for Ohm to finish quitting before it ends
  // what is left, such as a page's process that outlived the browser.
  QuitWaitMilliseconds = 60000;

var
  DeletesBrowsingData: Boolean;

function InstalledOhm: String;
begin
  Result := ExpandConstant('{#OhmRoot}\Application\{#OhmExe}');
end;

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:update|0}') = '1';
end;

function RelaunchesOhm: Boolean;
begin
  Result := ExpandConstant('{param:relaunch|0}') = '1';
end;

// Ohm's processes: every chrome.exe started from the installed folder.
// Every other Chromium build's runs from elsewhere.
function OhmProcesses: Variant;
var
  Locator, Service: Variant;
  Path: String;
begin
  Path := InstalledOhm;
  StringChangeEx(Path, '\', '\\', True);
  StringChangeEx(Path, '''', '\''', True);
  Locator := CreateOleObject('WbemScripting.SWbemLocator');
  Service := Locator.ConnectServer('.', 'root\CIMV2');
  Result := Service.ExecQuery('SELECT ProcessId FROM Win32_Process WHERE ExecutablePath = ''' + Path + '''');
end;

function IsOhmRunning: Boolean;
begin
  try
    Result := OhmProcesses.Count > 0;
  except
    Result := False;
  end;
end;

// Waits for Ohm to quit, then ends whatever of it is left.
procedure WaitForOhmToQuit;
var
  Waited: Integer;
  Processes: Variant;
  Index: Integer;
begin
  Waited := 0;
  while IsOhmRunning and (Waited < QuitWaitMilliseconds) do begin
    Sleep(250);
    Waited := Waited + 250;
  end;
  try
    Processes := OhmProcesses;
    for Index := 0 to Processes.Count - 1 do
      Processes.ItemIndex(Index).Terminate();
  except
  end;
  while IsOhmRunning and (Waited < QuitWaitMilliseconds + 10000) do begin
    Sleep(250);
    Waited := Waited + 250;
  end;
end;

// Asks the person to quit Ohm while it runs; false once they cancel.
function OhmQuits(const Prompt: String; Silent: Boolean): Boolean;
begin
  Result := True;
  while IsOhmRunning do begin
    if Silent or (SuppressibleMsgBox(Prompt, mbInformation, MB_RETRYCANCEL, IDCANCEL) = IDCANCEL) then begin
      Result := False;
      Exit;
    end;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if IsUpdate then
    WaitForOhmToQuit
  else if not OhmQuits('Quit Ohm to finish installing it.', WizardSilent) then
    Result := 'Ohm is open. Quit Ohm, then run Setup again.';
end;

function InitializeUninstall: Boolean;
begin
  Result := OhmQuits('Quit Ohm to uninstall it.', UninstallSilent);
  if not Result then Exit;
  if UninstallSilent then
    DeletesBrowsingData := ExpandConstant('{param:deletedata|0}') = '1'
  else
    DeletesBrowsingData := MsgBox('Also delete your browsing data, such as your Spaces, history and saved passwords?',
      mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep <> usPostUninstall then Exit;
  if DeletesBrowsingData then
    DelTree(ExpandConstant('{#OhmRoot}\User Data'), True, True, True);
  // The product folder goes once nothing of Ohm's is left in it.
  RemoveDir(ExpandConstant('{#OhmRoot}'));
end;
