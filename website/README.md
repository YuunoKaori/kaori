# Kaori — página de descargas (GitHub Pages)

Página oficial de descarga de **Kaori**. Detecta automáticamente las
versiones publicadas en GitHub Releases (`.apk`, `.exe`, `.dmg`, `.deb`,
`.AppImage`) y muestra el botón de descarga adecuado para cada plataforma,
resaltando la recomendada según el dispositivo del visitante.

## Subir la página

1. Sube el contenido de esta carpeta a la rama `main` de tu repositorio:
   - En la **raíz** del repo (recomendado), o
   - En la carpeta `docs/` (misma estructura).
2. Repositorio → **Settings → Pages**:
   - Source: `Deploy from a branch`
   - Branch: `main` (o `main /docs`)
   - Save.
3. La página quedará en `https://YuunoKaori.github.io/kaori/`.

## Publicar una versión (release)

El sitio lee la API pública de GitHub; **no hace falta tocar la web**,
solo crear el release con los instaladores adjuntos:

```powershell
# Sube el release con los instaladores (los nombres se muestran tal cual):
gh release create v0.1.1 `
  build\app\outputs\flutter-apk\app-arm64-v8a-release.apk `
  build\Kaori-0.1.1-windows-setup.exe `
  --title "Kaori 0.1.1" `
  --notes "Novedades de esta versión..."
```

> **Android:** el APK `arm64-v8a` cubre la mayoría de móviles. Si quieres
> publicar también los otros, súbelos además: `app-armeabi-v7a-release.apk`
> (viejos) y `app-x86_64-release.apk` (emuladores). Los APK van por ABI
> (`--split-per-abi`) para pesar ~35 MB en vez de 100 MB.
>
> **Windows:** el instalador `Kaori-...-windows-setup.exe` (Inno Setup,
> `tool\kaori.iss`) incluye el `.exe` y todas sus DLL (mpv/FFmpeg) y se
> instala sin permisos de administrador. No subas el `.exe` solo: sin las
> DLL no reproduce nada.

Convenciones usadas por la página:

| Plataforma | Archivo | Detección |
|---|---|---|
| Android | `*.apk` | cualquier dispositivo Android |
| Windows | `*.exe` | Windows |
| macOS | `*.dmg` | macOS |
| Linux | `*.deb` / `*.AppImage` | Linux |

Puedes adjuntar también un `.sha256` del instalador (no se muestra como
descarga).

## La app

La propia app tiene **Ajustes → Buscar actualizaciones**, que consulta el
mismo endpoint (`/releases/latest`) y ofrece el botón de descarga de la
plataforma correspondiente.
