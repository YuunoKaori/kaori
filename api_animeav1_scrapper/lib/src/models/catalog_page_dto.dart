/// Anime item in the catalog listing (lighter than full AnimeDto).
class CatalogAnimeDto {
  final String title;
  final String slug;
  final String? type;

  /// Airing status text when the listing exposes one ("En emisión",
  /// "Finalizado", "Próximamente"); null when the page doesn't show it.
  final String? status;
  final String? coverUrl;
  final String? synopsis;

  const CatalogAnimeDto({
    required this.title,
    required this.slug,
    this.type,
    this.status,
    this.coverUrl,
    this.synopsis,
  });
}

/// Full catalog page response.
class CatalogPageDto {
  final List<CatalogAnimeDto> animes;
  final int totalResults;
  final int currentPage;
  final bool hasNextPage;

  const CatalogPageDto({
    this.animes = const [],
    this.totalResults = 0,
    this.currentPage = 1,
    this.hasNextPage = false,
  });
}
