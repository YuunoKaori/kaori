# Compila Kaori completo: APK + Windows + instalador propio (bootstrapper C# sin bordes).
# Uso:  powershell -ExecutionPolicy Bypass -File tool\build_release.ps1
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

flutter build apk --release --build-number=3007
if ($LASTEXITCODE -ne 0) { throw "flutter build apk fallo" }

flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "flutter build windows fallo" }

Compress-Archive -Path build\windows\x64\runner\Release\* -DestinationPath build\payload.zip -Force

$csc = "C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { throw "csc no encontrado: $csc" }
$refs = @(
    "/reference:System.Windows.Forms.dll",
    "/reference:System.Drawing.dll",
    "/reference:System.IO.Compression.dll",
    "/reference:System.IO.Compression.FileSystem.dll",
    "/reference:Microsoft.CSharp.dll"
)
& $csc /nologo /target:winexe /optimize /win32icon:windows\runner\resources\app_icon.ico /out:build\boot_small.exe @refs `
    /resource:icon.png,KaoriIcon tool\bootstrapper\KaoriBoot.cs
if ($LASTEXITCODE -ne 0) { throw "csc boot_small fallo" }

& $csc /nologo /target:winexe /optimize /win32icon:windows\runner\resources\app_icon.ico /out:build\Kaori-0.3.5-windows-setup.exe @refs `
    /resource:build\payload.zip,KaoriPayload `
    /resource:build\boot_small.exe,KaoriBootSmall `
    /resource:icon.png,KaoriIcon tool\bootstrapper\KaoriBoot.cs
if ($LASTEXITCODE -ne 0) { throw "csc setup fallo" }

Copy-Item build\app\outputs\flutter-apk\app-release.apk build\Kaori-0.3.5-android.apk -Force

""
"=== ARTIFACTOS LISTOS ==="
Get-ChildItem build\Kaori-0.3.5-android.apk, build\Kaori-0.3.5-windows-setup.exe | ForEach-Object {
    "  $($_.Name)  ($([math]::Round($_.Length/1MB,1)) MB)"
}
"Sube con: gh release upload <tag> build\Kaori-0.3.5-android.apk build\Kaori-0.3.5-windows-setup.exe --clobber"
