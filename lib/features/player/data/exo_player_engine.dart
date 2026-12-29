import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'playback_engine.dart';

/// ExoPlayer backend (Android), driven over MethodChannel/EventChannel
/// to MainActivity.kt. This mirrors Ukiku's playback: HlsMediaSource
/// for playlist URLs, ProgressiveMediaSource otherwise, both with
/// custom headers/UA — no local proxy, no prefetch gating.
///
/// Native semantics differ from mpv in our favor: ExoPlayer's HLS
/// seek map presents from segment 0 (no read-ahead jump), and
/// "playing" here follows playWhenReady (like media_kit's playing
/// during buffering), which the sync-room logic depends on.
class ExoKaoriPlayer extends KaoriPlayer {
  static const MethodChannel _channel = MethodChannel('com.kaori.yd/exoplayer');
  static const EventChannel _events = EventChannel(
    'com.kaori.yd/exoplayer/events',
  );

  final int _textureId;
  StreamSubscription<dynamic>? _sub;

  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  bool _buffering = false;
  double _volume = 100;
  double? _volumeBeforeMute;
  bool _disposed = false;

  /// Video frame size reported by the native player (drives the surface
  /// aspect). Null until the first size event.
  final ValueNotifier<Size?> videoSize = ValueNotifier<Size?>(null);

  late final KaoriPlayerStreams _streams = KaoriPlayerStreams(
    position: _positionCtrl.stream,
    duration: _durationCtrl.stream,
    playing: _playingCtrl.stream,
    buffering: _bufferingCtrl.stream,
    completed: _completedCtrl.stream,
  );

  ExoKaoriPlayer._(this._textureId);

  /// Creates the native player + surface. Must complete before [open].
  static Future<ExoKaoriPlayer> create() async {
    final id = await _channel.invokeMethod<int>('create');
    final player = ExoKaoriPlayer._(id ?? -1);
    player._sub = _events.receiveBroadcastStream().listen(
      player._onNativeEvent,
      onError: (Object e) => debugPrint('Kaori: exo event error -> $e'),
    );
    return player;
  }

  void _onNativeEvent(dynamic event) {
    if (_disposed || event is! Map) return;
    final map = event.cast<Object?, Object?>();
    switch (map['type']) {
      case 'tick':
        final pos = Duration(
          milliseconds: (map['positionMs'] as num?)?.toInt() ?? 0,
        );
        final dur = Duration(
          milliseconds: (map['durationMs'] as num?)?.toInt() ?? 0,
        );
        final playing = map['playing'] as bool? ?? false;
        final buffering = map['buffering'] as bool? ?? false;
        if (pos != _position) {
          _position = pos;
          if (!_positionCtrl.isClosed) _positionCtrl.add(pos);
        }
        if (dur != _duration) {
          _duration = dur;
          if (!_durationCtrl.isClosed) _durationCtrl.add(dur);
        }
        if (playing != _playing) {
          _playing = playing;
          if (!_playingCtrl.isClosed) _playingCtrl.add(playing);
        }
        if (buffering != _buffering) {
          _buffering = buffering;
          if (!_bufferingCtrl.isClosed) _bufferingCtrl.add(buffering);
        }
      case 'completed':
        if (!_completedCtrl.isClosed) _completedCtrl.add(null);
      case 'size':
        final w = (map['width'] as num?)?.toDouble() ?? 0;
        final h = (map['height'] as num?)?.toDouble() ?? 0;
        if (w > 0 && h > 0) videoSize.value = Size(w, h);
      case 'error':
        debugPrint('Kaori: EXO error -> ${map['message']}');
    }
  }

  @override
  bool get isExo => true;

  @override
  KaoriPlayerState get state => KaoriPlayerState(
    position: _position,
    duration: _duration,
    playing: _playing,
    buffering: _buffering,
    volume: _volume,
  );

  @override
  KaoriPlayerStreams get stream => _streams;

