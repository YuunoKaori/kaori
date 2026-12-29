import 'dart:io';

/// Local HTTP proxy that re-hosts a remote video URL over loopback.
///
/// libmpv's bundled TLS (mbedtls) cannot complete the TLS handshake with
/// some video servers (e.g. mp4upload) that reject its ClientHello with a
/// fatal alert. Dart's [HttpClient] uses BoringSSL (same TLS stack as
/// Chrome) and negotiates fine, so we tunnel mpv's Range requests through
/// a localhost server.
class VideoProxy {
  VideoProxy(this.targetUrl, {this.extraHeaders = const {}});

  final String targetUrl;
  final Map<String, String> extraHeaders;

  HttpServer? _server;

  /// Single keep-alive client for every upstream request. mpv opens several
  /// range connections in parallel; creating a fresh HttpClient per request
  /// (with its own TLS handshake to mp4upload) used to cost hundreds of ms
  /// per connection and starved the first frame.
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30);

  /// Known size of the target file, discovered via a HEAD preflight.
  /// Used to report Content-Length even when the server omits it, which is
  /// required for mpv to seek (e.g. mp4s with the moov atom at the end).
  int? _knownLength;
  String? _knownType;

  int get port => _server?.port ?? 0;

  String get localUrl => 'http://127.0.0.1:$port/stream';

  Future<void> start() async {
    if (_server != null) return;
    await _preflight();
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle, onError: (_) {});
  }

  Future<void> _preflight() async {
    try {
      final up = await _client.headUrl(Uri.parse(targetUrl));
      for (final e in extraHeaders.entries) {
        up.headers.set(e.key, e.value);
      }
      final resp = await up.close().timeout(const Duration(seconds: 10));
      final clen = resp.headers.value(HttpHeaders.contentLengthHeader);
      if (clen != null) _knownLength = int.tryParse(clen);
      final ctype = resp.headers.value(HttpHeaders.contentTypeHeader);
      if (ctype != null) _knownType = ctype;
      resp.drain<void>().catchError((_) {});
    } catch (_) {
      // HEAD is best-effort; some servers reject it or are too slow.
    }
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.method != 'GET' && req.method != 'HEAD') {
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
        return;
      }
      final up = await _client.getUrl(Uri.parse(targetUrl));
      for (final e in extraHeaders.entries) {
        up.headers.set(e.key, e.value);
      }
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        up.headers.set(HttpHeaders.rangeHeader, range);
      }
      final resp = await up.close().timeout(const Duration(seconds: 30));
      final rsp = req.response;
      rsp.statusCode = resp.statusCode;
      final ctype = resp.headers.value(HttpHeaders.contentTypeHeader);
      if (ctype != null) {
        rsp.headers.set(HttpHeaders.contentTypeHeader, ctype);
      } else if (_knownType != null) {
        rsp.headers.set(HttpHeaders.contentTypeHeader, _knownType!);
      }
      final crange = resp.headers.value(HttpHeaders.contentRangeHeader);
      if (crange != null) {
        rsp.headers.set(HttpHeaders.contentRangeHeader, crange);
      }
      final clen = resp.headers.value(HttpHeaders.contentLengthHeader);
      if (clen != null) {
        rsp.headers.set(HttpHeaders.contentLengthHeader, clen);
      } else if (_knownLength != null) {
        rsp.headers.set(HttpHeaders.contentLengthHeader, '$_knownLength');
      }
      rsp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (req.method == 'HEAD') {
        await rsp.close();
      } else {
        await rsp.addStream(resp);
        await rsp.close();
      }
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> dispose() async {
    await _server?.close(force: true);
    _server = null;
    _client.close(force: true);
  }
}
