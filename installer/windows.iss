; Inno Setup script: builds Sonda-Setup.exe from the Flutter release build.
#define AppName "Sonda"
#define AppVersion "1.20.0"
#define BuildDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{36389A0F-D02A-43EA-B9C4-CAA2D98A96A2}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Iker
DefaultDirName={localappdata}\Programs\Sonda
DefaultGroupName={#AppName}
PrivilegesRequired=lowest
OutputDir=..
OutputBaseFilename=Sonda-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\sonda.exe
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
Name: "{group}\{#AppName}"; Filename: "{app}\sonda.exe"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\sonda.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\sonda.exe"; Description: "Abrir {#AppName}"; Flags: nowait postinstall skipifsilent
; Updated from Sonda itself (Ajustes › Buscar actualizaciones, /SILENT):
; it opens again by itself when the install ends.
Filename: "{app}\sonda.exe"; Flags: nowait; Check: WizardSilent
