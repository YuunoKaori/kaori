# Doramas en Kaori — plan e investigación (pendiente, no implementado)

Estado: **decidido no implementar por ahora** (2026-12-30). Este documento
guarda la evidencia para hacerlo cuando se quiera retomar.

## Lo que pide la sección (cuando se haga)

- Toggle **Animes / Doramas** justo encima del carrusel del Inicio.
- Inicio en modo Doramas: carrusel con banner de doramas en emisión y
  últimos episodios, igual que el modo anime.
- Catálogo/Explorar con filtros **Doramas / Películas / Variedades**
  además de los filtros existentes; por defecto muestra Doramas.
- Ficha de dorama igual que la de anime (portada, banner, calificación,
  año, episodios, géneros, estado, sinopsis) **más las etiquetas**
  que combinan con los géneros.
- Idioma dentro del reproductor, como en anime (selector ⇄ por idioma).

## Hallazgos (verificados con sonda en vivo)

- Fuente: **doramasia.com** (Next.js). Catálogo/ficha/episodios salen de
  su API GraphQL pública `https://user-api.seriesapi.co/graphql`:
  `paginationDorama`, `paginationMovie`, `detailDorama`, `detailMovie`,
  `paginationEpisode`, `searchFullDoramas/searchFullMovies`. Campos:
  `slug, name, name_es, poster_path, backdrop_path, overview,
  genres{name}, labels{slug}, isTVShow, first_air_date/release_date,
  number_of_episodes, number_of_episodes_online, seasons{...}`.
  Imágenes TMDB (`image.tmdb.org/t/p/w342|w500|w780|w1280`).
- La home trae `initialDoramas`, `initialSeasons`, `initialEpisodes`,
  `initialUpcoming` en el flight de Next.js (mismo patrón de parseo que
  ya usamos para animeav1).
- **Los videos NO vienen con URL original directa.** Cada episodio trae
  enlaces cortos `embedshortener.co/e/<JWT>`; el payload JWT decodifica
  (doble base64) a la URL del servidor real. Servidores vistos en vivo:
  `primeload.co`, `streamtape.com`, `m1xdrop.bz` (y en la lista del
  plugin de referencia: `voe.sx`, `callistanise.com`, `ghbrisk.com`).
  Cada enlace trae código de idioma (`lang`: 38/13109 = español según el
  plugin de referencia; otros = subtitulado).
- Películas: los enlaces se piden con una *server action* de Next.js
  (`getMovieLinks`, POST con header `Next-Action`; el id rota entre
  versiones y hay que rescatarlo de los chunks si caduca).
- Resolución por servidor:
  - **primeload.co**: la página `/embed` es una cáscara; el `/player`
    trae un reto anti-bot (canvas) y pide el stream por JS. Solo viable
    capturando requests con un WebView real (como ya hace el extractor
    de anime) o siguiendo su API con el reto resuelto.
  - **streamtape.com**: la URL sale armada por JS en la propia página
    (`get_video?id=...` con token que rota por IP). Por HTTP hay que
    replicar ese armado; capturando con WebView sale sola.
  - **m1xdrop.bz**: JS empaquetado (Dean Edwards); requiere unpacker o
    captura WebView.
  - VOE/ghbrisk/callistanise: mismo enfoque (captura WebView / patrones
    conocidos). Hosts con captcha/Cloudflare quedan fuera.
- Existe una app nativa de terceros (DoramaTV) que reproduce estos
  streams directo en ExoPlayer/Media3, y un plugin JS de referencia
  (Apache-2.0) que usa captura de navegador oculto para los servidores
  no-HTTP. Es decir: **sí se puede**, pero hay que construir/resolver
  extractores por servidor y mantenerlos cuando rotan.

## Conclusión

No es "traer la URL ya extraída": hay trabajo de extracción real
(reutilizando la infraestructura WebView que Kaori ya tiene para anime
se reduce a añadir los hosts de Doramasia). Queda planificado; se
implementa cuando valga la pena ese mantenimiento.
