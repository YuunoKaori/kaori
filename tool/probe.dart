import 'package:api_animeav1_scrapper/api_animeav1_scrapper.dart';

Future<void> main() async {
  final api = AnimeAV1Api();
  var fails = 0;
  for (final slug in [
    'sword-art-online-ii',
    'one-piece',
    'mushoku-tensei-iii-isekai-ittara-honki-dasu',
    'naruto',
    'sakamoto-days',
    'kimetsu-no-yaiba',
  ]) {
    try {
      final d = await api.getAnimeDetails(slug);
      if (d == null) {
        fails++;
        print('$slug -> NULL');
      } else {
        print('$slug -> ${d.anime.title} (${d.anime.episodes.length} ep, trailer=${d.anime.trailer})');
      }
    } catch (e) {
      fails++;
      print('$slug -> EXCEPTION: $e');
    }
  }
  print('\nfailures: $fails');
  api.dispose();
}
