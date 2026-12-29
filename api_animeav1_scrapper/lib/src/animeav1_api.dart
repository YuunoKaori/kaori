import 'dart:isolate';

import 'client/animeav1_client.dart';
import 'extractors/hls_extractor.dart';
import 'extractors/mp4upload_extractor.dart';
import 'extractors/transfer_it_extractor.dart';
import 'extractors/upnshare_extractor.dart';
import 'models/catalog_page_dto.dart';
import 'models/home_page_dto.dart';
import 'models/schedule_dto.dart';
import 'parsers/anime_detail_parser.dart';
import 'parsers/catalog_parser.dart';
import 'parsers/episode_parser.dart';
import 'parsers/home_parser.dart';
import 'parsers/schedule_parser.dart';

/// Main API facade for interacting with animeav1.com.
class AnimeAV1Api {
  final AnimeAV1Client _client;
  late final HlsExtractor _hlsExtractor;
  late final Mp4UploadExtractor _mp4UploadExtractor;
  late final UpnShareExtractor _upnShareExtractor;
  late final TransferItExtractor _transferItExtractor;

  AnimeAV1Api({AnimeAV1Client? client}) : _client = client ?? AnimeAV1Client() {
    _hlsExtractor = HlsExtractor(_client);
    _mp4UploadExtractor = Mp4UploadExtractor(_client);
    _upnShareExtractor = UpnShareExtractor(_client);
    _transferItExtractor = TransferItExtractor(_client);
  }

  // ---------------------------------------------------------------------------
  // Homepage
  // ---------------------------------------------------------------------------

  // HTML/SvelteKit parsing is CPU-heavy and used to run on the UI
  // isolate (visible jank when opening home/detail/catalog). Parsers
  // are pure functions over strings, so they now run in a worker
  // isolate via Isolate.run everywhere below.

  Future<HomePageDto> getHomePage() async {
    final html = await _client.fetchPage('/');
    return Isolate.run(() => HomeParser.parse(html));
  }

  // ---------------------------------------------------------------------------
  // Anime Details
  // ---------------------------------------------------------------------------

  Future<AnimeDetailResult?> getAnimeDetails(String slug) async {
    final html = await _client.fetchPage('/media/$slug');
    return Isolate.run(() => AnimeDetailParser.parse(html));
  }

  // ---------------------------------------------------------------------------
  // Episodes & Video Sources
  // ---------------------------------------------------------------------------

  /// Fetches episode data with all server embed URLs from SvelteKit data.
  Future<EpisodePageResult> getEpisodeServers(
    String slug,
    int episodeNumber,
  ) async {
    final html = await _client.fetchPage('/media/$slug/$episodeNumber');
    return Isolate.run(() => EpisodeParser.parse(html, slug, episodeNumber));
  }

  /// Extracts a direct video URL from any supported server.
  ///
  /// Returns the direct playable URL (.mp4 or .m3u8), or null if extraction fails.
  Future<String?> extractVideoUrl(String embedUrl, String serverName) async {
    final name = serverName.toUpperCase();
    if (name == 'MP4UPLOAD') {
      return _mp4UploadExtractor.extract(embedUrl);
    }
    // 'HLS' is the site's old label for the Zilla server.
    if (name == 'HLS' || name == 'ZILLA') {
      return _hlsExtractor.extract(embedUrl);
    }
    if (name == 'UPNSHARE') {
      return _upnShareExtractor.extract(embedUrl);
    }
    if (name == 'TRANSFERIT') {
      return _transferItExtractor.extract(embedUrl);
    }
    return null;
  }

  /// Shortcut: extract MP4Upload URL directly.
  Future<String?> extractMp4UploadUrl(String embedUrl) =>
      _mp4UploadExtractor.extract(embedUrl);

  /// Shortcut: extract HLS URL directly.
  Future<String?> extractHlsUrl(String embedUrl) =>
      _hlsExtractor.extract(embedUrl);

  /// Shortcut: extract UPNShare URL directly.
  Future<String?> extractUpnShareUrl(String embedUrl) =>
      _upnShareExtractor.extract(embedUrl);

  /// Shortcut: extract TransferIt URL directly (HTTP fast path; the
  /// click-based WebView path lives in the app's player fallback).
  Future<String?> extractTransferItUrl(String embedUrl) =>
      _transferItExtractor.extract(embedUrl);

  // ---------------------------------------------------------------------------
  // Catalog / Directory
  // ---------------------------------------------------------------------------

  /// Queries the catalog.
  ///
  /// [genres], [categories] and [statuses] accept several values: the site
  /// treats them as unions when the parameter is repeated in the query
  /// string (e.g. `genre=terror&genre=ecchi`). Note the server only honors
  /// the FIRST value of `status`, so [statuses] with more than one entry
  /// only works when the caller merges the per-status results itself.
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
  }) async {
    final params = <String, List<String>>{};
    if (search != null && search.isNotEmpty) params['search'] = [search];
    if (genres != null && genres.isNotEmpty) params['genre'] = genres;
    if (categories != null && categories.isNotEmpty) {
      params['category'] = categories;
    }
    if (statuses != null && statuses.isNotEmpty) params['status'] = statuses;
    if (letter != null && letter.isNotEmpty) params['letter'] = [letter];
    if (order != null && order.isNotEmpty) params['order'] = [order];
    if (minYear != null) params['minYear'] = [minYear.toString()];
    if (maxYear != null) params['maxYear'] = [maxYear.toString()];
    if (page > 1) params['page'] = [page.toString()];

    final queryString = Uri(queryParameters: params).query;
    final path = queryString.isEmpty ? '/catalogo' : '/catalogo?$queryString';

    final html = await _client.fetchPage(path);
    return Isolate.run(() => CatalogParser.parse(html));
  }

  Future<CatalogPageDto> searchAnime(String query) => getCatalog(search: query);

  // ---------------------------------------------------------------------------
  // Schedule
  // ---------------------------------------------------------------------------

  Future<ScheduleDto> getSchedule() async {
    // The schedule grid is rendered client-side; the data ships as a
    // SvelteKit payload at /horario/__data.json. Prefer it, fall back to
    // parsing the (mostly empty) HTML page.
    try {
      final json = await _client.fetchPage('/horario/__data.json');
      final result = await Isolate.run(() => ScheduleParser.parse(json));
      if (result.days.isNotEmpty) return result;
    } catch (_) {
      // Fall through to the HTML page.
    }
    final html = await _client.fetchPage('/horario');
    return Isolate.run(() => ScheduleParser.parse(html));
  }

  /// Whether [url] exists on the server (HEAD 200).
  Future<bool> urlExists(String url) => _client.headUrl(url);

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  void dispose() {
    _client.dispose();
  }
}
