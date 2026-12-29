import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Local HTTP proxy that re-hosts an HLS stream over loopback.
///
/// libmpv must fetch the master playlist, the media playlist, the init
/// segment and then each segment sequentially, every fetch a full network
/// round-trip (on slow mobile links that is ~1-7s each -> ~10s of black
/// screen). This proxy does all upstream fetching through a single
/// keep-alive Dart [HttpClient] (BoringSSL), rewrites the playlists to
/// loopback URLs and pre-fetches the first segments in parallel while mpv
/// is still starting, so mpv only ever talks to 127.0.0.1 and the first
/// frame arrives in a couple of seconds.
class HlsProxy {
  HlsProxy({
    required this.playlistUrl,
    this.embedUrl,
    this.extraHeaders = const {},
    this.prefetchSegments = 10,
    this.maxCachedSegments = 48,
  });

  final String playlistUrl;

  /// The original embed/player page URL, used as a fallback to scrape the
  /// m3u8 when the direct playlist URL turns out not to be a playlist.
  final String? embedUrl;

  final Map<String, String> extraHeaders;

  /// How many media segments to pre-fetch ahead of playback.
  final int prefetchSegments;

  /// Segment cache size cap (in segment count).
  final int maxCachedSegments;

  HttpServer? _server;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30);
  final Map<String, Uint8List> _cache = <String, Uint8List>{};
  final List<String> _cacheOrder = [];
  final List<String> _segmentUrls = [];
  final List<String> _variantUrls = [];
  final Map<String, String> _playlistCache = {};
  final Map<String, Future<Uint8List>> _inflightFetches = {};
  String _playlistText = '';
  bool _ready = false;
  String? _readyError;
  final Completer<void> _readySignal = Completer<void>();
  final Completer<void> _prefetchDone = Completer<void>();
  var _inflight = 0;

  /// Completes once the initial segment prefetch batch has finished
  /// (or timed out implicitly by the caller). Lets the player wait until
  /// the first frames are available locally before handing the URL to mpv,
  /// which prevents mpv dropping opening frames while it waits on the
  /// network (the "starts at second 13/24" bug).
  Future<void> waitUntilPrefetched({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_prefetchDone.isCompleted) return;
    await _prefetchDone.future.timeout(timeout);
  }

  int get port => _server?.port ?? 0;

  String get localUrl => 'http://127.0.0.1:$port/master.m3u8';

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (_) {});
    await _loadPlaylist();
    // Resolve the FIRST variant media playlist (and start pulling its
    // segments) BEFORE signaling ready: the first /pl request mpv makes
    // is then served from the local cache instead of being a slow
    // sequential upstream fetch.
    if (_variantUrls.isNotEmpty) {
      try {
        await _fetchPlaylist(_variantUrls.first);
      } catch (_) {}
    }
    _ready = true;
    _readySignal.complete();
    unawaited(_prefetch());
  }

  Future<void> waitUntilReady({
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (_ready) return;
    await _readySignal.future.timeout(timeout);
    if (_readyError != null) throw StateError(_readyError!);
  }

  Future<void> _loadPlaylist() async {
    try {
      var text = await _fetchText(playlistUrl);
      if (!text.trimLeft().startsWith('#EXTM3U')) {
        text = await _scrapePlaylist();
      }
      _playlistText = _rewrite(text);
    } catch (e) {
      // Retry once through the embed-page scrape before giving up.
      try {
        final text = await _scrapePlaylist();
        _playlistText = _rewrite(text);
      } catch (e2) {
        _readyError = 'HLS proxy: $e2';
        _readySignal.complete();
      }
    }
  }

  Future<String> _scrapePlaylist() async {
    final embed = embedUrl;
    if (embed == null) throw StateError('playlist URL is not a playlist');
    final html = await _fetchText(embed);
    final m = RegExp(
      r'''["'](https?://[^"'\s]+\.m3u8[^"'\s]*)["']''',
    ).firstMatch(html);
    if (m == null) throw StateError('no m3u8 found in embed page');
    return _fetchText(m.group(1)!);
  }

  Future<String> _fetchText(String url) async {
    final up = await _client.getUrl(Uri.parse(url));
    for (final e in extraHeaders.entries) {
      up.headers.set(e.key, e.value);
    }
    final resp = await up.close().timeout(const Duration(seconds: 30));
    if (resp.statusCode != HttpStatus.ok) {
      throw StateError('HTTP ${resp.statusCode} for $url');
    }
    final body = await resp.transform(utf8.decoder).join();
    return body;
  }

  /// Rewrites every URI (segment, init, key, variant playlist) to a local
  /// loopback URL. Media playlists are served via /pl, everything else via
  /// /seg. Relative URIs are resolved against the playlist base.
  String _rewrite(String text, [String? base]) {
    final b = base ?? _baseOf(playlistUrl);
    final buf = StringBuffer();
    for (final line in LineSplitter.split(text)) {
      var out = line;
      final uriMatch = RegExp(r'''URI="([^"]+)"''').firstMatch(line);
      if (uriMatch != null) {
        final resolved = _resolve(uriMatch.group(1)!, b);
        if (resolved.toLowerCase().endsWith('.m3u8')) {
          if (!_variantUrls.contains(resolved)) _variantUrls.add(resolved);
          out = line.replaceFirst(
            uriMatch.group(0)!,
            'URI="http://127.0.0.1:$port/pl/${_b64(resolved)}"',
          );
        } else {
          out = line.replaceFirst(
            uriMatch.group(0)!,
            'URI="http://127.0.0.1:$port/seg/${_b64(resolved)}"',
          );
          if (!_segmentUrls.contains(resolved)) _segmentUrls.add(resolved);
        }
      } else {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty &&
            !trimmed.startsWith('#') &&
            !trimmed.startsWith('http://127.0.0.1')) {
          final resolved = _resolve(trimmed, b);
          if (resolved.toLowerCase().endsWith('.m3u8')) {
            if (!_variantUrls.contains(resolved)) _variantUrls.add(resolved);
            out = 'http://127.0.0.1:$port/pl/${_b64(resolved)}';
          } else {
            out = 'http://127.0.0.1:$port/seg/${_b64(resolved)}';
            if (!_segmentUrls.contains(resolved)) _segmentUrls.add(resolved);
          }
        }
      }
      buf.writeln(out);
    }
    return buf.toString();
  }

  Future<void> _prefetch() async {
    final sem = _Semaphore(6);
    // Fetch the remaining variant media playlists in parallel (the first
    // was already resolved before the proxy signaled ready): whichever
    // variant mpv picks, its playlist comes from the local cache.
    await Future.wait(
      _variantUrls
          .where((v) => !_playlistCache.containsKey(v))
          .map(
            (v) => sem.run(() async {
              try {
                await _fetchPlaylist(v);
              } catch (_) {}
            }),
          ),
    );
    // Then pre-fetch the first media segments (init + early segments) so
    // mpv's first frame costs zero upstream round-trips.
    final targets = <String>{};
    for (final u in _segmentUrls) {
      targets.add(u);
    }
    await Future.wait(
      targets
          .take(prefetchSegments)
          .map(
            (u) => sem.run(() async {
              try {
                await _fetchSegment(u);
              } catch (_) {}
            }),
          ),
    );
    if (!_prefetchDone.isCompleted) _prefetchDone.complete();
  }

  /// Fetches a playlist, rewrites it to loopback URLs and caches it so
  /// repeated requests (mpv re-reads) are served instantly.
  Future<String> _fetchPlaylist(String url) async {
    final cached = _playlistCache[url];
    if (cached != null) return cached;
    final text = await _fetchText(url);
    if (!text.trimLeft().startsWith('#EXTM3U')) {
      throw StateError('HTTP response is not a playlist: $url');
    }
    final rewritten = _rewrite(text, _baseOf(url));
    _playlistCache[url] = rewritten;
    return rewritten;
  }

  Future<Uint8List> _fetchSegment(String url) async {
    final cached = _cache[url];
    if (cached != null) return cached;
    // Single-flight: the prefetch and mpv often request the same segment at
    // the same time. Without this they both hit upstream in parallel,
    // doubling the load on a mobile link and starving the demuxer. A waiter
    // simply joins the fetch already in progress.
    final existing = _inflightFetches[url];
    if (existing != null) return existing;
    final future = _doFetchSegment(url);
    _inflightFetches[url] = future;
    try {
      return await future;
    } finally {
      _inflightFetches.remove(url);
    }
  }

  Future<Uint8List> _doFetchSegment(String url) async {
    if (_inflight >= 6) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final again = _cache[url];
      if (again != null) return again;
    }
    _inflight++;
    try {
      final up = await _client.getUrl(Uri.parse(url));
      for (final e in extraHeaders.entries) {
        up.headers.set(e.key, e.value);
      }
      final resp = await up.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode != HttpStatus.ok) {
        throw StateError('HTTP ${resp.statusCode} for $url');
      }
      final bytes = Uint8List.fromList(
        await resp.fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk)),
      );
      _putCache(url, bytes);
      return bytes;
    } finally {
      _inflight--;
    }
  }

  void _putCache(String url, Uint8List bytes) {
    if (_cache.containsKey(url)) {
      _cacheOrder.remove(url);
    }
    _cache[url] = bytes;
    _cacheOrder.add(url);
    while (_cacheOrder.length > maxCachedSegments) {
      final oldest = _cacheOrder.removeAt(0);
      _cache.remove(oldest);
    }
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final segments = req.uri.pathSegments;
      if (req.method != 'GET' && req.method != 'HEAD') {
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
        return;
      }
      if (segments.isNotEmpty && segments.first == 'master.m3u8') {
        req.response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        req.response.write(_playlistText);
        await req.response.close();
        return;
      }
      if (segments.length >= 2 && segments.first == 'pl') {
        final url = _unb64(segments[1]);
        final text = await _fetchPlaylist(url);
        req.response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        req.response.write(text);
        await req.response.close();
        return;
      }
      if (segments.length >= 2 && segments.first == 'seg') {
        final url = _unb64(segments[1]);
        final bytes = await _fetchSegment(url);
        req.response.headers.contentType = ContentType.binary;
        req.response.headers.contentLength = bytes.length;
        if (req.method == 'GET') req.response.add(bytes);
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  static String _baseOf(String url) {
    final uri = Uri.parse(url);
    if (uri.scheme.isEmpty) {
      final slash = url.lastIndexOf('/');
      return slash >= 0 ? url.substring(0, slash + 1) : url;
    }
    var path = uri.path;
    final slash = path.lastIndexOf('/');
    if (slash >= 0) path = path.substring(0, slash + 1);
    return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}$path';
  }

  static String _resolve(String ref, String base) {
    final uri = Uri.tryParse(ref);
    if (uri != null && uri.hasScheme) return ref;
    final b = Uri.parse(base.endsWith('/') ? base : '$base/');
    return b.resolve(ref).toString();
  }

  static String _b64(String s) =>
      base64Url.encode(utf8.encode(s)).replaceAll('=', '');

  static String _unb64(String s) {
    final pad = '=' * ((4 - s.length % 4) % 4);
    return utf8.decode(base64Url.decode(s + pad));
  }

  Future<void> dispose() async {
    await _server?.close(force: true);
    _server = null;
    _client.close(force: true);
    _cache.clear();
    _cacheOrder.clear();
    _segmentUrls.clear();
    _variantUrls.clear();
    _playlistCache.clear();
  }
}

class _Semaphore {
  _Semaphore(this._slots);
  final int _slots;
  int _taken = 0;
  final List<Completer<void>> _queue = [];

  Future<void> run(Future<void> Function() task) async {
    if (_taken >= _slots) {
      final c = Completer<void>();
      _queue.add(c);
      await c.future;
    }
    _taken++;
    try {
      await task();
    } finally {
      _taken--;
      if (_queue.isNotEmpty) {
        _queue.removeAt(0).complete();
      }
    }
  }
}
