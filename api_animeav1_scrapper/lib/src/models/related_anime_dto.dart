/// Related anime shown on the anime detail page.
class RelatedAnimeDto {
  final String title;
  final String slug;
  final String? type;
  final String? year;
  final String? coverUrl;

  const RelatedAnimeDto({
    required this.title,
    required this.slug,
    this.type,
    this.year,
    this.coverUrl,
  });
}
