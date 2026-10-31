; Inno Setup script: builds AppMusica-Setup.exe from the Flutter release build.
#define AppName "App Música"
#define AppVersion "1.0.0"
#define BuildDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{36389A0F-D02A-43EA-B9C4-CAA2D98A96A2}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Iker
DefaultDirName={localappdata}\Programs\AppMusica
DefaultGroupName={#AppName}
PrivilegesRequired=lowest
OutputDir=..
OutputBaseFilename=AppMusica-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\app_musica.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "desktopicon"; Description: "Crear un acceso directo en el escritorio"; GroupDescription: "Accesos directos:"

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\app_musica.exe"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\app_musica.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\app_musica.exe"; Description: "Abrir {#AppName}"; Flags: nowait postinstall skipifsilent
