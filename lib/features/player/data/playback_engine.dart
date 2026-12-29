import 'package:flutter/widgets.dart';

/// Snapshot of playback state (mirrors the subset of media_kit's
/// Player.state the app actually uses).
class KaoriPlayerState {
  final Duration position;
  final Duration duration;
  final bool playing;
  final bool buffering;
  final double volume; // 0..100, media_kit convention

  const KaoriPlayerState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.volume = 100,
  });
}

/// Stream bundle mirroring media_kit's Player.stream subset.
class KaoriPlayerStreams {
  final Stream<Duration> position;
  final Stream<Duration> duration;
  final Stream<bool> playing;
  final Stream<bool> buffering;
  final Stream<void> completed;

  const KaoriPlayerStreams({
    required this.position,
    required this.duration,
    required this.playing,
    required this.buffering,
    required this.completed,
  });
}

/// Playback backend abstraction: mpv (media_kit) on desktop, ExoPlayer
/// on Android (see MainActivity.kt). The page and controls overlay only
/// ever touch this interface, so the engine can be chosen by platform.
abstract class KaoriPlayer {
  KaoriPlayerState get state;
  KaoriPlayerStreams get stream;

  /// True for the Android ExoPlayer backend.
  bool get isExo => false;

  Future<void> open(
    String url, {
    Map<String, String> httpHeaders = const {},
    Duration start = Duration.zero,
    bool play = true,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> stop();

  /// Volume in media_kit's 0..100 convention.
  Future<void> setVolume(double volume);

  /// Startup helpers (mpv-specific tuning; no-ops on ExoPlayer).
  Future<void> setMuted(bool muted) async {}
  Future<void> setVideoSyncDesync(bool desync) async {}
  Future<void> toggleMute() async {}

  /// Shifts audio by [delay] (positive = audio later, negative =
  /// earlier). Used by the /audio room command.
  Future<void> setAudioDelay(Duration delay) async {}

  /// The video surface with [controls] laid over it (the overlay builds
  /// its own full-size stack, so returning it here is enough).
  Widget buildSurface({required BoxFit fit, required WidgetBuilder controls});

  void dispose();
}
