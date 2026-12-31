# Kaori — Registro técnico del proyecto

Bitácora viva: instalación, cuentas, listas, base de datos, firma y fallos conocidos.
Si algo cambia, se anota aquí en la misma sesión. **Nunca anotar contraseñas reales.**

Última actualización: 2026-12-19 (sesión de rediseño UI + cuentas + firma)

---

## 1. Resumen de la app

- App Flutter (Android + Windows) para ver anime (datos de AnimeAV1 vía el paquete local `api_animeav1_scrapper`).
- Reproductor `media_kit` (fork local en `third_party/media_kit` con TLS OpenSSL para mpv).
- Sin servidor propio de vídeo: los episodios se reproducen desde los servidores del sitio origen.

## 2. Firma (SHA-1) — IMPORTANTE

| Llave | Estado | SHA-1 |
|---|---|---|
| Debug (vieja, `~/.android/debug.keystore`) | **Retirada** el 2026-12-19. Todos los builds viejos (≤ 0.2.0+2006) salieron con esta. | `44:B7:1E:53:8E:D2:20:B1:7F:B4:A7:9E:CB:DB:79:76:F4:81:20:5E` |
| Upload/release nueva (`android/app/upload-keystore.jks`) | **Vigente** desde build 2007. | `D0:85:1F:9E:ED:D7:AF:48:3C:99:B5:78:4B:C1:84:84:2A:EA:B1:97` |

- Contraseñas de la llave nueva: solo en `android/key.properties` (ese archivo y el `.jks` están en `.gitignore`).
- **Respaldo obligatorio**: guardar `upload-keystore.jks` + `key.properties` en dos lugares (USB + nube). Sin ellos no se puede publicar ninguna actualización: Android rechazaría firmas distintas y habría que reinstalar desde cero.
- Cambiar la firma obliga a desinstalar en cada teléfono (Android no actualiza entre firmas distintas): se pierden historial local y ajustes del dispositivo (la nube conserva cuenta/listas).
- Verificar firma de un APK: `apksigner verify --print-certs app-release.apk` o `keytool -list -v -keystore <jks> -alias upload`.
- El SHA-1 solo cambia si cambia la llave. Para registrar la huella en Google Cloud se usa el comando anterior sobre el `.jks` correspondiente.

## 3. Cuentas y sincronización (arquitectura vigente)

**Backend de cuentas/datos: Supabase (tercero).** La cuenta del desarrollador en supabase.com se creó con **correo + contraseña** (no con Google). Los usuarios nunca dependen de la cuenta de Google del desarrollador.

- Proyecto Supabase actual: `poiluwgbswvszoprashw` (`https://poiluwgbswvszoprashw.supabase.co`), plan Free.
  - ⚠️ El plan Free **pausa el proyecto tras ~7 días sin actividad**. Con usuarios activos (la app consulta al abrir) no debería pausarse; si se pausa, se restaura en 1 clic desde el dashboard (Restore project) y el dominio vuelve en minutos.
  - El proyecto anterior (`scvwkeolmkezrhtxmarb`) quedó huérfano/pausado y su dominio ya no resuelve (NXDOMAIN): **no usarlo en nada**.
- Esquema: `supabase/schema.sql` (tablas `profiles` y `user_lists`, RLS por usuario `auth.uid() = user_id`).
- Login de usuarios:
  - **Email + contraseña** (registro en la app). Confirmación por correo: configurable en Supabase → Authentication → Providers → Email.
  - **Google vía Supabase**: el secreto del cliente Web vive **solo en Supabase** (Authentication → Providers → Google), nunca en la APK. La app solo usa el Client ID Web como `serverClientId` (`AppConfig.googleWebClientId`) para el selector nativo en Android, y el flujo con navegador en escritorio (`http://localhost:3000`, permitido en URL Configuration de Supabase).
- Sesiones: Supabase Auth las restaura solo en todas las plataformas; no hay tokens caseros que expiren solos.

### Dónde se guardan las listas (en orden)

