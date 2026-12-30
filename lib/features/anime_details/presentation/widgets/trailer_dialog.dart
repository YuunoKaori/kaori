import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' hide Video;

import 'package:aniku/shared/widgets/kaori_icon.dart';

/// Shows the anime trailer INSIDE the app, on Android AND Windows.
///
/// Four layers, in order (the dialog moves to the next one automatically
/// when a layer cannot produce a playable stream):
///
/// 1. Stream extraction with youtube_explode_dart across five different
///    YouTube API client groups (no API key, no long sleeps between
///    attempts — a rate-limited client is abandoned after 20s and the next
///    group is tried). The muxed stream plays in the native media_kit
///    player, looped like a cinema preview.
/// 2. Adaptive streams (video-only + audio-only) through the same player,
///    when no muxed stream exists for the clients that answered.
/// 3. YouTube's embedded player in an in-app WebView
///    (`flutter_inappwebview`, which unlike `webview_flutter` also works
///    on Windows), requested WITH the `Referer` header + `origin`
///    parameter that YouTube's "error 153" policy requires.
/// 4. The system browser as the last resort (button always visible).
Future<void> showTrailerDialog(BuildContext context, String youtubeId) async {
  await showDialog<void>(
    context: context,
    builder: (_) => TrailerPlayerDialog(youtubeId: youtubeId),
  );
}

/// App identifier sent to YouTube as the embed referer (reverse-DNS, as
/// required by YouTube's "Required Minimum Functionality" policy).
const String _kAppId = 'com.kaori.yd';

const String _kUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0 Safari/537.36';

/// Innertube client groups, tried in order. Grouping matters: asking every
/// client at once lets one slow/blocked client eat the whole timeout.
final List<List<YoutubeApiClient>> _clientGroups = [
  [YoutubeApiClient.androidSdkless, YoutubeApiClient.androidVr],
  [YoutubeApiClient.safari, YoutubeApiClient.tv],
  [YoutubeApiClient.mweb, YoutubeApiClient.androidMusic],
  [YoutubeApiClient.mediaConnect, YoutubeApiClient.android],
  [YoutubeApiClient.ios],
];

class TrailerPlayerDialog extends StatefulWidget {
  final String youtubeId;

  const TrailerPlayerDialog({super.key, required this.youtubeId});

  @override
  State<TrailerPlayerDialog> createState() => _TrailerPlayerDialogState();
}

class _TrailerPlayerDialogState extends State<TrailerPlayerDialog> {
  Player? _player;
  VideoController? _videoController;
  YoutubeExplode? _yt;
  StreamSubscription<void>? _completedSub;
  Timer? _probeTimer;

  /// loading | playing | embed | error
  String _mode = 'loading';
  String _status = 'Conectando con YouTube…';
  bool _embedFallbackStarted = false;

  bool get _isWindows => defaultTargetPlatform == TargetPlatform.windows;

  void _embedLoadFailed() {
    if (!_isWindows || _embedFallbackStarted || !mounted) return;
    _embedFallbackStarted = true;
    unawaited(_startExtraction());
  }

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  /// Embed-first (build 2101): YouTube's own WebView player starts
  /// instantly, skipping up to 100s of stream extraction. The
  /// extraction layers below only run if the embed probe reports
  /// the video unavailable/blocked.
  ///
  /// Windows exception: direct YouTube embeds fail in WebView2 with
  /// "Error 153" (player configuration / origin checks). On Windows
  /// the embed loads our hosted trailer page instead (real HTTPS
  /// origin + referrer, like any website embedding a video), with
  /// fast native extraction as the fallback. Android untouched.
  Future<void> _start() async {
    if (!mounted) return;
    setState(() {
      _mode = 'embed';
      _status = 'Cargando tráiler…';
    });
  }

  Future<void> _startExtraction() async {
    if (mounted) {
      setState(() {
        _mode = 'loading';
        _status = 'Extrayendo el tráiler…';
      });
    }
    await _disposePlayer();

    final yt = YoutubeExplode();
    _yt = yt;

    // Fast path: race every client group — the first manifest that
    // answers wins (usually 1-3s) instead of walking the list
    // sequentially with a long timeout per group.
    final first = await _raceFirstManifest(yt);
    if (!mounted) return;
    if (first != null && await _tryManifest(first)) return;
    if (!mounted) return;

    // Slow path: walk the groups sequentially, short timeouts.
    for (var g = 0; g < _clientGroups.length; g++) {
      if (!mounted) return;
      setState(
        () => _status =
            'Extrayendo el tráiler… (${g + 1}/${_clientGroups.length})',
      );
      StreamManifest manifest;
      try {
        manifest = await yt.videos.streams
            .getManifest(widget.youtubeId, ytClients: _clientGroups[g])
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        continue;
      }
      if (!mounted) return;
      if (await _tryManifest(manifest)) return;
    }

    debugPrint('Kaori: trailer extraction failed');
    if (!mounted) return;
    // Windows: extraction went first and failed — fall back to the
    // embed before giving up (bounded by _embedFallbackStarted).
    if (_isWindows && !_embedFallbackStarted) {
      _embedFallbackStarted = true;
      setState(() {
        _mode = 'embed';
        _status = 'Cargando tráiler…';
      });
      return;
    }
    // Both the embed (probed unavailable) and extraction failed.
    setState(() => _mode = 'error');
  }

