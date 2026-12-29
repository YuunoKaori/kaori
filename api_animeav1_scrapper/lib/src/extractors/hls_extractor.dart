import 'dart:convert';

import '../client/animeav1_client.dart';

/// Extracts the actual HLS (.m3u8) video URL from the zilla-networks
/// player used by the HLS embeds.
///
/// The episode page embeds a player via iframe pointing to
/// `player.zilla-networks.com/play/{32-char-hash}`. The player bundle
/// builds the stream URL deterministically:
/// `https://player.zilla-networks.com/m3u8/{hash}` — no extra request,
/// token or JS execution is required.
class HlsExtractor {
  final AnimeAV1Client _client;

  static const String _playerHost = 'https://player.zilla-networks.com';

  HlsExtractor(this._client);

  /// Extracts the HLS stream URL from a player iframe URL.
  ///
  /// Returns the .m3u8 URL if found, null otherwise. The direct hash-based
  /// URL is returned immediately WITHOUT a network probe: the caller routes
  /// it through a validating proxy that falls back to a page scrape if it
  /// turns out not to be a playlist, so no round-trip is wasted here.
  Future<String?> extract(String playerUrl) async {
    try {
      // Strategy 0: zilla (and similar players) serve the playlist at the
      // same path with /play/ rewritten to /m3u8/ — same trick Ukiku's
      // ZillaServer uses. Zero extra requests; the caller's proxy validates
      // the body starts with #EXTM3U and falls back to a page scrape if not.
      if (playerUrl.contains('/play/')) {
        return playerUrl.replaceFirst('/play/', '/m3u8/');
      }

      // Strategy 1: build directly from the 32-char hash in the URL path.
      final hash = _extractHashFromUrl(playerUrl);
      if (hash != null) {
        return '$_playerHost/m3u8/$hash';
      }

      // Strategy 2: fetch the player page and search for the m3u8 URL.
      final html = await _client.fetchUrl(
        playerUrl,
        referer: '$_playerHost/',
      );
      return _extractHlsUrl(html);
    } catch (_) {
      return null;
    }
  }

  /// Pulls a 32-char hex id (e.g. `e3b7a9976f1c3b3054df3ef078acf5ad`)
  /// from the last path segment of the embed URL.
  String? _extractHashFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return null;
    final last = segments.last;
    if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(last)) return last;
    return null;
  }

  /// Searches the player page HTML for HLS stream URLs.
  String? _extractHlsUrl(String html) {
    // Strategy 1: Look for direct .m3u8 URLs
    final m3u8Pattern = RegExp(
      r'''["'](https?://[^"'\s]+\.m3u8[^"'\s]*)["']''',
    );
    final m3u8Match = m3u8Pattern.firstMatch(html);
    if (m3u8Match != null) {
      return m3u8Match.group(1);
    }

    // Strategy 2: Look for the player file config pattern used by zilla
    // (and similar JWPlayer setups): file: "https://.../m3u8/{hash}"
    final jwFilePattern = RegExp(
      r'''file\s*:\s*["'](https?://[^"'\s]+(?:m3u8|play|video)[^"'\s]*)["']''',
    );
    final jwFileMatch = jwFilePattern.firstMatch(html);
    if (jwFileMatch != null) {
      final url = jwFileMatch.group(1);
      if (url != null && _isVideoUrl(url)) return url;
    }

    // Strategy 3: Look for source/file declarations common in video players
    final sourcePatterns = [
      RegExp(r'''file\s*:\s*["'](https?://[^"'\s]+)["']'''),
      RegExp(r'''source\s*:\s*["'](https?://[^"'\s]+)["']'''),
      RegExp(r'''src\s*:\s*["'](https?://[^"'\s]+)["']'''),
      RegExp(r'''video_url\s*:\s*["'](https?://[^"'\s]+)["']'''),
      RegExp(r'''videoUrl\s*[:=]\s*["'](https?://[^"'\s]+)["']'''),
    ];

    for (final pattern in sourcePatterns) {
      final match = pattern.firstMatch(html);
      if (match != null) {
        final url = match.group(1);
        if (url != null && _isVideoUrl(url)) {
          return url;
        }
      }
    }

    // Strategy 4: Look for URLs in a sources array
    final sourcesArrayPattern = RegExp(
      r'sources\s*:\s*\[([^\]]+)\]',
      dotAll: true,
    );
    final sourcesMatch = sourcesArrayPattern.firstMatch(html);
    if (sourcesMatch != null) {
      final sourcesContent = sourcesMatch.group(1) ?? '';
      final urlInSources = RegExp(
        r'''["'](https?://[^"'\s]+\.m3u8[^"'\s]*)["']''',
      ).firstMatch(sourcesContent);
      if (urlInSources != null) {
        return urlInSources.group(1);
      }

      // Also check for non-m3u8 video URLs in sources
      final anyVideoUrl = RegExp(r'''["'](https?://[^"'\s]+)["']''');
      for (final match in anyVideoUrl.allMatches(sourcesContent)) {
        final url = match.group(1);
        if (url != null && _isVideoUrl(url)) {
          return url;
        }
      }
    }

    // Strategy 5: Look for atob/base64 encoded URLs
    final atobPattern = RegExp(r'''atob\s*\(\s*["']([A-Za-z0-9+/=]+)["']\s*\)''');
    final atobMatch = atobPattern.firstMatch(html);
    if (atobMatch != null) {
      try {
        final bytes = base64Decode(atobMatch.group(1)!);
        final decoded = utf8.decode(bytes, allowMalformed: true);
        if (_isVideoUrl(decoded)) {
          return decoded;
        }
      } catch (_) {
        // Ignore decode errors
      }
    }

    return null;
  }

  /// Checks if a URL looks like a video stream URL.
  bool _isVideoUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('.m3u8') ||
        lower.contains('.mp4') ||
        lower.contains('/m3u8/') ||
        lower.contains('/hls/') ||
        lower.contains('/stream') ||
        lower.contains('/video') ||
        lower.contains('manifest');
  }
}
