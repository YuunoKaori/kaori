# Compila Kaori completo: APKs (por ABI) + Windows + instalador Inno Setup.
# Uso:  powershell -ExecutionPolicy Bypass -File tool\build_release.ps1
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

flutter build apk --release --split-per-abi
if ($LASTEXITCODE -ne 0) { throw "flutter build apk falló" }

flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "flutter build windows falló" }

$iscc = "C:\Users\kiosk\AppData\Local\Programs\Inno Setup 6\ISCC.exe"
if (-not (Test-Path $iscc)) { throw "ISCC no encontrado: $iscc" }
& $iscc "tool\kaori.iss"
if ($LASTEXITCODE -ne 0) { throw "Inno Setup falló" }

""
"=== ARTIFACTOS LISTOS ==="
Get-ChildItem "build\app\outputs\flutter-apk\app-*-release.apk" | ForEach-Object {
  "  APK  $($_.Name)  ($([math]::Round($_.Length/1MB,1)) MB)"
}
$setup = Get-ChildItem "build\Kaori-*-windows-setup.exe" |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
  "  WIN  $($setup.Name)  ($([math]::Round($setup.Length/1MB,1)) MB)"
  ""
  "Sube con: gh release create <version> app-arm64-v8a... apparmeabi.. (ver website/README.md)"