  @override
  Future<void> open(
    String url, {
    Map<String, String> httpHeaders = const {},
    Duration start = Duration.zero,
    bool play = true,
  }) async {
    _position = Duration.zero;
    _duration = Duration.zero;
    if (!_positionCtrl.isClosed) _positionCtrl.add(Duration.zero);
    if (!_durationCtrl.isClosed) _durationCtrl.add(Duration.zero);
    await _channel.invokeMethod<void>('open', {
      'url': url,
      'headers': httpHeaders,
      'startPositionMs': start.inMilliseconds,
      'autoPlay': play,
      'userAgent':
          'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36',
    });
  }

  void _emitPlaying(bool v) {
    if (_playingCtrl.isClosed) return;
    _playingCtrl.add(v);
  }

  void _emitPosition(Duration v) {
    if (_positionCtrl.isClosed) return;
    _positionCtrl.add(v);
  }

  @override
  Future<void> play() async {
    if (!_playing) {
      _playing = true;
      _emitPlaying(true);
    }
    await _channel.invokeMethod<void>('play');
  }

  @override
  Future<void> pause() async {
    if (_playing) {
      _playing = false;
      _emitPlaying(false);
    }
    await _channel.invokeMethod<void>('pause');
  }

  @override
  Future<void> seek(Duration position) async {
    if (_position != position) {
      _position = position;
      _emitPosition(position);
    }
    await _channel.invokeMethod<void>('seekTo', {
      'positionMs': position.inMilliseconds,
    });
  }

  @override
  Future<void> stop() async {
    if (_playing) {
      _playing = false;
      _emitPlaying(false);
    }
    if (_position != Duration.zero) {
      _position = Duration.zero;
      _emitPosition(Duration.zero);
    }
    await _channel.invokeMethod<void>('stop');
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 100);
    await _channel.invokeMethod<void>('setVolume', {'volume': _volume / 100});
  }

  @override
  Future<void> setMuted(bool muted) async {
    if (muted) {
      _volumeBeforeMute ??= _volume;
      await setVolume(0);
    } else {
      await setVolume(_volumeBeforeMute ?? 100);
      _volumeBeforeMute = null;
    }
  }

  @override
  Future<void> setAudioDelay(Duration delay) async {
    await _channel.invokeMethod<void>('setAudioDelayMs', {
      'ms': delay.inMilliseconds.clamp(-60000, 60000),
    });
  }

  @override
  Future<void> toggleMute() async {
    if (_volume > 0) {
      await setMuted(true);
    } else {
      await setMuted(false);
    }
  }

  @override
  Widget buildSurface({required BoxFit fit, required WidgetBuilder controls}) {
    return Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: const Color(0xFF000000),
            // No Center/FittedBox looseness here: the FittedBox gets
            // TIGHT constraints from Positioned.fill, so BoxFit.fill
            // truly stretches the texture to the screen and contain
            // letterboxes it. (Inside a Center it sized itself to the
            // video pixels and "stretch to fit" never did anything.)
            child: ValueListenableBuilder<Size?>(
              valueListenable: videoSize,
              builder: (context, size, _) {
                final texture = Texture(textureId: _textureId);
                if (size == null) return SizedBox.expand(child: texture);
                return FittedBox(
                  fit: fit == BoxFit.fill ? BoxFit.fill : BoxFit.contain,
                  child: SizedBox(
                    width: size.width,
                    height: size.height,
                    child: texture,
                  ),
                );
              },
            ),
          ),
        ),
        Positioned.fill(child: Builder(builder: controls)),
      ],
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_sub?.cancel());
    unawaited(_channel.invokeMethod<void>('dispose').catchError((Object _) {}));
    videoSize.dispose();
    _positionCtrl.close();
    _durationCtrl.close();
    _playingCtrl.close();
    _bufferingCtrl.close();
    _completedCtrl.close();
  }
}
