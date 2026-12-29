/// Represents a video server/source available for an episode.
class VideoServerDto {
  /// Server name (e.g. "HLS", "UPNShare", "MP4Upload", "Mega", "TeraBox").
  final String name;

  /// The language type (e.g. "SUB", "DUB").
  final String languageType;

  /// The player/embed URL.
  final String playerUrl;

  const VideoServerDto({
    required this.name,
    required this.languageType,
    required this.playerUrl,
  });
}