1. **Supabase** `user_lists` (fuente principal cuando hay sesión iniciada).
2. **Google Drive del usuario** (espejo): solo si inició sesión **con Google** y aceptó el permiso de Drive. Archivo privado `kaori_lists_v1.json` en la carpeta oculta `appDataFolder` de *su* Drive. No lo ve nadie más.
3. **Copia local visible** (con permiso previo del usuario, una sola vez): carpeta `Kaori/listas/` con `Favoritos.json`, `Vistos.json`, `Deseados.json`.
   - Android: `/storage/emulated/0/Kaori/listas/` (requiere permiso “acceso a todos los archivos”; la app abre los ajustes de Android para concederlo).
   - Windows: dentro de la carpeta de instalación (`%LocalAppData%\Kaori\Kaori\listas\`); si no es escribible, `Documentos\Kaori\listas\`.
4. **Caché interna offline** (SharedPreferences por usuario): siempre, para que las insignias funcionen sin red. No es visible para el usuario.

**Historial de episodios: SOLO local** (SharedPreferences del dispositivo, `HistoryRepository`). Nunca sube a Supabase; solo sale del teléfono si el usuario exporta un respaldo manualmente en Ajustes → Datos.

**Tamaño/deduplicación**: cada fila de `user_lists` es solo texto (slug + título + imagen + fecha, ~150–250 bytes). Aunque dos usuarios tengan el mismo anime, cada quien necesita su propia fila (son listas personales). Estimación: 10.000 usuarios × 200 entradas ≈ 2M filas ≈ 300–500 MB en el peor caso; con 50 entradas por usuario ≈ 75 MB, dentro del límite gratuito (500 MB de BD). Si algún día creciera mucho, la optimización es una tabla `animes(slug)` compartida y `user_lists` guardando solo el slug (sin duplicar título/imagen por usuario); no hace falta hoy.

### Google Cloud (proyecto `kaori-518210`, creado 2026-12-19)

- Pantalla de consentimiento: tipo **Externo**. Mientras esté en *Testing*, solo entran los correos agregados como **usuarios de prueba**. Para abrirla a todo el mundo: **Publicar aplicación** (una sola vez). Sin publicar, usuarios nuevos ven el error 403 `access_denied`.
- Cliente **Android** creado: paquete `com.kaori.yd`, SHA-1 nuevo (ver §2). Ese ID no va en la app.
- Cliente **Web** creado: su ID va en `AppConfig.googleWebClientId`; su secreto va **solo** en Supabase (Providers → Google). Redirect autorizado del cliente Web: `https://poiluwgbswvszoprashw.supabase.co/auth/v1/callback`.
- Drive API ya no es necesaria para Supabase (solo haría falta si se reactivara el espejo directo a Drive sin pasar por Supabase).

## 4. Instalador de Windows

- Herramienta: **Inno Setup 6** (`tool/kaori.iss`), ISCC en `C:\Users\kiosk\AppData\Local\Programs\Inno Setup 6\ISCC.exe`.
- Instala por usuario en `%LocalAppData%\Kaori` (sin pedir admin), escritorio opcional, menú inicio, desinstalador con pregunta de borrado de datos.
- Imágenes del asistente: `tool/installer/wizard_side.bmp` (164×314) y `wizard_small.bmp`.
- Flujo completo: `powershell -File tool\build_release.ps1` (APK por ABI + Windows + instalador).
- `tool/nuget.exe` viene incluido: `flutter_inappwebview_windows` lo necesita para descargar WebView2 al compilar Windows; `windows/CMakeLists.txt` lo agrega al PATH si existe.

## 5. Versiones publicadas en esta máquina

| Build | Firma | Notas |
|---|---|---|
| 0.1.1+2002 (en teléfonos de usuarios) | Debug | Versión anterior a la actualización de interfaz. |
| 0.2.0+2003–2006 | Debug | Rediseño SAO inicial, iconos propios v1, Drive directo (descartado). |
| 0.2.0+2007–2008 | **Nueva** | Firma nueva, backend Supabase. |

## 6. Fallos conocidos y su causa (no repetir)

1. **Google 403 `access_denied` al iniciar sesión** → la pantalla de consentimiento está en *Testing* y la cuenta no es tester. Solución: agregar tester o **Publicar aplicación**.
2. **`AuthRetryableFetchException` tras elegir cuenta (Android)** → fallo transitorio de Google Play Services al obtener el token. Mitigado: reintento único + respaldo al flujo de navegador vía Supabase.
3. **Proyecto Supabase “muerto” (ERR_NAME_NOT_RESOLVED)** → proyecto pausado en plan Free y su dominio desaparece del DNS. Se restaura con *Restore project*; por eso el proyecto vigente es `poiluwgbswvszoprashw`.
4. **Scopes vacíos al pedir token de Google** (`requestedScopes cannot be null or empty`) → bug histórico ya corregido (se piden `email` y `profile`).
5. **Flujo de navegador de escritorio colgado 3 minutos** → bug histórico: siempre esperaba el temporizador aunque el login saliera bien. Corregido con `Completer` + ignorar peticiones `favicon`.
6. **Build Android roto por AGP 9** (`proguard-android.txt` removido) → fork local en `third_party/flutter_inappwebview_android` con `proguard-android-optimize.txt` (mismo patrón que el fork de media_kit).
7. **Textos con caracteres corruptos (`Ãš`, `Ã³`)** → archivos re-grabados una vez con PowerShell en otra codificación. Corregido; no usar `Get-Content`/`Set-Content` sin `-Encoding UTF8` sobre archivos Dart.
8. **Sin `google-services.json`** → en este diseño **no se usa Firebase**: no hace falta ese archivo ni proyecto de Firebase.
9. **HLS que arrancaba en el segundo 13/24** → las URL de Zilla son `…/m3u8/<token>` (sin sufijo `.m3u8`), así que no se detectaban como HLS y nunca pasaban por el proxy; mpv directo descartaba los segmentos iniciales ante descargas lentas. Verificado con las marcas tfdt de los segmentos (empiezan en 0). Detección corregida a `.m3u8` **o** `/m3u8/` + proxy con precarga de segmentos + caché amplia (64 MB).

## 7. Historial de decisiones (por qué este diseño)

- **Drive directo por usuario (proyecto Google propio)**: descartado por fricción (consentimiento *Testing*, SHA-1 por llave, errores GMS). Implicaba que la app actuara como cliente OAuth propio.
- **Firebase**: descartado porque los datos vivirían en un proyecto de la cuenta de Google del desarrollador; si esa cuenta se cierra, se pierde todo.
- **Supabase (vigente)**: tercero independiente; cuenta del desarrollador creada con correo (no Google); usuarios con su propio email/Google; datos administrables desde su dashboard; gratis mientras haya actividad (plan Pro si se quiere garantía total de no-pausa).

## 8b. Búsqueda en tiempo real (implementada)

El buscador del Catálogo muestra sugerencias en vivo como el sitio origen: al escribir (mín. 2 caracteres, debounce 350 ms) consulta `searchAnime` del scraper y despliega un panel bajo el campo con portada, título y tipo coloreado. Tocar una sugerencia abre la ficha (con prefetch). Enter/botón corre la búsqueda normal del catálogo.

## 8c. Transmisión simultánea entre 2 dispositivos (planeado, recomendación)

Alternativas evaluadas (sin servidor propio 24/7):

1. **Supabase Realtime (RECOMENDADA)** — Canales de broadcast + presencia que Supabase ya trae gratis. Anfitrión crea sala (código de 6 letras), envía eventos `play/pause/seek` con posición + hora del servidor; el invitado corrige si la deriva supera ~1,5 s. El anfitrión reenvía su estado cada 2 s. Ventajas: cero servidor nuevo, funciona con la misma cuenta/Supabase actual, sin Google de por medio. Límite: requiere que ambos tengan la misma fuente de vídeo sincronizable (mismo episodio/servidor; si el servidor elegido difiere, cada quien usa el suyo y solo se sincronizan tiempos).
2. **SyncPlay (protocolo abierto)** — Servidor público de syncplay; mpv lo soporta parcialmente vía libmpv. Más frágil en móvil, nadie lo mantiene activamente para Flutter.
3. **WebRTC P2P** — Solo señalización; seguiría necesitando un canal para intercambiar ofertas (Supabase broadcast de todos modos) y el reparto de claves es más complejo. No aporta sobre la opción 1.
4. **Servidor de medios compartido (Plex/Jellyfin)** — Descarta sync preciso fotograma a fotograma y obliga a alojar los vídeos. No aplica.

Plan cuando se implemente: botón “Ver juntos” en el reproductor → crear/unirse a sala → presencia con avatar → eventos con corrección de deriva. Queda en `user_lists`/Supabase ya la identidad; la sala es efímera (Realtime), sin tablas nuevas salvo registro opcional de sala.

**Implementado (2026-12-20)**: botón “Ver juntos” en el reproductor (controles, ícono personas). Crear sala con código de 6 letras o unirse pegándolo; chat; sincronización de play/pausa/seek con latido del anfitrión cada 5 s y corrección de deriva; si el episodio difiere, aviso + botón para ir al del anfitrión y re-unirse solo. **Salas públicas**: interruptor al crear → fila en tabla `sync_rooms` (requiere correr el bloque `sync_rooms` de `supabase/schema.sql` en proyectos ya creados) → aparecen en la lista del panel para unirse con un toque; el anfitrión refresca cada 30 s y borra la fila al salir. **Llamada opcional**: micrófono/cámara WebRTC apagados por defecto, permisos solo al activarlos, vídeo en miniaturas dentro del panel.

## 8. Pendientes

- [ ] Pegar secreto del cliente Web en Supabase → Providers → Google y habilitarlo.
- [ ] Publicar la pantalla de consentimiento en Google (o agregar testers).
- [ ] Apagar/encender *Confirm email* según se decida en Supabase → Providers → Email.
- [ ] Respaldo externo de `upload-keystore.jks` + `key.properties`.
- [ ] Probar en Windows el botón de Google (flujo navegador vía Supabase) tras compilar instalador nuevo.

## 9. ExoPlayer en Android + Zilla + TransferIt + salas v2 (builds 2021–2022, 2026-12-20)

> Ajuste build 2022 (verificado en Moto G84): tope de rendición 720p en ExoPlayer (`setMaxVideoSize(1280,720)`) porque Zilla sirve AV1 1080p y el Moto no tiene AV1 por hardware (decodifica por software: primer frame a los ~3 s con el tope, sin reaperturas del vigilante que ahora espera 20 s en ExoPlayer). En Media3 1.8 `setVideoSurfaceTexture` no existe: se usa `setVideoSurface(Surface(texture))`.

- **Motor Android = ExoPlayer/Media3 para TODOS los servidores** (decisión del usuario, estilo Ukiku): código Kotlin en `MainActivity.kt` (canal `com.kaori.yd/exoplayer`, textura de superficie, `HlsMediaSource` si la URL contiene `m3u8`/`master.`, progresivo si no, headers+UA+redirects cruzados). Dart: `ExoKaoriPlayer` (`lib/features/player/data/exo_player_engine.dart`) tras la interfaz `KaoriPlayer` (`playback_engine.dart`); escritorio sigue con mpv (`MpvKaoriPlayer`). Motivo: el salto de arranque 13s/24s/51s/67s era propio del demuxer de mpv con HLS (hereda posición del read-ahead); ExoPlayer presenta desde el segmento 0 sin proxy ni precarga. Dependencia Gradle: `media3-exoplayer(-hls):1.8.0`.
- **El servidor antes llamado "HLS" ahora se muestra como Zilla** (su nombre real, como en Ukiku): el parser lo renombra al leerlo del sitio; el dispatch acepta `ZILLA` y `HLS` (legacy); Ajustes lista `Zilla`; la preferencia guardada `HLS` se normaliza a `Zilla` al cargar.
- **TransferIt** (copiado de Ukiku `TransferIt.kt`): extractor HTTP de respaldo en el scraper (`transfer_it_extractor.dart`, busca URL `api.mega.co.nz`+mp4 en la página) + truco WebView en el reproductor: clic periódico en `.js-download` (throttle 4 s) y captura de la entrada de recurso `api.mega.co.nz`+`mp4` de `performance.getEntriesByType("resource")`. Servidor agregado a soportados y a Ajustes.
- **Salas v2**: sincronía floja a propósito (seek solo si deriva >10 s y máx. 1/15 s desde latidos; play/pause siempre sin seek; eventos encolados hasta que el vídeo arranca; el invitado abre en la posición proyectada del anfitrión cacheada en `SyncRoomController.lastHost*`). Llamada WebRTC reescrita: **nunca** renegociar una conexión establecida (era el SIGABRT al prender mic/cámara); al cambiar el conjunto de pistas se reconstruyen las PC limpias + señal `restart`; renderers remotos propiedad del servicio (no de widgets); capturas serializadas y con errores como aviso, no crash.
- Ukiku analizado desde su repo público `jordyamc/UKIKU` (open source): `ZillaServer.kt` (cambia `/play/`→`/m3u8/`+valida `#EXTM3U`), `BasicExoplayer.kt`, `TransferIt.kt`. APK instalado en el Redmi: `knf.kuma` v6.0.8.

## 10. Salas v3 + flotantes + vertical (build 2023, 2026-12-20)

- **Sin selector de Google al iniciar**: se quitó `_restoreDriveTokenSilently()` del arranque (su `attemptLightweightAuthentication` abría el chooser de cuentas en cada lanzamiento pese a la sesión activa; reproducido en Redmi). La sesión Supabase persiste sola; el token de Drive solo se pide al activarlo desde Cuenta o al iniciar sesión interactivo.
- **Mic/cámara se apagaban al entrar al episodio**: `_join()` a la MISMA sala llamaba `leave()` (mataba las pistas). Ahora es no-op con actualización de presencia. Además `setMic/setCam` reaplican ambos `enabled` tras capturar (la cámara ya no puede encender el mic), vídeo de llamada a 360p con eco/cancelación de ruido y altavoz forzado (`Helper.setSpeakerphoneOn`).
- **Puerta de inicio**: en sala, todo episodio carga PAUSADO; el invitado envía `ready` al terminar de cargar (el anfitrión ve “Invitado listo ✓” en panel + snackbar) y solo reproduce cuando el anfitrión presiona play. Excepción: invitado que atrapa a un anfitrión ya reproduciendo entra en movimiento. Aplica también al pasar de episodio (autoplay-next queda en pausa de puerta).
- **Pausa-al-llegar**: si uno pausa, el otro sigue hasta alcanzar ese minuto y pausa ahí; si el otro desaparece (sync >12 s sin latido), misma regla con su última posición conocida. Ambos roles laten cada 5 s.
- **Barra por persona**: mi progreso en mi color (anfitrión cyan / invitado ámbar) y el minuto del otro como segmento + rombo en su color, extrapolado mientras reproduce.
- **Latencias en el panel**: `Sync ~X ms` (edad del último sync) y `Llamada ~Y ms` (`getStats` candidate-pair RTT, sondeo 2 s). Botón **Sincronizar** (seek inmediato a la posición del otro / reenvío de estado si soy anfitrión).
- **Flotantes globales** (`FloatingRoomLayer` en `MaterialApp.builder`): botones chaflán mic/cámara/emojis en el borde (opacos 0.42 en reposo), diálogo de emojis/mensaje, y ventana de cámara flotante arrastrable y redimensionable desde la esquina (propia + remota). 
- **Vertical en sala**: el reproductor permite vertical si hay sala (listener de orientación) y pinta vídeo 16:9 arriba + panel de chat/llamada abajo.
- **Sala pública**: se anuncia desde la creación aunque el anfitrión esté buscando (`slug ''` → “Buscando anime…”), con estado “Conectando…” y reintentos de suscripción (×2). Verificado en Supabase: la tabla `sync_rooms` existe y anuncia bien.
- **Avatar por persona (build 2024)**: el marcador del otro en la barra es un círculo con su foto (borde = color de su rol); sin foto, su inicial sobre ese color (`UserAvatar`). Desde Ajustes → Cuenta: *Imagen por URL* guarda SOLO la URL en la metadata de Supabase (`avatar_url` vía `updateUser`, compartida por presencia en la sala) y *Imagen del equipo* copia la foto a almacenamiento interno de la app (solo local, nunca sube). La URL se comparte en `track()` de presencia como `avatarUrl`.

## 11. Salas v4 + controles YouTube + fixes (build 2027, 2026-12-21)

- **Reconexión**: bucle de suscripción con backoff (2→15 s) mientras `_wantRoom`, botón “Reintentar ahora” en el lobby, feed de notificaciones de sala (campana flotante con contador: uniones, listo, sugerencias).
- **Sin sincronía automática** (revierte pausa/seek automáticos): solo el PLAY explícito del anfitrión arranca a un invitado pausado (con bloqueo de control de 3 s solo en ese arranque; reconexiones ya no disparan el aviso ni teletransportan). Si voy >10 s **adelante** y el otro está **reproduciendo**, aparece el botón “Esperar a {primer nombre}” (abajo a la izquierda): pausa y reanuda solo cuando el otro alcanza mi minuto. El botón Sincronizar sigue manual.
- **Cambio de episodio**: si el anfitrión cambia de episodio, al invitado le sale un chip discreto (“El anfitrión te está esperando, finaliza el episodio o presiona aquí para cambiar”); “invitado listo” solo cuenta en el MISMO episodio; botón opcional del anfitrión *Forzar episodio al invitado* (`force-episode` → el invitado cambia solo).
- **Controles estilo YouTube** (vertical y horizontal): chevron abajo al salir, transporte SIEMPRE en el centro (círculos translúcidos, play grande), tiempos combinados “0:50 / 4:14” sobre una barra a ras del borde inferior, pantalla completa circular arriba de la barra a la derecha; sin fila de botones bajo el slider. En vertical la sala NO es pantalla completa (edge-to-edge) y el panel va en modo compacto (chat primero, sin marcos de cámaras ni toggles).
- **Chat flotante estilo videojuego**: borde izquierdo centrado verticalmente, burbujas individuales translúcidas (sin caja continua), subida animada al llegar, 6 s visibles; botón para ver historial scrolleable. Burbujas del panel con avatar + primer nombre (“Tú” para los míos).
- **Tarjeta del anime en la sala**: portada, sinopsis, episodios, tipo, estado, nota y géneros (completa y compacta). Buscador en tiempo real del invitado para **sugerir** animes al anfitrión (`suggest` → banner + snackbar + notificación).
- **Zilla DUB desfasado**: los tfdt/edit-lists están bien (desfase ~50 ms como en SUB); la causa en logs es AV1 por software (dav1d) en Moto Y Redmi: ExoPlayer descarta/retrasa el audio contra la decodificación lenta. En equipos SIN AV1 por hardware, el DUB Zilla se reproduce con **mpv** (sincroniza al reloj de audio como la web); SUB y equipos con AV1 hardware siguen en ExoPlayer. Detección: `hasHardwareAv1` en Kotlin (MediaCodecList).
- **UPNShare estilo Ukiku**: clic periódico en `.downloader-button` dentro del WebView (el enlace master.m3u8/MP4 IP aparece en los recursos).
- **TransferIt visible**: el parser ahora lee también la sección `downloads:` (ahí vive TransferIt), con deduplicado, y la comparación de servidores ignora puntuación.
- **Inicio**: si un destacado no tiene banner, el hero usa la imagen del último episodio agregado; los destacados extra ahora son los **mejor valorados en emisión** (`order=score`).
- **Flotantes**: ventana del otro arrastrable e independiente, botón ojo para ocultarla sin cortar la transmisión, la propia solo bajo demanda; en pantalla completa botones más chicos/translúcidos. Apagar la cámara detiene la pista de verdad; el renderer remoto ya no se asigna antes de `initialize()` (cámara del anfitrión en negro).
- **Cámaras laterales**: el reproductor escucha cambios de sala/llamada (listener en `room` + `room.call`) para refrescar la columna sin salir del modo.

## 12. Llamada: cámara que se caía a los ~5s + audio ±60s + temas (build 2043, 2026-12-24)

- **Diagnóstico (logs de ambos teléfonos)**: la cámara del Moto llegó bien al Redmi (`remote TRACK audio=1 video=1`, `Connected` 00:24:02). Al mismo segundo Supabase emitió JOIN+LEAVE de presencia del anfitrión (churn de claves) y, cumplida la gracia fija de 4s, el Redmi ejecutó `removePeer` y cerró la PC sana (00:24:07 = los "5 segundos"). Después nadie se recuperaba: el `restart` del Moto era ignorado porque `removePeer` borró el sender registrado, y el invitado solo reintentaba ante eventos de presencia (que quedó obsoleta), mientras el anfitrión reconstruía cada 20s en un bucle vacío.
- **Fix presencia**: la salida de presencia ya no mata la llamada por sí sola — se registra la última actividad real por peer (broadcasts sync/signal/chat) y la PC solo se elimina si además dejó de transmitir (>25s) y no está conectada; si sigue activo/conectado, la revisión se rearma. Cualquier broadcast cancela la revisión.
- **Fix recuperación**: temporizador (8s) que re-agrega peers conocidos sin PC mientras la llamada está aceptada (invitado→anfitrión conocido aunque presencia esté vieja); un `restart` de un peer ausente materializa PC nueva (invitado re-ofrece) en vez de ignorarse.
- **Fix doble rebuild**: refrescos de cámara (`call-accept` y `/reset`) ahora son de un paso (`refreshVideoTrack`: para, captura y reconstruye UNA vez); los rebuilds se serializan/coalescen por peer y cada oferta/answer/ICE lleva token de generación de PC — answers/ICE de generaciones muertas se descartan (antes: "order of m-lines doesn't match" al cruzarse dos ofertas).
- **Audio `/audio` ±60s** (antes ±10s): el retardo negativo NUNCA se aplicaba en reproducción normal porque solo se cortaba audio en `flush()` (ExoPlayer flushea solo en seeks). El procesador ahora detecta el cambio de `delayMs` en `queueInput` y recorta el excedente (backlog primero, luego el stream entrante); `flush()` re-aplica el desplazamiento desde el seek. El valor se guarda en `SyncRoomController.audioDelay` y el reproductor lo reaplica al crear el motor (un comando enviado desde el lobby ya no se pierde).
- **Ajustes**: la fila “Cuenta y datos” del índice muestra la foto de perfil (local > URL > inicial) y se refresca al volver; la ayuda de `/audio` dice ±60s.
- **Horario**: fondo `colorScheme.surface` explícito y tarjetas/textos adaptados al tema (el scaffold transparente + tarjeta navy fija hacían que el tema oscuro no aplicara).

## 13. Investigación de anuncios (2026-12-24, sin implementar aún — faltan cuentas del usuario)

- **Ukiku (fuente real, repo `jordyamc/UKIKU`)**: usa **AppLovin MAX** como mediación principal (defaults de Remote Config: `applovin_enabled=true`, AdMob comentado en el código), con banners escasos dentro de listas (cada 5 en recientes, cada 8 en favoritos), intersticial con probabilidad configurable por el usuario (slider en preferencias de anuncios) y rewarded. Interruptores remotos (Firebase Remote Config) por red y por formato. Su README dice que busca poca publicidad y prefiere donaciones.
- **Candidatas evaluadas**:
  - **AdMob** (`google_mobile_ads`, oficial en Flutter): lo más simple en Android, pero NO soporta Windows y Google paga por banco (no PayPal en general), umbral habitual USD 100.
  - **AppLovin MAX** (plugin Flutter `applovin_max`): mejor ingreso a mediano plazo (subasta AdMob/Meta/Unity/etc.), banners/intersticial/rewarded; setup medio (SDK key + ad units + consentimiento UMP). Sin Windows. Pago según país del dashboard (verificar PayPal/Hyperwallet; suele ser NET30).
  - **Start.io**: PayPal es su método preferido, pero mínimo USD 50 y pago NET45 (lento); su formato estrella es splash (estorboso). Descartado para "rápido".
  - **Adsterra** (scripts web en WebView): funciona en Android **y Windows** con el mismo código, sin SDK; PayPal vía Hyperwallet con mínimo **USD 25** (fee USD 0.65), pagos el 1-2 y 16-17 con hold de 2 semanas; Colombia está en la lista de países PayPal/Hyperwallet. Solo usar formatos banner/native banner; evitar popunder/social bar (estorbosos) y bloquear categorías sensibles en el panel. CPM menor y calidad variable vs MAX.
- **Recomendación por fases**: (1) Adsterra native/banner vía WebView para cobrar rápido por PayPal ($25 mín.) en Android+Windows; (2) con tráfico, AppLovin MAX en Android (como Ukiku) para subir el eCPM, manteniendo Adsterra solo en Windows. Colocación no estorbosa estilo Ukiku: banner anclado solo en Inicio/Catálogo (ya existe toggle en Ajustes), nada en reproductor/lobby, intersticial solo al terminar episodio con tope de frecuencia (máx. 1 cada 8-10 min) y probabilidad. Nunca clics propios ni pedir clics (ban por tráfico inválido). El ingreso depende de usuarios/impresiones: sin tráfico no hay dinero rápido; ejemplo: 10k impresiones/día a eCPM USD 1 ≈ USD 10/día bruto.
- **Pendiente del usuario**: crear cuenta de publisher (Adsterra primero) y pasar capturas paso a paso; con los IDs de unidades se implementa en Kaori.
- **AppLovin MAX en detalle (docs oficiales, 2026-12-24)**: mediación gratuita con subasta unificada (redes bidder + tradicionales); formatos banner, MREC, native, interstitial, rewarded y app open; plugin Flutter oficial `applovin_max` para **Android/iOS únicamente (sin Windows)**. Alta: cuenta (puede requerir aprobación), app agregable manualmente por package name si no está en tienda, una ad unit por formato, SDK key en el dashboard; cada red mediada necesita su cuenta aprobada y conectarse en el panel; dominio con `app-ads.txt` recomendado. **Pagos (vía Tipalti)**: métodos ACH/wire/check/**PayPal** (según país, con fees/umbrales propios), mínimo **USD 100** de la red de AppLovin, pago mensual **NET15** (día 15 del mes siguiente), formulario fiscal W-8BEN fuera de EE. UU. Ojo: AppLovin paga directo solo su red (Ads Manager/ALX); las redes mediadas (Google/Meta/etc.) pagan su parte por separado en sus propios paneles. El usuario pidió UN solo servicio para Android+Windows: con MAX, Windows quedaría sin anuncios (no hay SDK); el único proveedor único en ambas plataformas sería una red web en WebView.
- **Decisión del usuario (2026-12-24): Opción A** — AppLovin MAX solo Android; Windows sin anuncios. Requisito: respetar los toggles existentes de Kaori en Ajustes → Anuncios (`ad_banner_enabled` / `ad_interstitial_enabled`), como Ukiku: si el usuario apaga un formato, no se carga ni se muestra. Pago por PayPal vía Tipalti (mín. USD 100 de la red de AppLovin, NET15). **Bloqueo (2026-12-24):** tras el signup, AppLovin respondió por correo “We're not currently accepting new publisher accounts” — no abrir otra cuenta con otro correo. Sus best practices exigen app viva en tienda válida, email de la cuenta igual al de la ficha y dominio propio con `app-ads.txt` (Kaori aún es APK sideload, sin Play ni dominio); queda pedir el correo completo y consultar a soporte/espera o pivotar a otra red única Android. **Alternativa propuesta (2026-12-24): Unity LevelPlay** — mediación equivalente a MAX, plugin Flutter oficial verificado en pub.dev (`unity_levelplay_mediation`, publisher unity.com; Android/iOS, sin Windows) con banner/intersticial/rewarded/native. Cobro Unity Ads vía Tipalti (PayPal según país en el perfil de pago; artículo de soporte Unity: NET60 con mínimo USD 100 — verificar al registrarse); si se median otras redes, cada una paga su parte por separado, igual que en MAX. El plugin exige Kotlin 2.0+ en Android: revisar al integrar. Pendiente: que el usuario cree la cuenta Unity/LevelPlay paso a paso.
- **Decisión final del usuario (2026-12-24): Adsterra, formato NATIVE únicamente** (descarta MAX/AppLovin, LevelPlay y popunder/social bar/intersticial). Implementación prevista: script de Native Banner de Adsterra dentro de un WebView (`flutter_inappwebview`, ya usado por los extractores) en Inicio/Catálogo, respetando Ajustes → Anuncios; mismo código en Android y Windows. Requisito del panel: dar de alta un “sitio web” (solo dominio) aprobado para generar el código nativo — dominio candidato `yuunokaori.github.io` (ya aloja la landing pública Anidroid-web, con política de privacidad); el código puede personalizarse en layout/fuente/color. Cobro: PayPal vía Hyperwallet, mínimo USD 25 (fee USD 0.65), pagos 1–2 y 16–17 tras hold de 2 semanas. Sitio aprobado en Adsterra: `yuunokaori.github.io` (ID 6309161, 1 unidad Native Banner, categoría Anime, adultos desactivados). Pendiente: copiar el código nativo (“Get code”) y pegarlo en el chat para integrarlo en Kaori vía WebView. Código pegado e integrado (widget `AdsterraNativeBanner`, WebView con altura reportada por JS y origen `yuunokaori.github.io`): verificado en ambos teléfonos (2045) debajo de las pestañas. Ajuste pedido por el usuario: la plantilla actual (4:1) rinde un cuadrado alto; debe cambiarse en el panel a layout horizontal/tirarrectangular. Ubicaciones finales (tras ver Ukiku en el Redmi): tira rectangular 320×50/728×90 **justo encima de la barra de pestañas** en todas las pantallas principales (como Ukiku: franja HOMECENTER sobre Recientes/Favoritos), más tarjeta-anuncio incrustada como una carátula más entre episodios en Inicio (ítem 9 en parrilla/lista) y entre carátulas en Catálogo (ítem 9 de la misma rejilla), con chaflán y etiqueta PUBLICIDAD. Se descartaron la tira bajo las pestañas y el cuadrado nativo. Widget `AdsterraBannerTile` con modos strip/tile; ambos respetan Ajustes → Anuncios → Banner. **Ajuste final del usuario**: las tarjetas incrustadas (Inicio/Catálogo) usan el script **Native** (`bauval.org/21/89e1…`) ocupando todo el ancho/alto de la celda aunque se estire; la tira sobre las pestañas usa los códigos Banner 320×50 (`ab6d…`) / 728×90 (`49f1…`); y al carrusel hero de Inicio se le añade una diapositiva extra con **Social Bar** (`bauval.org/14/b768…`) + **Banner 300×250** (`72c8…`), solo mientras el toggle de anuncios está activo. **Corrección tras capturas 2049**: en celdas altas de catálogo el nativo dejaba bandas vacías; el usuario pidió usar ahí el mismo anuncio del carrusel (300×250 + Social Bar) y **estirar todos los anuncios para ocupar todo el ancho y alto del marco** (escala no uniforme en JS; la tira 320×50 ya no se capa a escala 1 en teléfonos anchos). Además: posición incrustada aleatoria por carga (ítem 5..12, al refrescar/recargar), **segunda diapositiva-anuncio a mitad del carrusel** (total dos: mitad y final), tira pegada a la barra de pestañas (mismo color `surfaceContainer`, alineada abajo) y rendimiento: WebViews de anuncios sin caché y reporte de altura lento (900 ms).

## 14. UPNShare/TurboEmbed resuelto por HTTP (build 2078, 2026-12-26)

- **Causa raíz en builds 2070-2077**: el destino actual de UPNShare es TurboEmbed/Turbovio; los clics (JS sintéticos y toques nativos) nunca lo arrancaban: dos capas de anuncios a pantalla completa (z-index 9999, `direct_link` repetido) se quedaban los toques y abrían popunder, y quitarlas tampoco servía (la puerta nunca avanzaba). En Ukiku parecía funcionar porque prueba servidores en cadena y si UPNShare no entrega, pasa a Zilla.
- **Flujo real (desofuscado del bundle JS de TurboEmbed, índice `Xt`)**: `GET animeav1.uns.bio/api/public/resolve?file1=<id>&host=animeav1.uns.bio` (header `X-Forwarded-Host`; con `&dl=1` pegado al fragmento da 404) → slug de `turboembed.com/<slug>`; cifrar el slug con AES-128-CBC (clave: hex de codepoints de `Xt.keyChars` truncado a 32 — el sufijo por día nunca entra por el truncado, clave estática; IV: `Xt.saltChars` + hex UTF-8 del hostname, truncado a 32); `GET /api/stream/tracking?c=<hex>&transport=body` responde **204** con el JSON de streams cifrado en el header `x-tracking`; al descifrar: `stream{hls,tiktok,tiktok_alt,direct,hls_alt}` servidos como `master.txt` con content-type `application/vnd.apple.mpegurl` (la playlist exige Referer; `uns.bio` sirve).
- **Implementación**: `UpnShareExtractor` reescrito (puro HTTP, sin WebView ni clics), nuevo `AnimeAV1Client.fetchUrlWithHeaders` (status+headers, sin lanzar en 204). Preferencia: `hls` (CDN `s7.*` ruta estable) → `tiktok` → `tiktok_alt` → `direct` → `hls_alt`; fallback legacy AES de uns.bio si TurboEmbed no responde. Verificado aislado en Dart: 0,6–1,8 s, playlist 200 en ambos embeds de prueba (SUB/DUB del ep. 215). Android: ExoPlayer ya decide HLS por `master.`; el fallback WebView además captura `master.txt`.
- **Pendiente**: confirmación del usuario en Moto (build 2078 instalada en ambos teléfonos).


## 15. Salas: servidor compartido + fix flotantes force-episode + /seranfitrión (build 2079, 2026-12-26)

- **Servidor del anfitrión compartido**: presencia ahora anuncia `server/serverLang/serverUrl/followServer`. Panel de sala con interruptor del anfitrión «Invitados con mi servidor» (default ON, `SyncRoomController.setFollowServer` + broadcast `server-follow`). Al reproducir, el anfitrión anuncia su servidor real (el que ganó la carrera de extracción) con `server-switch`; el invitado entra con ese servidor (objetivo inicial forzado y `lockSource` para que la carrera no gane con otro) y sigue los cambios en su posición conservando play/pausa (watchdog 1 s + evento, debounce 10 s; la elección manual del invitado se respeta 60 s). Match por URL de embed exacta → nombre+idioma → nombre (`HLS`≡`Zilla`).
- **Fix flotantes tras force-episode**: `pushReplacementNamed` enlaza la página nueva ANTES del dispose de la vieja, y el dispose viejo borraba `playerOwnsCameras`/callbacks/presencia (botones flotantes con reglas equivocadas). Token de binding en el controlador (`beginPlayerBinding/isCurrentPlayerBinding`): el dispose solo desvincula si aún es el dueño.
- **`/seranfitrión`**: el promovido ahora marca `origHost=true` (antes la sucesión lo degradaba al instante al ver al original presente), hereda la sala pública y limpia `guestReady`; el degradado pierde rol + `origHost` + público + heartbeat. El `play` remoto solo lo obedece el anfitrión ACTUAL (guardia por senderId en el reproductor).
- **Pendiente**: confirmación del usuario en ambos teléfonos (build 2079 instalada en Moto y Redmi).


## 16. Zilla último + guía del reproductor + bienvenida/splash + Ayuda (build 2080, 2026-12-26)

- **Zilla de último**: en el selector del reproductor (partición estable tras MP4Upload) y en `SettingsRepository.availableServers` = TransferIt, MP4Upload, UPNShare, Zilla.
- **Guía del reproductor (primera vez)**: overlay omitible de 4 pasos al verificarse el primer arranque (controles, servidor/idioma, audio desincronizado → cambiar motor, salas). Flag `player_tutorial_done`; en sala avisa a los demás por broadcast `player-tutorial` (start/done/skip → campana).
- **Cambio de reproductor real**: botón ⇄ en la barra de controles (solo Android) que alterna ExoPlayer↔mpv conservando posición/play-pausa (`_toggleEngine`, sesión); antes el motor era fijo por plataforma y el consejo no era accionable.
- **Anuncios del carrusel con estilo**: `AdsterraSocialSlide` con los mismos degradados del hero, título «Espacio patrocinado», sinopsis de apoyo inventada y chips de género (Promociones/Novedades/Apoya a Kaori) tras `IgnorePointer` para no bloquear el clic.
- **Bienvenida 3 pasos**: hero con halo + paso de servidor (TransferIt/MP4Upload con badge RECOMENDADO, guardado como preferido) + paso nuevo de sugerencias (`lib/shared/kaori_tips.dart`, reutilizado en Ajustes). **Splash**: anillo de barrido rotando, halo pulsante, KAORI con letter-spacing expandible y puntos de carga.
- **Ajustes → Ayuda y sugerencias**: Ver sugerencias (diálogo), Reiniciar bienvenida (borra `onboarding_done` y reabre el asistente), Reiniciar guía del reproductor (borra `player_tutorial_done`).
- **Instalación solo en Moto G84** por instrucción del usuario (Redmi queda en 2079). Pendiente: confirmación visual del usuario (splash, bienvenida vía reinicio, guía, botón de motor, carrusel).


## 17. Botón ⇄ = cambio de servidor + fix stretch-to-fit + banner/episodio + anuncios en vivo sin hueco (build 2081, 2026-12-27)

- **Motor fuera**: eliminado el interruptor ExoPlayer↔mpv (código y textos). El botón ⇄ ahora cambia al SIGUIENTE servidor en el mismo minuto (`_switchToNextServer`, conserva posición/play-pausa); sugerencias y guía recomiendan cambiar de servidor ante audio desincronizado.
- **Stretch-to-fit (logs Moto)**: Dart alternaba bien (`aspect -> fill fit=BoxFit.fill` repetido), pero en `ExoKaoriPlayer.buildSurface` el `FittedBox` estaba dentro de un `Center` con constraints sueltas y se dimensionaba a los píxeles del video: nunca estiraba. Ahora va directo bajo `Positioned.fill` (constraints ajustadas).
- **Carrusel sin banner**: los extras de `_loadPopularBanners` ya no usan la portada como falso backdrop (quedaba `backdrop=null`) y el fallback existente rellena con la imagen del último episodio publicado de ese anime (o el más reciente del payload).
- **Anuncios en vivo sin hueco**: `SettingsRepository.adBannerNotifier` (ValueNotifier) siembra/actualiza en get/set; Inicio y Catálogo escuchan y, con anuncios apagados, el slot NO se inserta (grid sin celda vacía, lista sin fila de 170px); la tira/tarjeta también colapsa en vivo. Sin reiniciar la app.
- **Instalación solo en Moto G84** (Redmi sigue en 2079). Pendiente: confirmación del usuario (⇄ mismo minuto, stretch, banner por episodio, toggle de anuncios en vivo).


## 18. Carrusel: fallback real ante backdrop 403 (build 2082, 2026-12-27)

- **Diagnóstico por sonda HTTP**: `AnimeDto.backdropUrl` siempre se construye (`backdrops/\.jpg`); sin banner subido el CDN responde **403** (probado: Diamond no Ace, Yozakura S2P2, Kouran Reijou…), mientras `screenshots/\/\.jpg` respondió 200 en todos los casos. El chequeo anterior por URL no-vacía dejaba pasar el 403 → placeholder (por eso «seguía igual» tras la 2081).
- **Fix**: `KaoriImage.fallbackUrl` (al fallar la principal, muestra la secundaria; placeholder solo si ambas fallan). `_BannerItem.fallbackUrl` = screenshot del último episodio (extras vía details.id/episodesCount) o thumbnail del payload (featured); el hero lo pasa a `KaoriImage` con la portada como último recurso.
- **Instalación solo en Moto G84**. Pendiente: confirmación visual del usuario en el carrusel.


## 19. Precarga carrusel + diagnóstico de márgenes de la tira (build 2083, 2026-12-27)

- **Precarga**: al cargar Inicio se precargan backdrop+fallback+portada de cada banner al ancho de decodificación del hero (`precacheKaoriImage`) para que no aparezcan al pasar ni recarguen al volver. (`PageView.cacheExtent` no existe en este Flutter; retirado.)
- **Diagnóstico tira (temporal, flags `_kDebugAdMargins`/`_kDebugStripBox`)**: bordes magenta/lima en la tira, línea cian sobre la NavigationBar y caja roja translúcida tras el WebView. Métricas Moto: ancho lógico 432, escala 1.35, caja 67.5dp, JS reporta 68 — la caja calza con el creativo; el hueco visible estaría dentro del WebView o en el padding interno de la barra (a confirmar con captura del usuario).
- **Instalación solo en Moto G84**. Pendiente: captura del usuario para eliminar el espacio exacto y quitar las guías.


## 20. Tira calibrada por píxeles + idioma por anime + carrusel keep-alive (build 2084, 2026-12-27)

- **Tira (diagnóstico con captura del usuario, 2083)**: lima toca cian (layout pegado); el hueco era la banda transparente DENTRO del iframe: caja 176px vs creativo ~126px (72%, 50dp) medidos al píxel en la captura 1080x2400. El iframe mide 68dp igual que la caja (el creativo corto está en su documento cross-origin). Fix: caja móvil = fullH x 0.75 calibrado; guías apagadas.
- **Idioma por anime**: `lib/features/player/data/anime_language_store.dart` — JSON `kaori_anime_languages.json` en la carpeta de soporte de la app (Android interno, Windows %APPDATA%): `{animes:{slug:SUB|DUB}, globalLang, dialogDismissed}`. Resolución: pin por anime → global → preferencia de Ajustes. Diálogo al entrar a un anime SUB+DUB sin decisión (casillas «aplicar a todos» —fija globalLang y limpia pines— y «no mostrar otra vez») y tras cambio manual de idioma en el selector; reactivable en Ajustes → Ayuda (interruptor «Preguntar idioma por anime»). En sala con servidor del anfitrión bloqueado no pregunta.
- **Carrusel**: precarga (2083) + `_KeepAliveHero` (AutomaticKeepAlive) + `KaoriImage.fadeInDuration` en cero para el hero: al volver a una diapositiva la imagen ya está pintada.
- **Instalación solo en Moto G84**. Pendiente: confirmación (tira pegada sin guías, diálogo de idioma, carrusel sin parpadeo).


## 21. Precarga al abrir + diÃ¡logo de idioma minimalista + contraseÃ±a Google + perfiles Cuenta0-4 + amigos (build 2085, 2026-12-27)

- **Precarga en StartupGate**: al abrir la app se precargan banner/screenshot/portada de featured + mejores valorados (mismo ancho de decodificaciÃ³n del hero) vÃ­a `preloadKaoriImage` (sin contexto, directo al imageCache). Las imÃ¡genes ya estÃ¡n ahÃ­ cuando el carrusel rota.
- **DiÃ¡logo de idioma rediseÃ±ado**: tarjetas grandes *EspaÃ±ol latino* (lima) / *JaponÃ©s subtitulado* (cyan) con badge ES/JP, texto corto (Â«Seleccionar idioma / Â¿CÃ³mo quieres verlo?Â»), toggles mÃ­nimos para aplicar-a-todos y no-mostrar. Modo manual: la tarjeta actual marcada (tocarla = solo esta vez; la otra = guardar).
- **ContraseÃ±a obligatoria tras Google**: `AccountService.needsPassword` (proveedores solo google) + `setAccountPassword` (`updateUser(password:)`) + diÃ¡logo forzado en el arranque (`showSetPasswordDialog`) y fila en Ajustes â†’ Cuenta mientras falte. El nombre de usuario de Google ya venÃ­a de `full_name`/`name` en `_mapUser`.
- **Perfiles locales (mÃ¡x. 5)**: `lib/core/account/profile_service.dart` + JSON `kaori_profiles.json` en app-support. Slots â†’ carpetas visibles `Kaori/Cuenta<slot>/listas/` (migraciÃ³n best-effort desde `Kaori/listas/`). Pantalla estilo Netflix (`profile_picker_page.dart`): caras vectoriales (`profile_face.dart`, 8 presets), tarjeta `+` para agregar (invitado directo o con inicio de sesiÃ³n; si hay foto de Google se elige foto vs cara), PIN de 4 dÃ­gitos (hash SHA-256 con sal por perfil), administrar (nombre/cara/PIN/foto/default/borrar), y `defaultProfileId` en Ajustes â†’ Cuenta (Â«Perfil al abrir la appÂ»); sin default, pregunta en cada arranque. La sesiÃ³n de Supabase sigue siendo Ãºnica/global: los perfiles son personas del dispositivo; el invitado sigue invitado hasta iniciar sesiÃ³n dentro del perfil.
- **Amigos**: `FriendsService` sobre `profiles` (existente, bÃºsqueda por username) + tabla nueva `friendships`. UI en Ajustes â†’ Cuenta â†’ Amigos (`friends_page.dart`): buscar, enviar solicitud, aceptar/rechazar, lista. **Falta paso manual del usuario en Supabase** (SQL Editor, pegar tal cual):
  ```sql
  create table if not exists public.friendships (
    requester_id uuid not null references auth.users(id) on delete cascade,
    addressee_id uuid not null references auth.users(id) on delete cascade,
    status text not null default 'pending' check (status in ('pending','accepted')),
    created_at timestamptz not null default now(),
    primary key (requester_id, addressee_id),
    check (requester_id <> addressee_id)
  );
  alter table public.friendships enable row level security;
  create policy "friendships: ver las mÃ­as" on public.friendships for select to authenticated using (auth.uid() = requester_id or auth.uid() = addressee_id);
  create policy "friendships: enviar" on public.friendships for insert to authenticated with check (auth.uid() = requester_id);
  create policy "friendships: responder" on public.friendships for update to authenticated using (auth.uid() = addressee_id) with check (auth.uid() = addressee_id);
  create policy "friendships: borrar" on public.friendships for delete to authenticated using (auth.uid() = requester_id or auth.uid() = addressee_id);
  ```
  Si da error de policy duplicada al reintentar, anteponer `drop policy if exists "<nombre>" on public.friendships;` a cada create policy.
- **InstalaciÃ³n solo en Moto G84**. Pendiente: confirmaciÃ³n visual (precarga, diÃ¡logo, perfiles/PIN/default, contraseÃ±a si aplica) y corrida del SQL de friendships por el usuario.


## 22. Amigos en tiempo real + invitaciÃ³n a sala con ventana flotante (build 2087, 2026-12-27)

- **BÃºsqueda en vivo** en Amigos (debounce 350ms mientras escribes) + refresco en tiempo real: canal Postgres changes sobre `friendships` + sondeo de respaldo cada 6s con la pantalla abierta; al aceptar, el amigo aparece al instante en la lista.
- **BotÃ³n Â«AmigosÂ»** en el panel de sala: junto al cÃ³digo al crear/unirse (lobby) y junto al cÃ³digo ya creado (sala activa). En modo invitaciÃ³n, cada amigo lleva `+` que envÃ­a la invitaciÃ³n de sala.
- **Invitaciones**: `RoomInviteService` por broadcast de Supabase al canal personal `kaori-user-<uid>` (sin tabla nueva); `RoomInviteOverlay` global en MaterialApp.builder muestra la tarjeta flotante Aceptar/Rechazar sobre cualquier pantalla; aceptar une a la sala y abre el lobby. La 2086 quedÃ³ como paso intermedio (la final instalada es la 2087).
- **SQL paso manual del usuario** (Supabase â†’ SQL Editor; si ya corriÃ³ el Â§21, correr SOLO la Ãºltima lÃ­nea â€” si dice que ya es miembro, ignorar):
  ```sql
  create table if not exists public.friendships (
    requester_id uuid not null references auth.users(id) on delete cascade,
    addressee_id uuid not null references auth.users(id) on delete cascade,
    status text not null default 'pending' check (status in ('pending','accepted')),
    created_at timestamptz not null default now(),
    primary key (requester_id, addressee_id),
    check (requester_id <> addressee_id)
  );
  alter table public.friendships enable row level security;
  create policy "friendships ver" on public.friendships for select to authenticated using (auth.uid()=requester_id or auth.uid()=addressee_id);
  create policy "friendships enviar" on public.friendships for insert to authenticated with check (auth.uid()=requester_id);
  create policy "friendships responder" on public.friendships for update to authenticated using (auth.uid()=addressee_id) with check (auth.uid()=addressee_id);
  create policy "friendships borrar" on public.friendships for delete to authenticated using (auth.uid()=requester_id or auth.uid()=addressee_id);
  alter publication supabase_realtime add table public.friendships;
  ```
- **InstalaciÃ³n solo en Moto G84 (2087)**. Pendiente: corrida del SQL por el usuario + prueba entre dos cuentas (bÃºsqueda en vivo, invitaciÃ³n flotante).


## 23. Fixes post-2090: contraseÃ±a (marca en servidor), historial por perfil, clon de Cuenta0 (builds 2089-2091, 2026-12-27)

- **ContraseÃ±a Google**: la contraseÃ±a vive en `auth.users.encrypted_password` (Supabase, nunca en la app ni en `public.profiles`). La detecciÃ³n ahora es del lado servidor: `setAccountPassword` hace UN `updateUser(password + data:{password_set:true})` â†’ `auth.users.raw_user_meta_data.password_set`, leÃ­do por `needsPassword` (identidades google-only + sin marca). CachÃ© local por uid solo como respaldo offline. Nota: pedirÃ¡ crearla una Ãºltima vez para estampar la marca; despuÃ©s no vuelve en ningÃºn dispositivo. (La 2089 incluÃ­a solo la cachÃ© local; la 2091 ya trae la marca en servidor.)
- **Historial por perfil**: `HistoryRepository` con llave por slot â€” Cuenta0 conserva `watch_history_v1` (historial y marcas de visto intactos), CuentaN usa `watch_history_v1_cuenta<N>`. Recarga al cambiar de perfil en el arranque (`reloadForActiveProfile`). Las listas ya iban por perfil desde la 2085/2086 (cachÃ© por slot + carpeta `Kaori/Cuenta<slot>/listas`, nube solo para el perfil dueÃ±o de la sesiÃ³n).
- **Clon al cancelar perfil**: en Â«Agregar perfil â†’ Iniciar sesiÃ³nÂ», cancelar/omitir/fallar reutilizaba la sesiÃ³n global de Cuenta0 y creaba un perfil clon. Fix: se captura la sesiÃ³n previa; si no hubo login nuevo se exige confirmaciÃ³n explÃ­cita, y si el correo ya tiene perfil se aborta con aviso. Cara aleatoria al crear perfiles (desde la 2085).
- **Amigos**: la bÃºsqueda ya funciona tras la policy `profiles lectura autenticados` (RLS). El error `PGRST205` al agregar confirmÃ³ que falta correr el SQL de `friendships` del Â§22 (pendiente del usuario).
- **InstalaciÃ³n solo en Moto G84 (2091)**. Pendiente: SQL de friendships por el usuario + verificar que el diÃ¡logo de contraseÃ±a no reaparece y que cancelar un perfil ya no crea clones.


## 24. Carpetas Cuenta(<id>) + cuenta.txt + historial.json + subtÃ­tulo sin fuga (builds 2092-2093, 2026-12-27)

- **Carpetas por cuenta**: `Kaori/Cuenta(<id>)/listas/` con id Ãºnico nunca reutilizado (nuevos: `u<timestamp36><rand4>`; el inicial conserva `cuenta0`). MigraciÃ³n por copia desde `listas/` (pre-perfiles) y `Cuenta<slot>/` (2085-2091) a la carpeta por id; las carpetas viejas quedan como archivo. Borrar un perfil no borra su carpeta.
- **`cuenta.txt`** en cada carpeta de cuenta (nombre, id, PIN si se configurÃ³ â€”texto plano a peticiÃ³n del usuario, con la salvedad de seguridad anotadaâ€”, tipo invitado/vinculada). Se escribe en cada `_save()` y al cargar perfiles existentes (fix 2093: verificado en Moto G84 â€” `Cuenta(cuenta0)` con su nombre/PIN/correo vinculado y `Cuenta(cuenta1)` invitado sin PIN).
- **Historial espejo**: `listas/historial.json` por cuenta, espejo del historial del perfil activo (se escribe en cada persistencia y al cargar desde prefs si falta). Fuente principal: prefs por perfil (Cuenta0 conserva `watch_history_v1` intacto, sin perder su historial ni marcas de visto); el JSON es respaldo/restauraciÃ³n si prefs estÃ¡ vacÃ­o. Verificado en Moto: `historial.json` presente en Cuenta(cuenta0)/listas.
- **Sin fuga de correo**: el subtÃ­tulo del Ã­ndice de Ajustes y la secciÃ³n Cuenta muestran la persona activa (invitado: Â«Invitado Â· Cuenta(<id>)Â») y nunca el correo de la sesiÃ³n global; nombre/avatar/listas/historial siguen a la persona seleccionada. La cuenta de Supabase (sesiÃ³n global) se muestra solo cuando el perfil activo es el dueÃ±o de la sesiÃ³n.
- **InstalaciÃ³n solo en Moto G84 (2093)**.


## 25. Cuenta y datos rediseÃ±ado + signOut expulsa perfiles vinculados + pase de rendimiento (build 2094, 2026-12-28)

- **SecciÃ³n Cuenta y datos** (`_buildAccountSection`): avatar grande centrado (110dp, cara/foto de la persona activa), nombre centrado, correo debajo (en invitado: su carpeta `Cuenta(<id>)`, nunca el correo de la sesiÃ³n), luego filas **Cambiar de cuenta** (abre el selector de perfiles standalone; al elegir recarga listas+historial) y **Cuenta y datos** (gestiÃ³n). Las opciones de imagen personalizada quedan solo para el dueÃ±o de la sesiÃ³n. Esto corrige el tap que llevaba a iniciar sesiÃ³n estando ya iniciada.
- **PÃ¡gina de cuenta**: filas nuevas Â«Nombre de usuarioÂ» (editar â†’ `AccountService.updateUsername`: metadata + `profiles` + nombre de la persona si es la dueÃ±a de la sesiÃ³n) y Â«Agregar contraseÃ±aÂ» cuando `needsPassword`. Cerrar sesiÃ³n (`signOut`) ahora quita del selector los perfiles vinculados a ese correo (`ProfileService.removeProfilesLinkedTo`, garantiza â‰¥1 invitado; las carpetas quedan archivadas).
- **Rendimiento** (logs: rÃ¡fagas de 30â€“140 frames saltados navegando): fondo decorativo envuelto en `RepaintBoundary` (se pinta una vez en su capa, no con cada frame); keep-alive del carrusel solo para animes (las diapositivas-anuncio ya no retienen WebViews corriendo scripts fuera de pantalla).
- **InstalaciÃ³n solo en Moto G84 (2094)**. Pendiente: confirmaciÃ³n de fluidez navegando y del flujo cambiar-de-cuenta â†’ cerrar sesiÃ³n â†’ el perfil ya no aparece en el selector.


## 26. Ajustes: cabecera en el Ã­ndice + anuncios pausados sin recargar + rendimiento (builds 2095-2097, 2026-12-28)

- **Ãndice de Ajustes**: cabecera grande centrada (avatar 110dp de la persona activa, nombre, correo/invitado) con la fila **Mis listas Â· Historial Â· Amigos** en una lÃ­nea; la secciÃ³n Cuenta y datos quedÃ³ compacta (persona, Cambiar de cuenta, Cuenta y datos â†’ gestiÃ³n, imagen personalizada solo del dueÃ±o de la sesiÃ³n). La pÃ¡gina Cuenta suma editar nombre de usuario (`updateUsername` en Supabase + sync de la persona dueÃ±a) y agregar contraseÃ±a si falta. `signOut` expulsa del selector los perfiles vinculados a esa cuenta (carpetas archivadas intactas).
- **Anuncios sin recargar y sin costo en segundo plano** (el usuario confirmÃ³ que desactivarlos volvÃ­a la app inmediata): nada se quitÃ³ (Social Bar restaurado tras un intento en 2095). `_CarouselAdView` y la tira ahora son pausables vÃ­a `InAppWebViewController.pause()/resume()` (flutter_inappwebview 6.1.5): montados siempre (cero recargas al cambiar de pestaÃ±a o volver al slide), pausados cuando estÃ¡n fuera de pantalla (slide >1 pÃ¡gina, ruta encima del shell, Inicio oculto en la tarjeta de episodios). Keep-alive en todas las diapositivas del carrusel. Reportes JS espaciados (fit 2000ms, strip 2500ms).
- **Rust descartado con criterio**: el costo de los anuncios es Chromium/JS dentro del WebView, no Dart; un puente Rust no lo reduce. El trabajo Dart pesado ya corre en isolates.
- **Rendimiento extra**: parseo HTML/SvelteKit en `Isolate.run` (home, catÃ¡logo, detalle, episodios, horario en el scraper); carrusel pausado cuando Inicio no es visible (seÃ±al de pestaÃ±a del shell + RouteAware); fondo tras `RepaintBoundary`; cachÃ© de imÃ¡genes acotada (400 imgs / 120MB en main); delegates sin keep-alive automÃ¡tico en grids.
- **InstalaciÃ³n solo en Moto G84 (2097)**. Pendiente: confirmaciÃ³n de fluidez con anuncios y de que no recargan al cambiar de pestaÃ±a.


## 27. Ãndice de Ajustes con cabecera + PIN automÃ¡tico + anuncios de una sola superficie activa (builds 2095-2098, 2026-12-28)

- **Ãndice de Ajustes**: cabecera grande centrada (avatar 110dp de la persona activa, nombre, correo/invitado) con **Mis listas Â· Historial Â· Amigos** en una lÃ­nea; la secciÃ³n Cuenta y datos quedÃ³ compacta (persona, Cambiar de cuenta, Cuenta y datos, imagen solo del dueÃ±o). La pÃ¡gina Cuenta suma editar nombre de usuario y agregar contraseÃ±a si falta. Al cerrar sesiÃ³n, los perfiles vinculados salen del selector (carpetas archivadas).
- **PIN automÃ¡tico**: al completar el 4Âº dÃ­gito correcto el perfil se abre solo, sin botÃ³n.
- **Anuncios (una sola superficie activa)**: `kaoriCarouselAdActive` â€” cuando la diapositiva actual del carrusel es anuncio, tira y tarjetas se pausan. `_CarouselAdView` ahora es Stateful con `paused` (pause()+pauseTimers()/resume): el WebView del carrusel solo se monta a â‰¤1 pÃ¡gina de la actual (placeholder lejos) y pausado hasta ser actual; keep-alive en todas las diapositivas (sin recargas al cambiar de pestaÃ±a). Ajustes WebView endurecidos: superficies opacas (hardware, sin fondo transparente), sin scroll propio, reportes JS espaciados (fit 2000ms, strip 2500ms), tira pausada si otra ruta tapa el shell.
- **Rust evaluado y descartado con evidencia**: en Android wry envuelve el mismo `android.webkit.WebView`; CEF serÃ­a mÃ¡s pesado. El costo es Chromium compositando creativos, no Dart/Rust. El trabajo CPU de Dart ya corre en isolates.
- **Rendimiento extra**: parseo del scraper en `Isolate.run` (home/catÃ¡logo/detalle/episodios/horario); carrusel pausado si Inicio no es visible (seÃ±al de pestaÃ±a + RouteAware); pestaÃ±as perezosas en el shell (CatÃ¡logo/Horario/Ajustes no se construyen hasta visitarlos: nada de cargas de red ocultas al arrancar); precarga de imÃ¡genes escalonada tras el arranque; cachÃ© de imÃ¡genes acotada (400/120MB); delegates de grids sin keep-alive automÃ¡tico; fondo tras RepaintBoundary.
- **InstalaciÃ³n solo en Moto G84 (2098)**. Pendiente: confirmaciÃ³n de fluidez navegando con anuncios ON y PIN automÃ¡tico.


## 28. Fuera anuncios del carrusel + tira/tarjetas siempre vivas (build 2099, 2026-12-28)

- **RegresiÃ³n 2098 corregida**: `WebView.pause()/resume()` dejaba la superficie en negro al volver de otra pestaÃ±a en CatÃ¡logo y en los episodios de Inicio (dispositivo Moto). En 2099 la tira y las tarjetas vuelven a estar siempre vivas (sin pausa nunca): cambian de pestaÃ±a sin recargar ni ennegrecer (IndexedStack conserva las pÃ¡ginas).
- **Carrusel sin anuncios**: eliminadas las diapositivas-anuncio del hero (el WebView mÃ¡s pesado: Social Bar + 300x250 animando en el PageView). Quedan solo 3 superficies de publicidad: tira sobre la barra de pestaÃ±as y una tarjeta en episodios de Inicio y otra en CatÃ¡logo.
- La infraestructura `paused` en los widgets de anuncio queda inerte (nadie la activa): `kaoriCarouselAdActive` nunca se activa sin slides-anuncio.
- **InstalaciÃ³n solo en Moto G84 (2099)**. Pendiente: confirmaciÃ³n de que al cambiar de pestaÃ±a los anuncios se ven bien (sin negro) y de la fluidez general.


## 29. Carrusel solo con banner real + botones Descargar (UI) + â‡„ mismo idioma + veredicto Rust/WebView (build 2100, 2026-12-28)

- **Carrusel sin relleno**: solo entran animes cuyo backdrop responde HEAD 200 (`ApiClient.urlExists` â†’ `AnimeAV1Client.headUrl`). Sin banner real â†’ fuera del carrusel (sin screenshots de episodio de relleno ni trabajo extra por imagen).
- **Descargar (UI por ahora, sin motor)**: botÃ³n junto a TrÃ¡iler en la ficha â†’ diÃ¡logo con casillas por episodio (todos/limpiar, descarga en orden desde los primeros; al confirmar avisa que llega en prÃ³xima actualizaciÃ³n). BotÃ³n de descarga junto a Servidores en los controles del reproductor â†’ diÃ¡logo Â«Â¿Deseas descargar este episodio?Â».
- **Idioma**: el diÃ¡logo inicial y el de cambio manual solo aparecen si el anime tiene SUB y DUB (con un solo idioma no hay nada que elegir).
- **BotÃ³n â‡„**: cicla solo entre servidores del mismo idioma (nunca salta de idioma), conservando posiciÃ³n.
- **Rust/WebView investigado**: `webview_cef` (pub.dev) es solo escritorio (Windows/macOS/Linux), descarga ~330MB de CEF completo â€” mÃ¡s RAM, no menos, y sin Android. wry en Android envuelve el mismo `android.webkit.WebView`. El equipo tiene rustc 1.100 pero sin targets Android instalados; un puente Rust no tocarÃ­a el costo real (Chromium compositando anuncios), ya atendido con pausa/una sola superficie activa/parsing en isolates. No se integrÃ³ Rust.
- **InstalaciÃ³n solo en Moto G84 (2100)**. Pendiente: confirmaciÃ³n de fluidez y de los botones de descarga (UI).


## 30. AdiÃ³s tira + carrusel solo Windows + trÃ¡iler WebView + ajustes/idioma por cuenta + descargas v1 + bienvenida por perfil (build 2103, 2026-12-28)

- **Tira eliminada en ambos sistemas** (ya no hay banner pegado a la barra de navegaciÃ³n). Anuncios del carrusel solo en Windows; en Android el hero es solo animes. Las tarjetas en feeds se mantienen.
- **TrÃ¡iler directo por WebView** primero (embed de YouTube instantÃ¡neo); la extracciÃ³n por clientes solo si el embed estÃ¡ bloqueado/no disponible (probe â†’ fallback). Elimina esperas de hasta ~100s.
- **PÃ¡gina Cuenta consciente de la persona** (captura del Moto): en invitado/separada ya no muestra correo, nombre de Google, Drive ni cerrar sesiÃ³n de la cuenta de sesiÃ³n; muestra su cara, nombre y `Invitado Â· Cuenta(<id>)`, con Iniciar sesiÃ³n (vincula la persona) y Cambiar de cuenta.
- **Ajustes por cuenta en JSON**: `SettingsRepository` por perfil â€” Cuenta0 conserva SharedPreferences intactas (sin migraciÃ³n); otros perfiles usan `kaori_settings_<id>.json` en app-support. Al crear un perfil se siembra desde los ajustes actuales. `AnimeLanguageStore` tambiÃ©n por cuenta (`kaori_anime_languages(_<id>).json`, Cuenta0 conserva el archivo original). Editor en Ajustes â†’ Ayuda: quitar idiomas por anime o reiniciar todo (vuelve a preguntar). El tutorial del reproductor tambiÃ©n es por cuenta.
- **Bienvenida por perfil**: cada perfil NUEVO (`welcomeSeen=false`; los preexistentes quedan marcados por compatibilidad) muestra el asistente la primera vez que se selecciona (arranque o cambio desde Ajustes). El PIN de acceso se envÃ­a solo al completar el 4Âº dÃ­gito correcto. Caras nuevas (azul/magenta/naranja/roja primero) con saludo/parpadeo animado en el selector.
- **Descargas v1 (estilo Ukiku)**: `DownloadService` con cola persistente por cuenta; MP4 streaming con pausa/reanudaciÃ³n por rangos (Dart), HLSâ†’MP4 con Media3 Transformer nativo recibiendo el HLS desde un proxy localhost en Dart que inyecta Referer/UA (Transformer 1.8 no acepta fuente personalizada; `ProgressHolder.progress` int). Archivos visibles en `Kaori/Descargas/<Anime> - Episodio <n>.mp4`. Botones en ficha (selector de episodios en orden) y reproductor (Â«Â¿Deseas descargar este episodio?Â»). Cola visible en Ajustes â†’ Descargas con progreso/pausa/reanudar/cancelar/reintentar. ReproducciÃ³n offline desde la cola y desde Inicio en modo sin conexiÃ³n (lista de descargados del perfil).
- **Idioma**: el diÃ¡logo (inicial y tras cambio manual) solo aparece si el anime tiene SUB y DUB. El botÃ³n â‡„ cicla solo dentro del mismo idioma.
- **Carrrusel**: solo animes con banner real (HEAD 200); sin banner â†’ fuera.
- **InstalaciÃ³n en ambos telÃ©fonos (Moto G84 + Redmi) por instrucciÃ³n del usuario** (la 2102 fallÃ³ en Kotlin: API Transformer 1.8 corregida y verificada en el AAR).


## 31. Fix caras animadas invisibles (build 2105, 2026-12-28)

- **Bug**: la rama animada de `ProfileFaceAvatar` pintaba el `CustomPaint` sin `SizedBox` â†’ en el selector quedaba con alto cero (invisible, sin error en logs). Verificado por captura en Moto G84: el invitado no mostraba cara. Fix: caja de tamaÃ±o fijo `size` tambiÃ©n en la versiÃ³n animada (saludo + parpadeo).
- **Nota de Ã­ndice**: al reordenar presets (2104: azul/magenta/naranja/roja primero), los `faceIndex` guardados apuntan a presets distintos que antes (p. ej. el invitado quedÃ³ en la slate Â«coolÂ»); se cambia desde Administrar perfiles.
- **InstalaciÃ³n en ambos telÃ©fonos (2105)**.


## 32. Offline completo: ficha cacheada sin listas, rejilla en Inicio, aviso en CatÃ¡logo, horario cacheado (build 2108, 2026-12-28)

- **CachÃ© de ficha al descargar**: `OfflineAnimeCache` por cuenta guarda la ficha completa (sinopsis, gÃ©neros, score, portada, banner, aÃ±o, tipo, estado, temporada) al completar la primera descarga de un anime, con backfill para descargas previas. La ficha sin red restaura desde cachÃ© mostrando **solo los episodios descargados** (con screenshot); los botones de listas se atenÃºan y bloquean con aviso (Â«Modo sin conexiÃ³n: las listas necesitan conexiÃ³nÂ») â€” sin red no se puede agregar a listas, solo ver datos/episodios descargados.
- **Inicio offline**: rejilla tipo CatÃ¡logo (`AnimeCard` portrait, portada, conteo de episodios, â–¶ al primer descargado) agrupada por anime desde las descargas completadas (propias + compartidas de otros perfiles, carpeta visible Ãºnica).
- **CatÃ¡logo offline**: chequeo de conectividad al visitar la pestaÃ±a; sin red muestra el aviso Â«Modo sin conexiÃ³n Â· No disponible Â· Solo modo onlineÂ» incluso con datos cacheados en memoria (antes el error solo aparecÃ­a sin datos previos).
- **Horario offline**: `ApiClient.getSchedule` cachea el horario en app-support en cada carga exitosa (y al abrir la app) y lo sirve sin conexiÃ³n.
- **Descargas**: progreso al 1% + velocidad (EMA) en la cola; archivos `Kaori/Descargas/<Anime> - Episodio <n> (EspaÃ±ol latino|JaponÃ©s subtitulado).mp4`; reproducirlas usa el PlayerPage normal (mismas reglas de orientaciÃ³n/fullscreen, marca visto en el historial de la cuenta activa, sin botÃ³n de descargar en local). Completadas compartidas entre perfiles (se ven y reproducen desde cualquier cuenta).
- **Buscador de episodios**: lÃ­nea sticky sin fondo (solo buscador + botones) y teclado numÃ©rico.
- **Caras**: gris reemplazada (celeste); sin traslaciÃ³n/rotaciÃ³n â€” solo gestos en el lugar por expresiÃ³n (azul: miradas + sonrisa que se ensancha; guiÃ±o periÃ³dico; pupila orbital; parpadeo lento dormida; rebote naranja; pulso sonrisa naranja).
- **InstalaciÃ³n en ambos telÃ©fonos (2108)**.


## 33. CachÃ© offline visible + backfill, descarga con idioma elegido, caras v2 (build 2109, 2026-12-28)

- **CachÃ© de animes en carpeta visible**: `offline_animes.json` vive en `Kaori/Cuenta(<id>)/` (lectura con fallback al archivo legado en app-support), con logs de acierto/fallo por slug. Backfill al cargar la cola: los animes descargados antes de la cachÃ© se completan solos con conexiÃ³n. Se dispara al montar Inicio (en el selector de perfiles aÃºn no corre).
- **Descarga con idioma**: selector EspaÃ±ol latino/JaponÃ©s subtitulado en el diÃ¡logo de la ficha y botones de idioma en el diÃ¡logo del reproductor; `DownloadService.enqueue(languageType:)` pisa la preferencia al encolar. Nombre de archivo con etiqueta de idioma.
- **Progreso fino + velocidad**: notificaciÃ³n por cada 1% y velocidad EMA (MB/s o KB/s) en la cola, tambiÃ©n estimada por crecimiento del archivo en HLS.
- **Descargas compartidas**: completadas de otros perfiles se fusionan en la cola (solo lectura salvo ver/borrar archivo) y en el modo sin conexiÃ³n; el archivo vive en la carpeta visible Ãºnica `Kaori/Descargas/`.
- **Caras v2**: sin traslaciÃ³n/rotaciÃ³n; gestos por expresiÃ³n en el lugar â€” azul con pupilas que miran + estrella + sonrisa que se ensancha (la mÃ¡s animada), magenta con lengua, naranja con dientes separados, roja con pupila orbital, dormida con Â«zÂ» flotantes y parpadeo lento, guiÃ±o periÃ³dico, rubor y cejas. Gris reemplazada por celeste. Bug de la versiÃ³n animada sin tamaÃ±o reparado (verificado por captura en Moto: las 8 caras se renderizan en el selector de Â«Elige tu caraÂ»).
- **InstalaciÃ³n en ambos telÃ©fonos (2109)**.


## 34. Caras limpias v3 + elecciÃ³n de idioma offline + cachÃ© visible con logs (build 2110, 2026-12-28)

- **Caras rehechas limpias** (pedido del usuario tras no gustarle las anteriores): formas simples estilo las referencias Netflix â€” sin cejas/rubor/brillos/lengua/z's. Solo gestos en el lugar: azul con miradas (ojos completos que se desplazan) + sonrisa que se ensancha (la mÃ¡s animada), magenta ojos cerrados felices, naranja dientes, roja pupila orbital, dormida parpadeo lento, guiÃ±o periÃ³dico. Gris eliminada (celeste en su lugar). Verificado por captura en Moto (selector con invitado renderizando).
- **Episodio descargado en ambos idiomas**: al tocarlo en la ficha offline pregunta EspaÃ±ol latino/JaponÃ©s subtitulado (con el archivo de cada versiÃ³n) y reproduce la elegida en el PlayerPage normal.
- **CachÃ© offline**: archivo visible `Cuenta(<id>)/offline_animes.json` con logs por slug en completar/backfill (fallos ya no silenciosos); backfill al cargar la cola para descargas previas a la cachÃ©.
- **InstalaciÃ³n en ambos telÃ©fonos (2110)**. Pendiente del usuario para GitHub: `gh auth login` + confirmar repo `kaori` (renombrar `aniku` o crear nuevo).

## 35. Publicacion 0.3.0 + web con puerta de politica y radio (build 3001, 2026-12-28)

- **Repo renombrado** `YuunoKaori/aniku` -> `YuunoKaori/kaori`; `AppConfig.githubRepo = 'kaori'`, version `0.3.0+4`. Primer commit completo + push `main`; la web vive en la raiz del repo y la copia en `website/` se mantiene sincronizada. Nota: los telefonos tenian instalada una build de prueba con versionCode 3000, por lo que la build de release quedo como **3001** (Android rechaza downgrades).
- **Doble toque atras para salir** en el shell (`PopScope` + snackbar «Presiona de nuevo para salir», ventana 2 s); no afecta el atras de rutas hijas.
- **Actualizacion Windows in-app silenciosa**: descarga el setup, lo instala con `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART` via PowerShell y relanza la app actualizada.
- **Instalador Inno renovado**: textos nuevos (perfiles/descargas), carpeta `Kaori\Descargas`, URLs al repo `kaori` y adaptacion al tema del sistema via `AppsUseLightTheme` (Cardinal; fondo navy/texto claro en oscuro, blanco/oscuro en claro). Setup final: 53 MB.
- **Bienvenida consciente de sesion**: si ya hay sesion (p. ej. el perfil se creo con login), el paso 3 muestra «Ya iniciaste sesion como ...» con Continuar / Usar otra cuenta, no el formulario otra vez.
- **Invitado -> cuenta con fusion**: al iniciar sesion desde un perfil invitado, `linkGuestProfileToCurrentSession` lo registra: carpeta renombrada a `Cuenta(<uid>)` (`linkedUserId`) y listas locales fusionadas a la nube; si la cuenta ya tenia perfil, se fusionan carpeta (listas/historial/offline), bucket de historial, ajustes e idioma por anime en ese perfil y el invitado desaparece quedando activa la cuenta.
- **Web**: sin emojis (SVG propios; bug de comillas dobles en los strings SVG que rompia todo el JS — corregido y validado con `node --check`, esa era la causa de que «no cargara bien»); tarjetas de descarga estaticas de respaldo visibles aunque la API de GitHub tarde; sin animacion continua de fondo; **puerta de politica bloqueante** (sin aceptar no se ve la pagina) con modal «Ver politica» y boton «Aceptar la politica» — al aceptar suena la radio japonesa listen.moe desmuteada al 20% con fade-in y queda el boton flotante Radio JP para mutearla. Verificado en vivo en yuunokaori.github.io/kaori.
- **Release v0.3.0** en GitHub con `Kaori-0.3.0-android.apk` (140,6 MB, build 3001) y `Kaori-0.3.0-windows-setup.exe` (53 MB); APK instalado en ambos telefonos.

## 36. Instalador propio (bootstrapper sin bordes) + vinculo invitado al terminar la bienvenida (build 3002, 2026-12-29)

- **Bienvenida que vincula al invitado**: al terminar el wizard (primera instalacion o bienvenida por perfil) con una sesion activa, `_linkActiveGuestIfSignedIn` registra el perfil invitado por defecto como la cuenta de Google: carpeta `Cuenta(<uid>)`, nombre/foto de Google en el selector y listas fusionadas a la nube; ademas `_finishOnboarding` marca `welcomeSeen` en ese perfil (ya vio la bienvenida, no se repite). La rama de enlace ahora tambien pone nombre de Google si el perfil se llamaba "Invitado" y activa `useGooglePhoto`.
- **Instalador Windows rehecho como bootstrapper propio** (se descartan Inno y el intento NSIS: el marco de NSIS dejaba bordes blancos y su plugin tapa los controles con fondos bitmap). `tool/bootstrapper/KaoriBoot.cs` (.NET Framework 4.x, csc del sistema): ventana sin bordes con Region chaflanada, fondo navy con degradado y acentos de la app dibujados, icono, fade-in al abrir, controles con slide-in, botones chaflanados con degradado violeta→rosa, borde y estados hover/press, progreso suavizado y check animado en la pagina final. Payload incrustado como recurso (`KaoriPayload`, zip de la build de Windows), desinstalador pequeno incrustado (`KaoriBootSmall`, se escribe como `uninstall.exe` con su `files.list`), accesos directos, registro `Uninstall\Kaori` y modo silencioso `/S` + `--uninstall` (el auto-update in-app usa `/S` y relanza la app). La pagina de desinstalacion conserva los datos del usuario salvo casilla expresa. Verificado: captura GUI de instalar/desinstalar y ciclo silencioso instalar→desinstalar conservando `Kaori\Descargas`.
- `tool/build_release.ps1` actualizado al nuevo pipeline (APK + Windows + payload.zip + csc ×2); eliminados `kaori.iss`, `kaori.nsi` y sus assets.
- **Release v0.3.0 actualizada**: APK build 3002 y setup con el bootstrapper propio (75 MB).

## 37. Pulido de instalador + Windows: WebView, ficha ancha, Ajustes 2 paneles, fondos nuevos y anuncios solo-Windows (2026-12-30)

- **Instalador (bootstrapper)**: esquinas chaflanadas solo sup-der + inf-izq en ventana, botones y progreso (estilo consistente, sin triangulos negros en los recortes: botones con fondo transparente); arreglo de los botones de la pagina final que quedaban deshabilitados (`Enabled` nunca se restauraba tras instalar); texto de bienvenida honesto y corto (sin prometer descargas sin conexion); progreso chaflanado con brillo movil y porcentaje en el estado; animaciones de fade-in, slide-in de controles por pagina, hover/press en botones con borde luminoso y check animado en las paginas finales. Verificado con captura y ciclo silencioso.
- **Anuncios solo Windows**: `AdsterraBannerTile` y `AdsterraSocialSlide` colapsan en Android (`_adsAllowedHere`); en Windows usan UA Chrome para que los creativos carguen.
- **Trailers WebView Windows**: UA Chrome en el embed, y si la carga del embed falla (error de red o HTTP 4xx) cae solo a la extraccion nativa (mpv) en vez de quedarse en un error eterno. Android intacto.
- **Ficha ancha (>=900px) en 3 columnas**: portada | titulo + pildoras + sinopsis (columna ancha) | datos (tipo/estado/anio/temporada/episodios/puntuacion) + generos, en la misma fila. Movil sin cambios.
- **Filtro de episodios vistos**: boton ojo junto al buscador de numero de episodio que oculta los vistos (historial por cuenta), persistente entre visitas.
- **Ajustes en pantallas anchas**: dos paneles (>=900px): indice fijo a la izquierda (340px) y contenido de la seccion a la derecha sin empujar rutas; en movil el comportamiento es el mismo de siempre.
- **Fondos nuevos** (todas las plataformas): patrones Sakura (petalos), Estrellas y Burbujas ademas de Neon suave y Cuadricula SAO, combinables con los colores A/B existentes.
- Setup de la release v0.3.0 reemplazado por el bootstrapper pulido (75 MB); solo se compilo Windows en esta ronda.

## 39. TV/foco + volumen y tiempos en sala + colgar/dejar sala + Doramas documentado; 0.3.1 preparada SIN publicar (2026-12-30)

- **Foco D-pad/TV**: anillo de foco visible en todos los botones del tema (borde primario 2px al enfocar), `FocusableCard` con `autofocus`, perfiles del selector como tarjetas enfocables con autofocus en el primero, y autofocus en los CTA de la bienvenida. La prueba con control real en Android TV queda para cuando haya una TV a mano.
- **Volumen en el reproductor** (todas las plataformas excepto Android TV, heuristica por tamano de pantalla): boton + slider junto a pantalla completa, orden final **[Volumen] [Sincronizar] [Pantalla completa]** abajo a la derecha. El anfitron difunde su volumen a la sala (throttle 200ms) y los invitados lo aplican solo si viene del anfitrion actual.
- **Tiempos de los demas en sala**: el anfitrion ve, junto a su propio tiempo, el tiempo exacto (proyectado) de cada participante con el color de la barra de progreso.
- **Escape en Windows**: actua como Atras (sale del reproductor) en vez de salir solo de pantalla completa. **Enter en Windows** ya no pausa: solo activa el control enfocado (el lapiz abre el chat flotante sin pausar); Espacio es el unico que pausa/reanuda.
- **Tocar la camara de la otra persona**: abre menu con **Colgar videollamada** y **Dejar la sala**; cada opcion pregunta "¿Seguro...?" antes de ejecutarse. Colgar apaga microfono/camara, cierra la llamada y avisa a la sala (`call-hangup`); dejar la sala sale de ella por completo.
- **Doramas**: no implementado por decision del usuario; investigacion y plan en `docs/DORAMAS.md` (enlazado desde el README). Conclusion: Doramasia no trae URLs directas; hay resolucion de servidores (primeload con reto, streamtape con token JS, m1xdrop empaquetado) reutilizando la captura WebView existente.
- **Version 0.3.1 preparada pero NO publicada**: bump en `pubspec.yaml` (0.3.1+5), `AppConfig.appVersion`, `DisplayVersion` del instalador y nombres de archivo en `build_release.ps1`/web. El setup 0.3.1 local (81,5 MB) quedo verificado en silencioso; la release en GitHub se crea cuando el usuario verifique y de el OK. Solo se compilo Windows.

## 40. Tiempos de sala en tiempo real + publicacion 0.3.1 (2026-12-30)

- **Tiempos remotos en vivo**: el overlay ya no muestra la posicion congelada del ultimo heartbeat (cada ~5s); recibe los snapshots de la sala (`positionMs/playing/receivedAt`) y los extrapola a "ahora" en cada tick de su stream de posicion (como ya hacia con el marcador del otro en la barra), asi el anfitrion ve el segundo exacto de los demas moverse en tiempo real, junto a su propio tiempo y con el color de su barra.
- Publicacion de la **0.3.1** en GitHub (release con APK build 3003 + setup del bootstrapper propio), tras OK del usuario.

## 43. 0.3.3: Sakura forzado una sola vez + actualizador en segundo plano (2026-12-30)

- **Migracion forzada unica en la 0.3.3** (`bg_forced_033_done`): al actualizar, el fondo pasa a Sakura con animaciones activadas una sola vez; las actualizaciones futuras respetan lo que el usuario configure.
- **Actualizador en segundo plano**: la descarga corre con banner de progreso no modal (la app sigue usable, con boton Cancelar); al terminar abre directamente la pantalla de instalacion (GUI del setup), sin cerrar la app ni cadenas de PowerShell (la cadena anterior moria al cerrarse la app y el instalador nunca se ejecutaba). En Android abre el APK descargado con el instalador del sistema (respaldo: navegador).
- Release **0.3.3** publicada (APK build 3005 + setup del bootstrapper), para probar el actualizador desde la 0.3.2.

## 44. Bienvenida simple/TV + sonidos de foco + actualizador robusto e in-app (0.3.4, 2026-12-30)

- **Bienvenida**: el paso de sugerencias muestra solo 3 consejos; las paginas ya no se deslizan con las flechas del D-pad (`NeverScrollableScrollPhysics`, se avanza con los botones), el contenido usa el ancho en TV (>=1280px: 860px centrados) y el foco inicial solo se pide en TV.
- **Sonidos de foco**: blips breves al mover el foco (tono por seccion: intro/Ajustes/inicio/reproductor), con throttle de 80ms y wavs generados en `assets/sounds/`. Se desactivan desde Ajustes → Fondo → "Sonidos al navegar" (persistente, `ThemeController.focusSounds`).
- **Actualizador Windows**: descarga en segundo plano verificando integridad (bytes recibidos vs Content-Length), y al terminar lanza el instalador **directamente** (sin cadena de PowerShell, que moria al cerrar la app y nunca instalaba); si el lanzamiento falla queda un aviso persistente con accion "Instalar ahora". La app no se cierra durante la descarga.
- **Actualizador Android**: descarga dentro de la app con progreso (banner no modal + barra en Ajustes → Actualizaciones mientras dura) y abre el instalador del sistema desde la propia app via canal `com.kaori.yd/installer` + FileProvider (`file_paths.xml`), con respaldo al navegador.
- Release **0.3.4** publicada (APK build 3006 + setup del bootstrapper) para probar el actualizador desde la 0.3.3. La prueba del actualizador en vivo se hizo con una build temporal en 0.3.3 contra la release real.

## 45. Radio japonesa opcional + sonidos instantaneos + changelog solo en Ajustes (0.3.5, 2026-12-31)

- **Radio japonesa (listen.moe)** en Ajustes → Radio japonesa — misma radio que la web de Kaori (\`https://listen.moe/stream\`) — activable con interruptor. Datos en vivo del gateway publico \`wss://listen.moe/gateway_v2\` (op0 auth/heartbeat 35s, op9 ping, op1 TRACK_UPDATE): cancion, artistas, album y caratula (\`cdn.listen.moe/covers/\`), fuente/anime si aplica, oyentes, quien la pidio y ultimas canciones. La tarjeta en Ajustes muestra caratula (con respaldo al artista), progreso de la pista, volumen persistente y pausa/reanudar; al reproducir un episodio la radio se pausa sola (enganche en \`MpvKaoriPlayer.open\` y el reproductor offline). Reabrir la app con la radio activada repone los metadatos pero espera el play explicito. Servicio: \`lib/features/radio/data/radio_service.dart\`.
- **Sonidos de foco rehechos**: un reproductor compartido recargando el asset en cada movimiento sonaba tarde (al soltar la tecla) y se saltaba la mayoria al pasar rapido. Ahora hay un \`AudioPool\` low-latency por tono de seccion precalentado en \`FocusSound.attach()\`: suena al instante en cada item enfocado, sin throttle. El interruptor «Sonidos al navegar» sube al indice de Ajustes (ademas del de Personalizacion → Fondo) para poder apagarlos de un toque.
- **Registro de cambios fuera de los dialogos**: ni el aviso al iniciar ni el dialogo de «Buscar actualizaciones» muestran las notas; solo dicen que estan en Ajustes → Actualizaciones → «Ver registro de cambios» (fila nueva que abre las notas de la ultima release en un dialogo con scroll).
- Release **0.3.5** publicada (APK build 3007 + setup del bootstrapper).

## 46. Boton Radio JP en inicio + estilos de sonido elegibles (0.3.6, 2026-12-31)

- **Inicio**: el boton «Ver juntos» (que abria la misma pantalla de salas que «Salas publicas») ahora enciende/apaga la radio japonesa: etiqueta «Radio JP» / «Radio JP · sonando» / «Radio JP · pausada» segun el \`RadioService\`; «Salas publicas» sigue abriendo el lobby de salas.
- **Estilos de sonido de interfaz**: 4 timbres elegibles en Ajustes → Personalizacion → Fondo («Estilo de sonido»): Clasico (seno decay), Burbuja (barrido ascendente), 8-bit (onda recortada) y Ping (seno suave y largo), cada uno en los 4 tonos por seccion (wavs en \`assets/sounds/\`). Al elegir un estilo suena una muestra. Preferencia \`focus_sound_style\` en \`ThemeController\`; \`FocusSound\` mantiene pools por estilo×tono. La fila del indice «Sonidos al navegar» abre la seccion de Personalizacion al tocarla.
- Release **0.3.6** publicada (APK build 3008 + setup del bootstrapper).

## 47. Actualizador recreado (Windows + Android) y archivos repuestos en 0.3.5/0.3.6 (2026-12-31)

- **Windows (causa raiz)**: el bootstrapper mataba la app con `taskkill /IM kaori.exe /T` (arbol). Lanzado desde la propia app, el setup es hijo de kaori.exe: al pulsar Instalar se mataba a si mismo y no instalaba nada. Ahora `KillApp` va sin `/T` (solo kaori.exe) y hay log en `%TEMP%\kaori-install.log`. Verificado en GUI y silencioso como hijo de un proceso llamado kaori.exe (DoInstall OK). El setup temporal de la descarga (kaori-update.exe) se borra al salir.
- **Android (causa raiz doble)**: faltaba el permiso `REQUEST_INSTALL_PACKAGES` (el canal nativo fallaba y el respaldo abria navegador/WebView) y el aviso «Instalar» resolvia `ScaffoldMessenger.of(messenger.context)` (sin ancestro -> excepcion, logcat: Null check en start_update). Recreado: canal con canInstall + apertura de ajustes del sistema, instalacion solo via instalador del sistema con FileProvider, **sin ningun respaldo a navegador**, y logging KaoriInstaller.
- **Descarga persistente**: el archivo descargado y su version viven en SharedPreferences. Al reiniciar, Ajustes → Actualizaciones ofrece «Instalar actualizacion descargada» y el aviso al iniciar pregunta por **instalar** lo ya descargado (no redibuja). Al quedar instalada esa version, el arranque borra el archivo obsoleto.
- **Sonidos**: deduplicado por control (ancla) en FocusSound — en movil el mismo boton ya no suena dos veces al presionar/soltar; en TV el D-pad rapido sigue sonando por item.
- **Releases repuestas con el codigo corregido**: v0.3.5 recargada con build 3007 (para que pueda actualizar a 0.3.6) y v0.3.6 recargada con build 3010 (para que los que tienen la mala 3008 puedan actualizar). Probado en Redmi (cd6c4809): con la 0.3.6 fija instalada, descargar la 0.3.5 desde Versiones anteriores abre el instalador del sistema desde la app (logcat KaoriInstaller opened, sin navegador; el sistema rechazo el downgrade como es esperado) y la fila «Instalar actualizacion descargada» persiste tras cancelar y se limpia al reiniciar. En Windows, instalador GUI y silencioso como hijo de un kaori.exe falso: DoInstall OK.
- **Segunda causa Android (logcat)**: el APK se descargaba en `code_cache\kaori-update.apk` (backslash literaly en Linux + carpeta fuera del FileProvider: "Failed to find configured root"). Ahora se descarga en la cache de la app con separador `/`, hay guarda de un solo vuelo anti doble-descarga y `file_paths.xml` tambien cubre `../code_cache/` por si acaso; las descargas viejas con backslash se descartan al restaurar.
- **Sonidos (ajuste final)**: la deduplicacion por control es sin ventana de tiempo (la de 800 ms no bastaba si el toque llegaba tarde). Mismo control = un solo sonido en movil/Windows/TV.

## 48. Windows: la app se cierra al abrir el instalador; sonidos v3 con logs y estilo Olas (0.3.7, 2026-12-31)

- **Windows**: al terminar la descarga, la app abre el setup y **se cierra sola** enseguida (el instalador queda como dueno del equipo; sin sesion abierta detras). Si el lanzamiento falla, queda el aviso «Instalar» como antes.
- **Sonidos recreados (v3)**: un blip por control real — la deduplicacion usa el ancestro tocable **mas externo** (un boton dentro de una tarjeta respondia dos veces: un nodo por el boton y otro por la tarjeta), sin ventana de tiempo, mas guarda para contextos nulos. Cada decision se registra en logcat como \`KaoriSound BLIP/SKIP ...\` para diagnosticar en el dispositivo. El estilo 8-bit se reemplaza por **Olas** (oleaje suave: senoidal con glide descendente y envolvente en forma de ola, \`olas*.wav\`).
- Release **0.3.7** publicada (APK build 3011 + setup del bootstrapper).

## 49. Sonidos fuera en Android movil (defecto apagados en Windows), boton Radio JP nuevo y busqueda en YouTube (0.3.8, 2026-12-31)

- **Sonidos**: el sistema de blips se retira por completo en Android movil/tablet (`FocusSound.supported` = solo escritorio y TV grande; sin listener ni pools, y Ajustes oculta las filas de sonido ahi). En Windows y TV queda disponible pero **apagado por defecto** (`focus_sounds` default false; se activa en Ajustes). En TV los sonidos se conservan tal cual.
- **Boton Radio JP del inicio**: el nombre nunca cambia — muestra «Radio JP · N» con el conteo de oyentes en vivo (los metadatos del gateway ahora conectan siempre en segundo plano, con la radio apagada o encendida) y, al encenderla, aparecen unas barras de ecualizador animadas junto al texto (estaticas si un episodio la pausa). «Salas publicas» pasa de OutlinedButton (solo borde) a FilledButton relleno como el de la radio.
- **Pulsacion larga en Radio JP**: pregunta «¿Deseas buscar esta cancion en YouTube?» y, si aceptas, abre la busqueda: en Windows el navegador; en Android va fijada a **Morphe** si esta instalada, luego ReVanced, Vanced y por ultimo el YouTube oficial (canal `com.kaori.yd/youtube`), sin pasar por el selector del sistema; si ninguna esta instalada, el navegador.
- **Instalador Windows espera al cierre**: el bootstrapper ya no suelta error al instante si la app sigue abierta — pide el cierre con suavidad, muestra «Esperando a que se cierre Kaori...» en el estado, fuerza el cierre a los 4 s si no sale, espera hasta 30 s en total y reintenta archivos bloqueados brevemente antes de rendirse con un mensaje claro.
- Release **0.3.8** publicada (APK build 3012 + setup del bootstrapper). Sin prueba en dispositivo esta ronda (telefono desconectado por decision del usuario).

## 41. Icono del instalador + autofocus solo TV (2026-12-30)

- **Icono en la barra de tareas**: el bootstrapper compilaba sin icono incrustado y Windows mostraba el generico. Ahora ambos csc llevan `/win32icon:windows\runner\resources\app_icon.ico` y la ventana toma `Icon.ExtractAssociatedIcon` al abrir. Verificado en captura: el boton de la barra usa el icono de la app.
- **Autofocus limitado a Android TV**: el foco inicial (primer perfil, CTA de bienvenida) solo se pide en pantallas TV (>=1280px de ancho); en Windows el foco aparece con el hover del raton (las tarjetas ya lo hacen) sin arrancar enfocado.
- Enter en Windows ya no pausa (solo Espacio); el lapiz de los flotantes abre el chat sin pausar. Tocar la camara remota abre el menu Colgar/Dejar la sala, cada uno con su confirmacion ("¿Seguro que quieres colgar/salir?").

## 42. Fondos animados + publicacion 0.3.1 (2026-12-30)

- **Sakura animada**: petalos cayendo con viento (deriva + balanceo + giro) en varias tonalidades rosa. **Estrellas animadas**: parpadeo independiente por estrella con destello en cruz en las brillantes. Solo esos dos patrones se mueven; Neón/Cuadrícula/Burbujas siguen estáticos.
- **Opcion "Animaciones de fondo"** en Ajustes → Fondo decorativo (activa por defecto): al apagarla todo el fondo queda estático al instante (el ticker se detiene y se repinta en t=0).
- **Sakura es el fondo por defecto** de la 0.3.1 para instalaciones nuevas (sin preferencia guardada); la bienvenida ya no fuerza las animaciones a off.
- **Release v0.3.1 publicada** en GitHub con APK build 3003 y setup del bootstrapper propio (81,5 MB), tras OK del usuario.

## 38. Anuncios fuera en todas partes + trailer Windows por pagina hospedada + ficha sin columna duplicada (2026-12-30)

- **Anuncios desactivados por defecto en todas las plataformas** (decision del usuario): `SettingsRepository.adsFeatureEnabled = false` manda — `getAdBanner/getAdInterstitial` devuelven false y el notificador nace en false; la seccion Anuncios en Ajustes muestra "Proximamente" con el interruptor atenuado. Las rejillas ya no reservan huecos (compuerta `kaoriAdsEnabled` en Inicio/Catalogo). Se verifico en vivo: rejilla continua sin tile negro.
- **Trailer en Windows (Error 153)**: la causa es que WebView2 carga los embeds directos sin origen/referrer validos. Solucion aplicada solo en Windows: pagina hospedada propia `trailer.html` en el sitio (origen HTTPS real) que incrusta YouTube con la IFrame API y avisa `ready`/`error:` por handler JS; si el embed falla, cae a la extraccion nativa (mpv) con carrera entre grupos Innertube (timeout 12s, el primero que responde gana) y timeout de apertura de 18s. Android conserva su embed nocookie intacto. Verificado en vivo: el trailer de One Piece reproduce (autoplay muteado en la pagina).
- **Ficha ancha corregida**: se elimino la columna derecha de datos (duplicaba las pildoras del titulo sin estilo); queda portada + columna unica (titulo, pildoras, sinopsis a todo el ancho restante, generos debajo de la sinopsis). Sinopsis: los saltos de parrafo del scraper se colapsan (sin renglones vacios entre puntos).
- **Instalador**: esquinas chaflanadas solo sup-der + inf-izq en ventana, botones y progreso (estilo consistente en todo el instalador); esquinas de botones sin triangulos negros (fondo transparente + repintado del fondo de la ventana bajo el boton); botones de la pagina final habilitados (bug de `Enabled`); barra de progreso mas fina, chaflanada, con brillo movil y porcentaje, sin tapar el texto de estado (estado arriba de la barra); texto de bienvenida corto y honesto.
- **Ajustes anchos**: Mis listas / Historial / Amigos (accesos del encabezado) tambien abren en el panel derecho en >=900px, igual que el resto de secciones.
- Verificado en vivo en Windows: inicio sin huecos de anuncios, ficha ancha, trailer reproduciendo, Ajustes 2 paneles con Reproductor y Mis listas, filtro de vistos visible (ojo) junto al buscador, instalador GUI y ciclo silencioso instalar/desinstalar. Solo se compilo Windows.

