import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

/// HTTP client for fetching pages from animeav1.com.
class AnimeAV1Client {
  static const String baseUrl = 'https://animeav1.com';
  static const String cdnUrl = 'https://cdn.animeav1.com';

  final http.Client _httpClient;
  final Duration timeout;

  AnimeAV1Client({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
  }) : _httpClient = httpClient ?? http.Client();

  /// Fetches the HTML content of a page.
  ///
  /// Retries once when the failure looks transient (429/5xx or timeout):
  /// the site throttles bursts of concurrent requests and the retry makes
  /// one-shot scrapes (detail page loading, schedule) much more reliable.
  Future<String> fetchPage(String path) async {
    var lastError = '';
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final url = Uri.parse('$baseUrl$path');
        final response = await _httpClient
            .get(
              url,
              headers: {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
                    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
                'Accept':
                    'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
                'Accept-Language': 'es-ES,es;q=0.9',
              },
            )
            .timeout(timeout);

        if (response.statusCode != 200) {
          lastError = 'HTTP ${response.statusCode}';
          if (response.statusCode != 429 &&
              response.statusCode < 500 &&
              attempt == 0) {
            throw AnimeAV1ClientException(
              'Failed to fetch $path: $lastError',
              statusCode: response.statusCode,
            );
          }
        } else {
          // Handle encoding - the site uses utf-8
          return utf8.decode(response.bodyBytes);
        }
      } on TimeoutException {
        lastError = 'timeout';
        // Fall through to retry.
      }
      if (attempt == 0)
        await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    throw AnimeAV1ClientException('Failed to fetch $path: $lastError');
  }

  /// Fetches the content of an external URL (for video extraction).
  ///
  /// [referer] overrides the default animeav1.com referer. Video servers
  /// (mp4upload, uns.bio, zilla) behave differently depending on the
  /// referer they see: they expect requests coming from their own player
  /// page, so the extractors pass the exact embed host.
  Future<String> fetchUrl(String url, {String? referer}) async {
    final uri = Uri.parse(url);
    final response = await _httpClient
        .get(
          uri,
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
            'Referer': referer ?? baseUrl,
          },
        )
        .timeout(timeout);

    if (response.statusCode != 200) {
      throw AnimeAV1ClientException(
        'Failed to fetch $url: HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }

    return utf8.decode(response.bodyBytes);
  }

  /// Like [fetchUrl] but returns status + headers and does not throw on
  /// non-200. Needed by extractors whose payload travels in a response
  /// header (TurboEmbed's `x-tracking` on a 204, for example).
  Future<({int statusCode, Map<String, String> headers, String body})>
  fetchUrlWithHeaders(
    String url, {
    String? referer,
    Map<String, String>? extraHeaders,
  }) async {
    final uri = Uri.parse(url);
    final response = await _httpClient
        .get(
          uri,
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
            'Referer': referer ?? baseUrl,
            if (extraHeaders != null) ...extraHeaders,
          },
        )
        .timeout(timeout);

    final headers = <String, String>{
      for (final entry in response.headers.entries)
        entry.key.toLowerCase(): entry.value,
    };
    return (
      statusCode: response.statusCode,
      headers: headers,
      body: utf8.decode(response.bodyBytes, allowMalformed: true),
    );
  }

  /// True when [url] answers HEAD 200 (used to skip animes whose
  /// constructed backdrop URL doesn't exist on the CDN — 403).
  Future<bool> headUrl(String url) async {
    try {
      final response = await _httpClient
          .head(
            Uri.parse(url),
            headers: {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
            },
          )
          .timeout(timeout);
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _httpClient.close();
  }
}

class AnimeAV1ClientException implements Exception {
  final String message;
  final int? statusCode;

  const AnimeAV1ClientException(this.message, {this.statusCode});

  @override
  String toString() => 'AnimeAV1ClientException: $message';
}
