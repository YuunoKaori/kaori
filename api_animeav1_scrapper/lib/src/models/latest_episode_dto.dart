/// Latest episode card shown on the homepage grid.
class LatestEpisodeDto {
  final String animeTitle;
  final String animeSlug;
  final int episodeNumber;
  final String? thumbnailUrl;
  final String? timeAgo;
  final int? commentCount;

  const LatestEpisodeDto({
    required this.animeTitle,
    required this.animeSlug,
    required this.episodeNumber,
    this.thumbnailUrl,
    this.timeAgo,
    this.commentCount,
  });
}
