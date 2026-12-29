import 'category_dto.dart';
import 'episode_dto.dart';
import 'genre_dto.dart';

/// Full anime data from the detail/episode page.
class AnimeDto {
  final int id;
  final int categoryId;
  final String title;
  final Map<String, String>? aka;
  final List<GenreDto> genres;
  final String? synopsis;
  final String? trailer;

  /// Aired season (Invierno, Primavera, Verano, Otoño). Not part of the
  /// JSON payload; filled in by [AnimeDetailParser].
  String? season;

  final int status;
  final int? runtime;
  final String? startDate;
  final String? nextDate;
  final String? endDate;
  final int? waitDays;
  final bool featured;
  final bool mature;
  final int episodesCount;
  final double? score;
  final int? votes;
  final String slug;
  final int? malId;
  final CategoryDto? category;
  final List<EpisodeDto> episodes;

  AnimeDto({
    required this.id,
    required this.categoryId,
    required this.title,
    this.aka,
    this.genres = const [],
    this.synopsis,
    this.trailer,
    this.season,
    this.status = 0,
    this.runtime,
    this.startDate,
    this.nextDate,
    this.endDate,
    this.waitDays,
    this.featured = false,
    this.mature = false,
    this.episodesCount = 0,
    this.score,
    this.votes,
    required this.slug,
    this.malId,
    this.category,
    this.episodes = const [],
  });

  /// CDN URL for the cover/poster image.
  String get coverUrl => 'https://cdn.animeav1.com/covers/$id.jpg';

  /// CDN URL for the backdrop/banner image.
  String get backdropUrl => 'https://cdn.animeav1.com/backdrops/$id.jpg';

  /// CDN URL for an episode screenshot.
  String screenshotUrl(int episodeNumber) =>
      'https://cdn.animeav1.com/screenshots/$id/$episodeNumber.jpg';

  /// CDN URL for the thumbnail.
  String get thumbnailUrl => 'https://cdn.animeav1.com/thumbnails/$id.jpg';

  /// Status as human-readable string.
  String get statusText {
    switch (status) {
      case 1:
        return 'Finalizado';
      case 2:
        return 'En emisión';
      case 3:
        return 'Próximamente';
      default:
        return 'Desconocido';
    }
  }

  factory AnimeDto.fromJson(Map<String, dynamic> json) {
    // Parse aka (alternative titles)
    Map<String, String>? aka;
    if (json['aka'] is Map) {
      aka = (json['aka'] as Map).map(
        (key, value) => MapEntry(key.toString(), value.toString()),
      );
    }

    // Parse genres
    final genresList = <GenreDto>[];
    if (json['genres'] is List) {
      for (final g in json['genres'] as List) {
        if (g is Map<String, dynamic>) {
          genresList.add(GenreDto.fromJson(g));
        }
      }
    }

    // Parse category
    CategoryDto? category;
    if (json['category'] is Map<String, dynamic>) {
      category = CategoryDto.fromJson(json['category'] as Map<String, dynamic>);
    }

    // Parse episodes
    final episodesList = <EpisodeDto>[];
    if (json['episodes'] is List) {
      for (final e in json['episodes'] as List) {
        if (e is Map<String, dynamic>) {
          episodesList.add(EpisodeDto.fromJson(e));
        }
      }
    }

    return AnimeDto(
      id: (json['id'] as num).toInt(),
      categoryId: (json['categoryId'] as num?)?.toInt() ?? 0,
      title: json['title'] as String,
      aka: aka,
      genres: genresList,
      synopsis: json['synopsis'] as String?,
      trailer: json['trailer'] as String?,
      season: json['season'] as String?,
      status: (json['status'] as num?)?.toInt() ?? 0,
      runtime: (json['runtime'] as num?)?.toInt(),
      startDate: json['startDate'] as String?,
      nextDate: json['nextDate'] as String?,
      endDate: json['endDate'] as String?,
      waitDays: (json['waitDays'] as num?)?.toInt(),
      featured: json['featured'] as bool? ?? false,
      mature: json['mature'] as bool? ?? false,
      episodesCount: (json['episodesCount'] as num?)?.toInt() ?? 0,
      score: (json['score'] as num?)?.toDouble(),
      votes: (json['votes'] as num?)?.toInt(),
      slug: json['slug'] as String,
      malId: (json['malId'] as num?)?.toInt(),
      category: category,
      episodes: episodesList,
    );
  }
}
