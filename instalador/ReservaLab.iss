; Instalador de ReservaLab (Windows) - Inno Setup 6
; Se compila con crear_instalador.bat despues de "flutter build windows --release".
#define AppName "ReservaLab"
#define AppVersion "1.0.0"
#define Origen "..\build\windows\x64\runner\Release"

[Setup]
AppId={{B3E9F2A1-6C47-4D8E-9A52-7F1D2C3B4A60}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Grupo 2 - Ingenieria de Software IV (UNC)
VersionInfoVersion=1.0.0.0
VersionInfoProductVersion=1.0.0
VersionInfoCompany=Grupo 2 - Ingenieria de Software IV (UNC)
VersionInfoDescription=Instalador de ReservaLab
VersionInfoProductName=ReservaLab
VersionInfoCopyright=Copyright (C) 2026 Grupo 2 - Universidad Nacional de Concepcion.
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=salida
OutputBaseFilename=ReservaLab_Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\reservalab.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "desktopicon"; Description: "Crear un acceso directo en el escritorio"; GroupDescription: "Accesos directos:"

[Files]
Source: "{#Origen}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\reservalab.exe"
Name: "{group}\Desinstalar {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\reservalab.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\reservalab.exe"; Description: "Abrir {#AppName} ahora"; Flags: nowait postinstall skipifsilent
