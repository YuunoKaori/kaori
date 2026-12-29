import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';

import '../../shared/domain/entities/anime.dart';
import '../../shared/domain/entities/anime_category.dart';
import '../../shared/domain/entities/anime_status.dart';
import '../../shared/domain/entities/episode.dart';
import '../../shared/domain/entities/genre.dart';
import '../../shared/domain/entities/video_source.dart';
import '../errors/app_error.dart';

/// How long a fetched anime detail stays reusable. Entering an anime from
/// the home carousel/catalog reuses the fetch the home screen already made
/// (hover/focus prefetch), so navigation feels instant within this window.
const Duration kDetailCacheTtl = Duration(minutes: 10);

/// Thin wrapper over [AnimeAV1Api] that converts DTOs into domain entities.
class ApiClient {
  final AnimeAV1Api _api;

  /// Cache of successfully extracted video URLs: extraction hits the embed
  /// host over the network (slow on mobile links), and re-entering the same
  /// episode or retrying would otherwise pay the same round-trip again.
  /// UPNShare URLs carry a `kx` expiry token (~6h), so a 2h TTL is safe.
  final Map<String, ({DateTime expires, String value})> _extractCache = {};

  /// In-flight / recently fetched details, deduplicated per slug: the detail
  /// page asks for the anime, its episodes and its related list at the same
  /// time, and without this they would issue three identical network
  /// requests. Successful results stay cached for [kDetailCacheTtl]; failed
  /// futures are evicted so "Reintentar" actually refetches.
  final Map<String, ({DateTime fetchedAt, Future<AnimeDetailResult?> future})>
  _detailCache = {};

  ApiClient._shared() : _api = AnimeAV1Api(), _ownsApi = false;

  ApiClient({AnimeAV1Api? api})
    : _api = api ?? AnimeAV1Api(),
      _ownsApi = api == null;

  /// The app-wide shared client. Every page used to build (and dispose) its
  /// own instance, throwing away the detail cache and the HTTP connection
  /// pool on every navigation — the main reason entering an anime felt
  /// slow. Pages now share this one; [dispose] is a no-op for it.
  static final ApiClient shared = ApiClient._shared();

  final bool _ownsApi;

  // ---------------------------------------------------------------------------
  // Homepage
  // ---------------------------------------------------------------------------

  Future<HomePageDto> getHomePage() => _wrapCall(() => _api.getHomePage());

  /// Whether [url] exists on the server (HEAD 200).
  Future<bool> urlExists(String url) => _api.urlExists(url);

  // ---------------------------------------------------------------------------
  // Anime Details
  // ---------------------------------------------------------------------------

