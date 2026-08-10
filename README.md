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
3. La página quedará en `https://YuunoKaori.github.io/aniku/`.

## Publicar una versión (release)

El sitio lee la API pública de GitHub; **no hace falta tocar la web**,
solo crear el release con los instaladores adjuntos:

```powershell
# Sube el release con los dos instaladores (los nombres se muestran
# tal cual en la página):
gh release create v0.2.0 `
  build\app\outputs\flutter-apk\app-release.apk `
  build\windows\x64\runner\Release\aniku.exe `
  --title "Kaori 0.2.0" `
  --notes "Novedades de esta versión..."
```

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
