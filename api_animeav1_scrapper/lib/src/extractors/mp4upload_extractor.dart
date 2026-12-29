import '../client/animeav1_client.dart';

/// Extracts the direct .mp4 video URL from MP4Upload embed pages.
///
/// MP4Upload embeds use VideoJS with the source URL directly in the HTML:
/// `player.src({ type: "video/mp4", src: "https://...mp4upload.com/.../video.mp4" })`
class Mp4UploadExtractor {
  final AnimeAV1Client _client;

  Mp4UploadExtractor(this._client);

  /// Extracts the direct .mp4 URL from an MP4Upload embed page.
  Future<String?> extract(String embedUrl) async {
    try {
      // The embed lives on mp4upload.com and expects its own origin as
      // referer (same trick Ukiku's MP4UploadServer uses); an animeav1.com
      // referer can trigger bot checks.
      final uri = Uri.tryParse(embedUrl);
      final referer = uri != null && uri.host.isNotEmpty
          ? '${uri.scheme}://${uri.host}/'
          : 'https://www.mp4upload.com/';
      final html = await _client.fetchUrl(embedUrl, referer: referer);
      return _extractMp4Url(html);
    } catch (_) {
      return null;
    }
  }

  String? _extractMp4Url(String html) {
    // Primary pattern: player.src({ type: "video/mp4", src: "URL" })
    final srcPattern = RegExp(
      r'''src:\s*["'](https?://[^"'\s]+\.mp4[^"'\s]*)["']''',
    );
    final match = srcPattern.firstMatch(html);
    if (match != null) return match.group(1);

    // Fallback: any mp4upload.com URL ending in .mp4
    final fallback = RegExp(
      r'''["'](https?://[a-z0-9]+\.mp4upload\.com[^"'\s]+video\.mp4[^"'\s]*)["']''',
    );
    final fallbackMatch = fallback.firstMatch(html);
    if (fallbackMatch != null) return fallbackMatch.group(1);

    return null;
  }
}
