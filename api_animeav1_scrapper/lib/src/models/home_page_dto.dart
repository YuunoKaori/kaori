import 'featured_anime_dto.dart';
import 'latest_episode_dto.dart';

/// Data from the homepage.
class HomePageDto {
  final List<FeaturedAnimeDto> featured;
  final List<LatestEpisodeDto> latestEpisodes;

  const HomePageDto({
    this.featured = const [],
    this.latestEpisodes = const [],
  });
}
