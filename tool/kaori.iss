; Kaori — Windows installer (Inno Setup 6)
; Build: "C:\Users\kiosk\AppData\Local\Programs\Inno Setup 6\ISCC.exe" tool\kaori.iss
; (o: powershell -File tool\build_release.ps1)

#define MyAppName "Kaori"
#define MyAppVersion "0.3.0"
#define MyAppPublisher "Kaori"
#define MyAppExeName "kaori.exe"
#define MyAppGUID "{8F0A2C41-7B3E-4A6D-9C21-5D3E1B4F6A72}"

[Setup]
AppId={{#MyAppGUID}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={localappdata}\Kaori
DefaultGroupName=Kaori
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\build
OutputBaseFilename=Kaori-{#MyAppVersion}-windows-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
WizardImageFile=installer\wizard_side.bmp
WizardSmallImageFile=installer\wizard_small.bmp
LicenseFile=installer\License.txt
AppPublisherURL=https://github.com/YuunoKaori/kaori
AppSupportURL=https://github.com/YuunoKaori/kaori/issues
AppUpdatesURL=https://github.com/YuunoKaori/kaori/releases
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
; Cierra la app antes de actualizar/desinstalar (misma AppId → Inno ya ofrece
; "Actualizar" o "Desinstalar" cuando detecta una instalación previa).
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Messages]
SetupAppTitle=Instalador de Kaori
WelcomeLabel1=Bienvenido a Kaori
WelcomeLabel2=Tu app de anime con perfiles, salas para ver juntos y descargas para ver sin conexión.%n%nPulsa Siguiente para instalar Kaori en este equipo.%n%nTus listas se guardarán en tu cuenta (si inicias sesión) y, si aceptas la copia local, en Kaori\Cuenta(<id>)\listas dentro de la instalación. Los episodios descargados quedan en Kaori\Descargas.
FinishedHeadingLabel=¡Kaori quedó instalado!
FinishedLabel=Kaori se instaló correctamente.%n%nPulsa Finalizar para abrir la app y empezar a ver anime.

[Dirs]
Name: "{app}\Kaori\listas"
Name: "{app}\Kaori\Descargas"

[Tasks]
Name: "desktopicon"; Description: "Crear acceso directo en el escritorio"; GroupDescription: "Accesos directos:"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Kaori"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Desinstalar Kaori"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Kaori"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Abrir Kaori"; Flags: nowait postinstall skipifsilent

[Code]
var
  DeleteData: Boolean;

// Se adapta al tema del sistema (claro/oscuro) tiñendo el asistente
// moderno con los colores de la app: fondo navy #0B0F16 + texto claro
// en oscuro; fondo blanco + texto oscuro en claro.
procedure InitializeWizard;
var
  LightTheme: Cardinal;
  Dark: Boolean;
begin
  Dark := True;
  if RegQueryDWordValue(HKEY_CURRENT_USER,
       'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize',
       'AppsUseLightTheme', LightTheme) then
    Dark := LightTheme = 0;
  if Dark then
  begin
    WizardForm.Color := $0B0F16;
    WizardForm.Font.Color := $F3F0FA;
  end
  else
  begin
    WizardForm.Color := $FFFFFF;
    WizardForm.Font.Color := $131018;
  end;
end;

// Nota: las transiciones entre páginas las anima el propio WizardStyle=modern.

// Se pregunta SOLO al desinstalar. La pregunta ocurre antes de borrar
// archivos; si el usuario cancela la desinstalación, los datos se conservan.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    if MsgBox(
         '¿Eliminar también tus datos de Kaori?' + #13#10#13#10 +
         'Esto borra ajustes, historial, sesión iniciada y listas locales'
         + #13#10 + '(los de la nube se conservan).',
         mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
      DeleteData := True;
  end
  else if (CurUninstallStep = usPostUninstall) and DeleteData then
    DelTree(ExpandConstant('{userappdata}\kaori'), True, True, True);
end;