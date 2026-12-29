import 'anime_category.dart';
import 'anime_status.dart';
import 'genre.dart';

/// Core anime domain entity.
class Anime {
  final int id;
  final String title;
  final Map<String, String> alternativeTitles;
  final String? synopsis;
  final String coverUrl;
  final String backdropUrl;
  final String? thumbnailUrl;
  final List<Genre> genres;
  final AnimeStatus status;
  final AnimeCategory? category;
  final String? year;
  final String? season;
  final double? score;
  final int? votes;
  final String slug;
  final int episodesCount;
  final String? trailer;
  final bool mature;

  const Anime({
    required this.id,
    required this.title,
    this.alternativeTitles = const {},
    this.synopsis,
    required this.coverUrl,
    required this.backdropUrl,
    this.thumbnailUrl,
    this.genres = const [],
    this.status = AnimeStatus.unknown,
    this.category,
    this.year,
    this.season,
    this.score,
    this.votes,
    required this.slug,
    this.episodesCount = 0,
    this.trailer,
    this.mature = false,
  });
}
