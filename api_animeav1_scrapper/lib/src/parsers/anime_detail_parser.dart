import 'dart:convert';

import '../models/anime_dto.dart';
import '../models/related_anime_dto.dart';
import 'sveltekit_data_extractor.dart';

/// Result of parsing an anime detail page.
class AnimeDetailResult {
  final AnimeDto anime;
  final List<RelatedAnimeDto> related;

  const AnimeDetailResult({
    required this.anime,
    this.related = const [],
  });
}

/// Parses the anime detail page to extract full anime information.
class AnimeDetailParser {
  /// Parses the anime detail page HTML.
  ///
  /// Primarily uses the SvelteKit embedded JSON data for reliable extraction.
  static AnimeDetailResult? parse(String htmlContent) {
    final animeDto = _parseFromSvelteKitData(htmlContent);
    if (animeDto == null) return null;

    // The aired season (Otoño, Invierno...) is rendered in the header meta;
    // the JSON carries it only sometimes, so read the HTML, falling back to
    // deriving it from the start date.
    animeDto.season = _extractSeason(htmlContent, animeDto.startDate);

    final related = _parseRelated(htmlContent);

    return AnimeDetailResult(
      anime: animeDto,
      related: related,
    );
  }

  /// Reads the aired season from the rendered meta pills, or derives it from
  /// the [startDate] when the pill is missing.
  static String? _extractSeason(String html, String? startDate) {
    final match = RegExp(r'Temporada\s+([A-Za-zÁÉÍÓÚáéíóúÑñ]+)')
        .firstMatch(html);
    if (match != null) return match.group(1);
    return _seasonFromDate(startDate);
  }

  static String? _seasonFromDate(String? startDate) {
    final date = DateTime.tryParse(startDate ?? '');
    if (date == null) return null;
    switch (date.month) {
      case 1:
      case 2:
      case 12:
        return 'Invierno';
      case 3:
      case 4:
      case 5:
        return 'Primavera';
      case 6:
      case 7:
      case 8:
        return 'Verano';
      default:
        return 'Otoño';
    }
  }

  /// Extracts anime data from the embedded SvelteKit JSON.
  static AnimeDto? _parseFromSvelteKitData(String html) {
    // The SvelteKit data on the detail page is at index 2 in the data array
    // and contains: {type:"data", data:{media:{...}}}
    // Try to find the media JSON directly in the script
    final scriptMatch = RegExp(
      r'data:\{media:(\{.+?\})\s*\}\s*,\s*uses:',
      dotAll: true,
    ).firstMatch(html);

    if (scriptMatch != null) {
      final mediaJsonRaw = scriptMatch.group(1);
      if (mediaJsonRaw != null) {
        try {
          // The SvelteKit data uses unquoted keys, we need to fix it
          final fixedJson = _fixSvelteKitJson(mediaJsonRaw);
          final map = jsonDecode(fixedJson) as Map<String, dynamic>;
          return AnimeDto.fromJson(map);
        } catch (_) {
          // Fall through to alternative parsing
        }
      }
    }

    // Alternative: use the data extractor
    final mediaData = SvelteKitDataExtractor.extractMediaData(html);
    if (mediaData != null) {
      try {
        return AnimeDto.fromJson(mediaData);
      } catch (_) {
        return null;
      }
    }

    return null;
  }

  /// Fixes SvelteKit's non-standard JSON (unquoted keys) into valid JSON.
  static String _fixSvelteKitJson(String raw) {
    // SvelteKit outputs JavaScript object notation, not JSON.
    // Keys are unquoted: {id:197,title:"One Piece",...}
    // We need to convert to: {"id":197,"title":"One Piece",...}

    // Quote unquoted keys
    final result = raw.replaceAllMapped(
      RegExp(r'(?<=\{|,)\s*(\w+)\s*:'),
      (match) => '"${match.group(1)}":',
    );

    // Handle null values
    return result
        .replaceAll(':null', ':null')
        .replaceAll(':true', ':true')
        .replaceAll(':false', ':false');
  }

  /// Parses related anime from HTML.
  static List<RelatedAnimeDto> _parseRelated(String html) {
    // Related anime are rendered as article elements in the "Relacionados"
    // section: each entry is preceded by a year badge sitting on a
    // horizontal timeline line.
    final related = <RelatedAnimeDto>[];

    final relatedPattern = RegExp(
      r'<article[^>]*bg-mute[^>]*>.*?'
      r'<img[^>]*src="([^"]*covers[^"]*)"[^>]*/>'
      r'.*?<h3[^>]*>([^<]+)</h3>'
      r'.*?<span[^>]*>([^<]*)</span>'
      r'.*?href="(/media/[^"]+)"',
      dotAll: true,
    );
    final yearPattern = RegExp(r'bg-edge/80[^>]*>\s*(\d{4})');

    for (final match in relatedPattern.allMatches(html)) {
      final coverUrl = match.group(1);
      final title = match.group(2)?.trim();
      final type = match.group(3)?.trim();
      final href = match.group(4);

      if (title != null && href != null) {
        // The year badge sits just before the article in the timeline.
        String? year;
        final before = match.start > 0
            ? html.substring(
                match.start > 700 ? match.start - 700 : 0,
                match.start,
              )
            : '';
        final yearMatch = yearPattern.firstMatch(before);
        if (yearMatch != null) year = yearMatch.group(1);

        related.add(RelatedAnimeDto(
          title: title,
          slug: href.replaceFirst('/media/', ''),
          type: type,
          year: year,
          coverUrl: coverUrl,
        ));
      }
    }

    return related;
  }
}
