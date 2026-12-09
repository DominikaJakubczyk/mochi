#ifndef AppVersion
  #define AppVersion "0.3.11"
#endif
#ifndef BuildDir
  #define BuildDir "build\windows\x64\runner\Release"
#endif
#ifndef IconPath
  #define IconPath "tool\icons\windows\app_icon.ico"
#endif
#ifndef OutputPath
  #define OutputPath "artifacts"
#endif

[Setup]
AppId={{50D364A4-DCC9-4712-9A2D-C7CB27D86561}
AppName=Mochi
AppVersion={#AppVersion}
AppPublisher=Dominika Jakubczyk
AppPublisherURL=https://github.com/DominikaJakubczyk/mochi
DefaultDirName={localappdata}\Programs\Mochi
DefaultGroupName=Mochi
PrivilegesRequired=lowest
MinVersion=10.0
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\mochi.exe
SetupIconFile={#IconPath}
OutputDir={#OutputPath}
OutputBaseFilename=Mochi-Setup-x64
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "Skrót na pulpicie"; Flags: unchecked

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Mochi"; Filename: "{app}\mochi.exe"; WorkingDir: "{app}"; AppUserModelID: "Dominika.Mochi.Transfer"
Name: "{autodesktop}\Mochi"; Filename: "{app}\mochi.exe"; WorkingDir: "{app}"; AppUserModelID: "Dominika.Mochi.Transfer"; Tasks: desktopicon

[Run]
Filename: "{app}\mochi.exe"; Description: "Uruchom Mochi"; Flags: nowait postinstall skipifsilent