  Future<StreamManifest?> _raceFirstManifest(YoutubeExplode yt) async {
    final completer = Completer<StreamManifest?>();
    var pending = _clientGroups.length;
    for (final group in _clientGroups) {
      unawaited(() async {
        try {
          final m = await yt.videos.streams
              .getManifest(widget.youtubeId, ytClients: group)
              .timeout(const Duration(seconds: 12));
          if (!completer.isCompleted) completer.complete(m);
        } catch (_) {
          pending--;
          if (pending <= 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        }
      }());
    }
    try {
      return await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> _tryManifest(StreamManifest manifest) async {
    if (manifest.muxed.isNotEmpty) {
      final stream = _bestMuxed(manifest.muxed);
      if (await _playNative(stream.url.toString())) return true;
      if (!mounted) return false;
    }
    if (manifest.videoOnly.isNotEmpty && manifest.audioOnly.isNotEmpty) {
      final video = _bestVideoOnly(manifest.videoOnly);
      final audio = _bestAudio(manifest.audioOnly);
      if (await _playNative(
        video.url.toString(),
        audioUrl: audio.url.toString(),
      )) {
        return true;
      }
    }
    return false;
  }

  MuxedStreamInfo _bestMuxed(List<MuxedStreamInfo> streams) {
    // Prefer the highest muxed stream up to 720p (trailers don't need 4K,
    // and big files stall on mobile links).
    final sorted = [...streams]
      ..sort(
        (a, b) => a.videoResolution.height.compareTo(b.videoResolution.height),
      );
    final upTo720 = sorted.where((s) => s.videoResolution.height <= 720);
    return upTo720.isNotEmpty ? upTo720.last : sorted.last;
  }

  VideoOnlyStreamInfo _bestVideoOnly(List<VideoOnlyStreamInfo> streams) {
    final sorted = [...streams]
      ..sort(
        (a, b) => a.videoResolution.height.compareTo(b.videoResolution.height),
      );
    final upTo720 = sorted.where((s) => s.videoResolution.height <= 720);
    return upTo720.isNotEmpty ? upTo720.last : sorted.last;
  }

  AudioOnlyStreamInfo _bestAudio(List<AudioOnlyStreamInfo> streams) {
    return streams.reduce(
      (a, b) => a.bitrate.bitsPerSecond >= b.bitrate.bitsPerSecond ? a : b,
    );
  }

  /// Plays [url] in media_kit (looped). Returns false if the player could
  /// not start the stream, so the caller can move to the next layer.
  Future<bool> _playNative(String url, {String? audioUrl}) async {
    try {
      final player = Player(
        configuration: PlayerConfiguration(bufferSize: 32 * 1024 * 1024),
      );
      _player = player;
      _videoController = VideoController(player);
      _completedSub = player.stream.completed.listen((_) {
        unawaited(player.seek(Duration.zero));
        unawaited(player.play());
      });
      await player.open(
        Media(
          url,
          // mpv picks the external audio track up via the audio-file
          // option (adaptive layer). Ignored for muxed streams.
          extras: audioUrl == null ? null : {'audio-file': audioUrl},
          httpHeaders: const {
            'User-Agent': _kUserAgent,
            'Origin': 'https://www.youtube.com',
            'Referer': 'https://www.youtube.com/',
          },
        ),
      );
      await player.play();
      if (mounted) setState(() => _mode = 'playing');
      return true;
    } catch (e) {
      debugPrint('Kaori: trailer native playback failed: $e');
      // Dispose ONLY the player here: the extractor must stay alive so the
      // caller can try the next client group with it.
      await _completedSub?.cancel();
      _completedSub = null;
      _player?.dispose();
      _player = null;
      _videoController = null;
      return false;
    }
  }

  /// Layer 3 probe: if YouTube renders the "Watch on YouTube" card instead
  /// of a player (embedding disabled for this video), fail gracefully to
  /// the error state with the browser button.
  void _probeEmbed(InAppWebViewController controller) {
    _probeTimer?.cancel();
    _probeTimer = Timer(const Duration(milliseconds: 4000), () async {
      if (!mounted) return;
      try {
        final result = await controller.evaluateJavascript(
          source: '''
          (function(){
            var p=document.querySelector(".html5-video-player");
            if(p)return "ok";
            var t=(document.body?document.body.innerText:"").toLowerCase();
            if(t.indexOf("watch on youtube")>-1||t.indexOf("ver en youtube")>-1
              ||t.indexOf("video unavailable")>-1
              ||t.indexOf("no está disponible")>-1
              ||t.indexOf("error 153")>-1)return "unavailable";
            return "unknown";
          })()
        ''',
        );
        if (mounted && result?.toString() == 'unavailable') {
          // Embed blocked for this video: fall back to extraction.
          unawaited(_startExtraction());
        }
      } catch (_) {}
    });
  }

  Future<void> _disposePlayer() async {
    _probeTimer?.cancel();
    _probeTimer = null;
    await _completedSub?.cancel();
    _completedSub = null;
    final p = _player;
    _player = null;
    _videoController = null;
    if (p != null) {
      try {
        await p.pause();
      } catch (_) {}
      p.dispose();
    }
    _yt?.close();
    _yt = null;
  }

  @override
  void dispose() {
    unawaited(_disposePlayer());
    super.dispose();
  }

  Uri get _watchUrl =>
      Uri.parse('https://www.youtube.com/watch?v=${widget.youtubeId}');

  Future<void> _openInBrowser() async {
    final launched = await launchUrl(
      _watchUrl,
      mode: LaunchMode.externalApplication,
    );
    if (!launched && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('No se pudo abrir el navegador')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  const KaoriIcon(KaoriIconKind.play, size: 18),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'TRÁILER',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _openInBrowser,
                    icon: const Icon(Icons.open_in_browser, size: 16),
                    label: const Text('Abrir en el navegador'),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    icon: const KaoriIcon(KaoriIconKind.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            AspectRatio(aspectRatio: 16 / 9, child: _buildVideoArea()),
          ],
        ),
      ),
    );
  }

  Widget _buildVideoArea() {
    if (_mode == 'error') {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const KaoriIcon(KaoriIconKind.error, size: 40),
              const SizedBox(height: 12),
              const Text(
                'No se pudo reproducir el tráiler en la app.\n\n'
                'Reintenta en unos segundos o ábrelo en el navegador.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    onPressed: _start,
                    icon: const KaoriIcon(KaoriIconKind.refresh, size: 16),
                    label: const Text('Reintentar'),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: _openInBrowser,
                    icon: const Icon(Icons.open_in_browser, size: 16),
                    label: const Text('Ver en el navegador'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    final controller = _videoController;
    if (controller != null && _mode == 'playing') {
      return ColoredBox(
        color: Colors.black,
        child: Video(controller: controller, fit: BoxFit.contain),
      );
    }
    if (_mode == 'embed') {
      // Windows: load our hosted trailer page (real HTTPS origin, so
      // YouTube accepts the embed — direct embeds hit Error 153 in
      // WebView2). Android keeps the nocookie embed exactly as before.
      final embedUrl = _isWindows
          ? 'https://yuunokaori.github.io/kaori/trailer.html'
                '?id=${widget.youtubeId}'
          : 'https://www.youtube-nocookie.com/embed/${widget.youtubeId}'
                '?autoplay=1&playsinline=1&rel=0&loop=1'
                '&playlist=${widget.youtubeId}'
                '&origin=https://$_kAppId';
      return InAppWebView(
        initialUrlRequest: URLRequest(
          url: WebUri(embedUrl),
          headers: _isWindows
              ? {'Referer': 'https://yuunokaori.github.io/kaori/'}
              : {'Referer': 'https://$_kAppId'},
        ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          // Windows-only: WebView2's default Edge UA gets rejected by
          // YouTube embeds more often; a desktop Chrome UA fixes it.
          userAgent: _isWindows ? _kUserAgent : null,
          mediaPlaybackRequiresUserGesture: false,
          allowsInlineMediaPlayback: true,
          transparentBackground: false,
        ),
        onWebViewCreated: (controller) {
          if (_isWindows) {
            controller.addJavaScriptHandler(
              handlerName: 'kaoriTrailer',
              callback: (args) {
                final state = args.isNotEmpty ? '${args.first}' : '';
                if (state.startsWith('error')) _embedLoadFailed();
                return null;
              },
            );
          }
          _probeEmbed(controller);
        },
        onLoadStop: (webController, url) => _probeEmbed(webController),
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame ?? true) _embedLoadFailed();
        },
        onLoadHttpError: (controller, url, statusCode, description) {
          if (statusCode >= 400) _embedLoadFailed();
        },
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(strokeWidth: 3),
          const SizedBox(height: 12),
          Text(_status, style: const TextStyle(color: Colors.white70)),
        ],
      ),
    );
  }
}
