import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../radio/data/radio_service.dart';
import 'playback_engine.dart';

/// media_kit/mpv backend (Windows/Linux/macOS and any non-Android host).
/// Contains the tuning that used to live in PlayerPage._tunePlayer.
class MpvKaoriPlayer extends KaoriPlayer {
  final Player _player;
  late final VideoController _videoController;
  late final KaoriPlayerStreams _streams;

  MpvKaoriPlayer()
    : _player = Player(
        configuration: PlayerConfiguration(bufferSize: 256 * 1024 * 1024),
      ) {
    _videoController = VideoController(_player);
    _player.stream.log.listen((e) {
      if (e.level == 'error' || e.level == 'fatal') {
        debugPrint('MPV[${e.prefix}] ${e.text}');
      }
    });
    _streams = KaoriPlayerStreams(
      position: _player.stream.position,
      duration: _player.stream.duration,
      playing: _player.stream.playing,
      buffering: _player.stream.buffering,
      completed: _player.stream.completed,
    );
    _tune();
  }

  void _tune() {
    try {
      final platform = _player.platform! as dynamic;
      platform.setProperty('network-timeout', '30');
      // Small readahead + moderate buffer: huge caches let the demuxer
      // race ahead during startup and playback then begins at the
      // read-ahead offset (the 13s/24s/51s jumps). See git history.
      platform.setProperty('demuxer-readahead-secs', '4');
      platform.setProperty('stream-buffer-size', '33554432');
      platform.setProperty('save-position-on-quit', 'no');
      platform.setProperty('resume-playback', 'no');
      unawaited(() async {
        try {
          final backend = await platform.getProperty('tls-backend');
          final version = await platform.getProperty('mpv-version');
          debugPrint('Kaori: mpv $version tls-backend=$backend');
        } catch (_) {}
      }());
    } catch (e) {
      debugPrint('Kaori: player tune failed: $e');
    }
  }

  dynamic get _platform => _player.platform as dynamic;

  @override
  KaoriPlayerState get state {
    final s = _player.state;
    return KaoriPlayerState(
      position: s.position,
      duration: s.duration,
      playing: s.playing,
      buffering: s.buffering,
      volume: s.volume,
    );
  }

  @override
  KaoriPlayerStreams get stream => _streams;

  @override
  Future<void> open(
    String url, {
    Map<String, String> httpHeaders = const {},
    Duration start = Duration.zero,
    bool play = true,
  }) async {
    // Background radio must never talk over an episode.
    unawaited(RadioService.instance.pausePlayback());
    await _player.open(
      Media(url, start: start, httpHeaders: httpHeaders),
      play: play,
    );
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> setMuted(bool muted) async {
    try {
      _platform?.setProperty('mute', muted ? 'yes' : 'no');
    } catch (_) {}
  }

  @override
  Future<void> setVideoSyncDesync(bool desync) async {
    try {
      _platform?.setProperty('video-sync', desync ? 'desync' : 'audio');
    } catch (_) {}
  }

  @override
  Future<void> setAudioDelay(Duration delay) async {
    try {
      _platform?.setProperty(
        'audio-delay',
        (delay.inMilliseconds / 1000).toString(),
      );
    } catch (_) {}
  }

  @override
  Future<void> toggleMute() async {
    final platform = _platform;
    if (platform == null) return;
    final cur = await platform.getProperty('mute');
    await platform.setProperty('mute', cur == 'yes' ? 'no' : 'yes');
  }

  @override
  Widget buildSurface({required BoxFit fit, required WidgetBuilder controls}) {
    return Center(
      child: Video(
        controller: _videoController,
        fit: fit,
        fill: const Color(0xFF000000),
        wakelock: true,
        onEnterFullscreen: () async {},
        onExitFullscreen: () async {},
        controls: (state) => controls(state.context),
      ),
    );
  }

  @override
  void dispose() {
    // Deferred: pause first so an in-flight open() finishes before the
    // mpv core is released (otherwise "Callback invoked after deleted").
    unawaited(() async {
      try {
        await _player.pause();
      } catch (_) {}
      _player.dispose();
    }());
  }
}
