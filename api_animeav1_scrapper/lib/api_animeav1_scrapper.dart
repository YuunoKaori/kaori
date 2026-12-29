/// API scrapper for animeav1.com.
///
/// Provides a clean API to fetch anime data, episodes, video sources,
/// catalog listings, and schedule information from animeav1.com.
library;

// Main API
export 'src/animeav1_api.dart';

// Client
export 'src/client/animeav1_client.dart' show AnimeAV1ClientException;

// DTOs
export 'src/models/anime_dto.dart';
export 'src/models/episode_dto.dart';
export 'src/models/genre_dto.dart';
export 'src/models/category_dto.dart';
export 'src/models/video_server_dto.dart';
export 'src/models/home_page_dto.dart';
export 'src/models/catalog_page_dto.dart';
export 'src/models/catalog_filters.dart';
export 'src/models/schedule_dto.dart';
export 'src/models/featured_anime_dto.dart';
export 'src/models/latest_episode_dto.dart';
export 'src/models/related_anime_dto.dart';

// Parser results
export 'src/parsers/anime_detail_parser.dart' show AnimeDetailResult;
export 'src/parsers/episode_parser.dart' show EpisodePageResult;

