// ignore_for_file: avoid_print
import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';

/// Quick end-to-end check for the HLS and UPNShare extractors.
/// Run with: dart run tool/verify_extractors.dart
Future<void> main() async {
  final api = AnimeAV1Api();

  const slug = 'hell-mode-yarikomizuki-no-gamer-wa-hai-settei-no-isekai-de-musou-suru-2nd-season';
  const episode = 6;

  print('=== Fetching episode servers for $slug/$episode ===');
  final result = await api.getEpisodeServers(slug, episode);
  for (final s in result.servers) {
    print('  ${s.languageType} ${s.name} -> ${s.playerUrl}');
  }

  for (final s in result.servers) {
    if (s.name.toUpperCase() == 'MP4UPLOAD') continue; // already working
    print('\n=== Extracting from ${s.name} ===');
    final url = await api.extractVideoUrl(s.playerUrl, s.name);
    print('  Result: ${url ?? 'FAILED'}');
  }

  api.dispose();
  print('\nDone.');
}