  /// Fetches the detail page of [slug], sharing one network request between
  /// all the consumers that need it (details, episodes, related).
  Future<AnimeDetailResult?> _fetchDetails(String slug) {
    final cached = _detailCache[slug];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) < kDetailCacheTtl) {
      return cached.future;
    }
    final future = () async {
      try {
        return await _api.getAnimeDetails(slug);
      } catch (_) {
        _detailCache.remove(slug);
        rethrow;
      }
    }();
    _detailCache[slug] = (fetchedAt: DateTime.now(), future: future);
    return future;
  }

  /// Warms the detail cache for [slug] in the background (card hover/focus,
  /// carousel preview). Errors are swallowed: the real navigation will
  /// surface them through its own load if warming failed.
  void prefetchDetail(String slug) {
    if (slug.isEmpty) return;
    unawaited(_fetchDetails(slug).catchError((_) => null));
  }

  Future<Anime?> getAnimeDetails(String slug) async {
    final result = await _wrapCall(() => _fetchDetails(slug));
    if (result == null) return null;
    return _mapAnimeDto(result.anime);
  }

  /// Related anime shown on the detail page (timeline of sequels/prequels).
  Future<List<RelatedAnimeDto>> getRelatedAnime(String slug) async {
    final result = await _wrapCall(() => _fetchDetails(slug));
    return result?.related ?? const [];
  }

  Future<List<Episode>> getAnimeEpisodes(String slug) async {
    final result = await _wrapCall(() => _fetchDetails(slug));
    if (result == null) return [];
    return result.anime.episodes.map((e) {
      return Episode(
        id: e.id,
        number: e.number,
        screenshotUrl: result.anime.screenshotUrl(e.number),
      );
    }).toList();
  }

  // ---------------------------------------------------------------------------
  // Episodes & Video Sources
  // ---------------------------------------------------------------------------

  Future<EpisodePageResult> getEpisodeServers(String slug, int episodeNumber) {
    return _wrapCall(() => _api.getEpisodeServers(slug, episodeNumber));
  }

  Future<List<VideoSource>> getEpisodeSources(
    String slug,
    int episodeNumber,
  ) async {
    final result = await getEpisodeServers(slug, episodeNumber);
    return result.servers.map((s) {
      return VideoSource(
        name: s.name,
        languageType: s.languageType,
        playerUrl: s.playerUrl,
      );
    }).toList();
  }

  /// Extracts a direct playable video URL from an embed URL.
  /// Returns null if HTTP-based extraction fails (use webview fallback).
  /// Successful results are cached for 2h so re-opening an episode or a
  /// retry never pays the network round-trip again. Pass [forceRefresh]
  /// when the cached URL is suspected dead (e.g. expired mp4upload links).
  Future<String?> extractVideoUrl(
    String embedUrl,
    String serverName, {
    bool forceRefresh = false,
  }) async {
    final key = '$serverName|$embedUrl';
    final cached = _extractCache[key];
    if (!forceRefresh &&
        cached != null &&
        cached.expires.isAfter(DateTime.now())) {
      return cached.value;
    }
    final result = await _wrapCall(
      () => _api.extractVideoUrl(embedUrl, serverName),
    );
    if (result != null) {
      _extractCache[key] = (
        expires: DateTime.now().add(const Duration(hours: 2)),
        value: result,
      );
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Catalog
  // ---------------------------------------------------------------------------

  Future<CatalogPageDto> getCatalog({
    String? search,
    List<String>? genres,
    List<String>? categories,
    List<String>? statuses,
    String? letter,
    String? order,
    int? minYear,
    int? maxYear,
    int page = 1,
  }) {
    return _wrapCall(
      () => _api.getCatalog(
        search: search,
        genres: genres,
        categories: categories,
        statuses: statuses,
        letter: letter,
        order: order,
        minYear: minYear,
        maxYear: maxYear,
        page: page,
      ),
    );
  }

  Future<CatalogPageDto> searchAnime(String query) {
    return _wrapCall(() => _api.searchAnime(query));
  }

  // ---------------------------------------------------------------------------
  // Schedule
  // ---------------------------------------------------------------------------

  Future<ScheduleDto> getSchedule() async {
    try {
      final dto = await _wrapCall(() => _api.getSchedule());
      if (dto.days.isNotEmpty) await _writeScheduleCache(dto);
      return dto;
    } catch (_) {
      // Offline: serve the last schedule cached from when the app
      // was online (refreshed on every successful load/startup).
      final cached = await _readScheduleCache();
      if (cached != null) return cached;
      rethrow;
    }
  }

  Future<File> _scheduleCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/kaori_schedule_cache.json');
  }

  Future<void> _writeScheduleCache(ScheduleDto dto) async {
    try {
      final file = await _scheduleCacheFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'days': dto.days
              .map(
                (d) => {
                  'dayName': d.dayName,
                  'animes': d.animes
                      .map(
                        (a) => {
                          'title': a.title,
                          'slug': a.slug,
                          'coverUrl': a.coverUrl,
                          'time': a.time,
                          'status': a.status,
                          'episodeNumber': a.episodeNumber,
                        },
                      )
                      .toList(),
                },
              )
              .toList(),
        }),
        flush: true,
      );
    } catch (_) {}
  }

  Future<ScheduleDto?> _readScheduleCache() async {
    try {
      final file = await _scheduleCacheFile();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final days = (decoded['days'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (d) => ScheduleDayDto(
              dayName: d['dayName'] as String? ?? '',
              animes: (d['animes'] as List<dynamic>? ?? const [])
                  .whereType<Map>()
                  .map(
                    (a) => ScheduleAnimeDto(
                      title: a['title'] as String? ?? '',
                      slug: a['slug'] as String? ?? '',
                      coverUrl: a['coverUrl'] as String?,
                      time: a['time'] as String?,
                      status: a['status'] as String?,
                      episodeNumber: (a['episodeNumber'] as num?)?.toInt(),
                    ),
                  )
                  .toList(),
            ),
          )
          .toList();
      return ScheduleDto(days: days);
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Mappers
  // ---------------------------------------------------------------------------

  Anime _mapAnimeDto(AnimeDto dto) {
    return Anime(
      id: dto.id,
      title: dto.title,
      alternativeTitles: dto.aka ?? {},
      synopsis: dto.synopsis,
      coverUrl: dto.coverUrl,
      backdropUrl: dto.backdropUrl,
      thumbnailUrl: dto.thumbnailUrl,
      genres: dto.genres.map((g) {
        return Genre(id: g.id, name: g.name, slug: g.slug);
      }).toList(),
      status: AnimeStatus.fromInt(dto.status),
      category: dto.category != null
          ? AnimeCategory(
              id: dto.category!.id,
              name: dto.category!.name,
              slug: dto.category!.slug,
            )
          : null,
      year: dto.startDate?.substring(0, 4),
      season: dto.season,
      score: dto.score,
      votes: dto.votes,
      slug: dto.slug,
      episodesCount: dto.episodesCount,
      trailer: dto.trailer,
      mature: dto.mature,
    );
  }

  // ---------------------------------------------------------------------------
  // Error handling
  // ---------------------------------------------------------------------------

  Future<T> _wrapCall<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on AnimeAV1ClientException catch (e) {
      throw NetworkError(e.message, cause: e, statusCode: e.statusCode);
    } on TimeoutException catch (e) {
      throw NetworkError('La conexión ha expirado', cause: e);
    } catch (e) {
      throw UnexpectedError('Error inesperado: $e', cause: e);
    }
  }

  void dispose() {
    // The shared instance lives for the whole app session: disposing it from
    // a page would kill the HTTP pool and the caches for every other page.
    if (!_ownsApi) return;
    _detailCache.clear();
    _api.dispose();
  }
}
