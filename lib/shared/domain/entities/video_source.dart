/// Represents a video playback source for an episode.
class VideoSource {
  /// Server name (e.g. "HLS", "UPNShare", "MP4Upload").
  final String name;

  /// Language type (e.g. "SUB", "DUB").
  final String languageType;

  /// The player/embed URL.
  final String playerUrl;

  const VideoSource({
    required this.name,
    required this.languageType,
    required this.playerUrl,
  });
}
