/// Filter configuration for the catalog/directory page.
///
/// The website's `/catalogo` endpoint accepts these query params:
/// `search`, `genre`, `category`, `status`, `letter`, `minYear`,
/// `maxYear`, `order` and `page`. The option lists below mirror the
/// values the live server actually understands (probed against the
/// site; unknown values are silently ignored).
class CatalogFilterOption {
  final String label;
  final String value;

  const CatalogFilterOption(this.label, this.value);
}

/// Content categories sent via `category`.
const List<CatalogFilterOption> kCatalogCategories = [
  CatalogFilterOption('TV Anime', 'serie'),
  CatalogFilterOption('Película', 'pelicula'),
  CatalogFilterOption('OVA', 'ova'),
  CatalogFilterOption('Especial', 'especial'),
];

/// Genres sent via `genre` (slug values from the site's genres map).
const List<CatalogFilterOption> kCatalogGenres = [
  CatalogFilterOption('Acción', 'accion'),
  CatalogFilterOption('Aventura', 'aventura'),
  CatalogFilterOption('Ciencia Ficción', 'ciencia-ficcion'),
  CatalogFilterOption('Comedia', 'comedia'),
  CatalogFilterOption('Deportes', 'deportes'),
  CatalogFilterOption('Drama', 'drama'),
  CatalogFilterOption('Fantasía', 'fantasia'),
  CatalogFilterOption('Misterio', 'misterio'),
  CatalogFilterOption('Recuentos de la Vida', 'recuentos-de-la-vida'),
  CatalogFilterOption('Romance', 'romance'),
  CatalogFilterOption('Seinen', 'seinen'),
  CatalogFilterOption('Shoujo', 'shoujo'),
  CatalogFilterOption('Shounen', 'shounen'),
  CatalogFilterOption('Sobrenatural', 'sobrenatural'),
  CatalogFilterOption('Suspenso', 'suspenso'),
  CatalogFilterOption('Terror', 'terror'),
  CatalogFilterOption('Antropomórfico', 'antropomorfico'),
  CatalogFilterOption('Artes Marciales', 'artes-marciales'),
  CatalogFilterOption('Carreras', 'carreras'),
  CatalogFilterOption('Detectives', 'detectives'),
  CatalogFilterOption('Ecchi', 'ecchi'),
  CatalogFilterOption('Elenco Adulto', 'elenco-adulto'),
  CatalogFilterOption('Escolares', 'escolares'),
  CatalogFilterOption('Espacial', 'espacial'),
  CatalogFilterOption('Gore', 'gore'),
  CatalogFilterOption('Gourmet', 'gourmet'),
  CatalogFilterOption('Harem', 'harem'),
  CatalogFilterOption('Histórico', 'historico'),
  CatalogFilterOption('Idols (Hombre)', 'idols-hombre'),
  CatalogFilterOption('Idols (Mujer)', 'idols-mujer'),
  CatalogFilterOption('Infantil', 'infantil'),
  CatalogFilterOption('Isekai', 'isekai'),
  CatalogFilterOption('Josei', 'josei'),
  CatalogFilterOption('Juegos Estrategia', 'juegos-estrategia'),
  CatalogFilterOption('Mahou Shoujo', 'mahou-shoujo'),
  CatalogFilterOption('Mecha', 'mecha'),
  CatalogFilterOption('Militar', 'militar'),
  CatalogFilterOption('Mitología', 'mitologia'),
  CatalogFilterOption('Música', 'musica'),
  CatalogFilterOption('Parodia', 'parodia'),
  CatalogFilterOption('Psicológico', 'psicologico'),
  CatalogFilterOption('Samurai', 'samurai'),
  CatalogFilterOption('Shoujo Ai', 'shoujo-ai'),
  CatalogFilterOption('Shounen Ai', 'shounen-ai'),
  CatalogFilterOption('Superpoderes', 'superpoderes'),
  CatalogFilterOption('Vampiros', 'vampiros'),
];

/// Anime status sent via `status`.
const List<CatalogFilterOption> kCatalogStatuses = [
  CatalogFilterOption('En emisión', 'emision'),
  CatalogFilterOption('Finalizado', 'finalizado'),
  CatalogFilterOption('Próximamente', 'proximamente'),
];

/// Sort orders sent via `order`.
const List<CatalogFilterOption> kCatalogOrders = [
  CatalogFilterOption('Predeterminado', 'default'),
  CatalogFilterOption('Más recientes', 'recent'),
  CatalogFilterOption('Título A-Z', 'az'),
  CatalogFilterOption('Año de estreno', 'year'),
  CatalogFilterOption('Mejor valorados', 'score'),
  CatalogFilterOption('Más votados', 'votes'),
];

/// First letter of the title, sent via `letter`. `#` (values starting
/// with a digit) maps to the value `0`, which the site understands.
const List<CatalogFilterOption> kCatalogLetters = [
  CatalogFilterOption('#', '0'),
  CatalogFilterOption('A', 'A'),
  CatalogFilterOption('B', 'B'),
  CatalogFilterOption('C', 'C'),
  CatalogFilterOption('D', 'D'),
  CatalogFilterOption('E', 'E'),
  CatalogFilterOption('F', 'F'),
  CatalogFilterOption('G', 'G'),
  CatalogFilterOption('H', 'H'),
  CatalogFilterOption('I', 'I'),
  CatalogFilterOption('J', 'J'),
  CatalogFilterOption('K', 'K'),
  CatalogFilterOption('L', 'L'),
  CatalogFilterOption('M', 'M'),
  CatalogFilterOption('N', 'N'),
  CatalogFilterOption('O', 'O'),
  CatalogFilterOption('P', 'P'),
  CatalogFilterOption('Q', 'Q'),
  CatalogFilterOption('R', 'R'),
  CatalogFilterOption('S', 'S'),
  CatalogFilterOption('T', 'T'),
  CatalogFilterOption('U', 'U'),
  CatalogFilterOption('V', 'V'),
  CatalogFilterOption('W', 'W'),
  CatalogFilterOption('X', 'X'),
  CatalogFilterOption('Y', 'Y'),
  CatalogFilterOption('Z', 'Z'),
];

/// Oldest year the catalog can be filtered by.
const int kCatalogMinYear = 1990;