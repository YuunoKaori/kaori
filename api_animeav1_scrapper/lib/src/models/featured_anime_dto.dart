/// Featured anime shown in the homepage carousel.
class FeaturedAnimeDto {
  final String title;
  final String slug;
  final String? type;
  final String? year;
  final String? status;
  final String? synopsis;
  final List<String> genres;
  final String? backdropUrl;

  const FeaturedAnimeDto({
    required this.title,
    required this.slug,
    this.type,
    this.year,
    this.status,
    this.synopsis,
    this.genres = const [],
    this.backdropUrl,
  });
}
