import '../models/video_server_dto.dart';

/// Result of parsing an episode page.
class EpisodePageResult {
  final String animeSlug;
  final int episodeNumber;
  final List<VideoServerDto> servers;
  final int? previousEpisode;
  final int? nextEpisode;

  const EpisodePageResult({
    required this.animeSlug,
    required this.episodeNumber,
    this.servers = const [],
    this.previousEpisode,
    this.nextEpisode,
  });
}

/// Parses episode page to extract video server embed URLs.
///
/// Directly extracts `embeds:{SUB:[...],DUB:[...]}` from the raw
/// SvelteKit script using bracket matching, avoiding complex JSON parsing.
class EpisodeParser {
  static EpisodePageResult parse(String html, String slug, int number) {
    final servers = <VideoServerDto>[];

    // Extract embeds directly from the script tag using targeted extraction
    _extractEmbeds(html, servers);

    // Extract prev/next from the episode list in the script data
    final prev = _findAdjacentEpisode(html, number, -1);
    final next = _findAdjacentEpisode(html, number, 1);

    // Fallback: if no embeds found, try iframe
    if (servers.isEmpty) {
      final iframeMatch = RegExp(
        r'<iframe[^>]+src="([^"]*player[^"]*)"',
        caseSensitive: false,
      ).firstMatch(html);
      if (iframeMatch != null) {
        servers.add(
          VideoServerDto(
            name: 'Zilla',
            languageType: 'SUB',
            playerUrl: iframeMatch.group(1)!,
          ),
        );
      }
    }

    return EpisodePageResult(
      animeSlug: slug,
      episodeNumber: number,
      servers: servers,
      previousEpisode: prev,
      nextEpisode: next,
    );
  }

  /// Extracts embeds from the raw HTML script content.
  ///
  /// Looks for pattern: `embeds:{SUB:[{server:"HLS",url:"..."},...],...}`
  /// and parses each server entry using regex.
  static void _extractEmbeds(String html, List<VideoServerDto> servers) {
    // Streamable embeds PLUS the downloads section: TransferIt (and
    // other file hosts) live under `downloads:` on the episode page,
    // which the old embeds-only parse missed entirely (Ukiku parses
    // both sections the same way).
    _extractSection(html, 'embeds:', servers);
    _extractSection(html, 'downloads:', servers, skipExistingNames: true);
  }

  static void _extractSection(
    String html,
    String key,
    List<VideoServerDto> servers, {
    bool skipExistingNames = false,
  }) {
    final sectionStart = html.indexOf(key);
    if (sectionStart == -1) return;

    // Find the opening brace after the section key
    final braceStart = html.indexOf('{', sectionStart);
    if (braceStart == -1) return;

    // Bracket-match to find the full section object
    final embedsJson = _extractBalancedBraces(html, braceStart);
    if (embedsJson == null) return;

    // Parse SUB and DUB arrays from the embeds object
    for (final langType in ['SUB', 'DUB']) {
      // Find the array for this language type
      // Pattern: SUB:[{server:"HLS",url:"..."}, ...]
      final arrayStart = embedsJson.indexOf('$langType:');
      if (arrayStart == -1) continue;

      final bracketStart = embedsJson.indexOf('[', arrayStart);
      if (bracketStart == -1) continue;

      final arrayContent = _extractBalancedBrackets(embedsJson, bracketStart);
      if (arrayContent == null) continue;

      // Extract each {server:"Name",url:"URL"} entry
      final entryPattern = RegExp(r'server:"([^"]+)"[^}]*url:"([^"]+)"');
      for (final match in entryPattern.allMatches(arrayContent)) {
        var name = match.group(1) ?? '';
        // The site labels the Zilla server "HLS"; show its real name.
        if (name.toUpperCase() == 'HLS') name = 'Zilla';
        final url = match.group(2) ?? '';
        String norm(String n) =>
            n.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
        final duplicate = servers.any(
          (s) =>
              s.languageType == langType &&
              (s.playerUrl == url ||
                  // downloads repeats embed hosts (e.g. MP4Upload with
                  // its file page URL): keep only NEW server names from
                  // downloads (TransferIt, Mega...) so the picker shows
                  // each server once per language.
                  (skipExistingNames && norm(s.name) == norm(name))),
        );
        if (name.isNotEmpty && url.isNotEmpty && !duplicate) {
          servers.add(
            VideoServerDto(name: name, languageType: langType, playerUrl: url),
          );
        }
      }
    }
  }

  /// Extracts a balanced {} block starting at [start].
  static String? _extractBalancedBraces(String text, int start) {
    if (start >= text.length || text[start] != '{') return null;
    int depth = 0;
    for (int i = start; i < text.length; i++) {
      if (text[i] == '{') depth++;
      if (text[i] == '}') depth--;
      if (depth == 0) return text.substring(start, i + 1);
    }
    return null;
  }

  /// Extracts a balanced [] block starting at [start].
  static String? _extractBalancedBrackets(String text, int start) {
    if (start >= text.length || text[start] != '[') return null;
    int depth = 0;
    for (int i = start; i < text.length; i++) {
      if (text[i] == '[') depth++;
      if (text[i] == ']') depth--;
      if (depth == 0) return text.substring(start, i + 1);
    }
    return null;
  }

  /// Finds adjacent episode number from the episodes list in script data.
  static int? _findAdjacentEpisode(String html, int current, int direction) {
    // Pattern: episodes:[{id:123,number:1},{id:456,number:2},...]
    final numberPattern = RegExp(r'number:(\d+)');
    final episodesStart = html.indexOf('episodes:[');
    if (episodesStart == -1) return null;

    final arrayContent = _extractBalancedBrackets(
      html,
      html.indexOf('[', episodesStart),
    );
    if (arrayContent == null) return null;

    final numbers =
        numberPattern
            .allMatches(arrayContent)
            .map((m) => int.tryParse(m.group(1) ?? ''))
            .whereType<int>()
            .toSet()
            .toList()
          ..sort();

    final idx = numbers.indexOf(current);
    if (idx == -1) return null;

    final targetIdx = idx + direction;
    if (targetIdx >= 0 && targetIdx < numbers.length) {
      return numbers[targetIdx];
    }
    return null;
  }
}
