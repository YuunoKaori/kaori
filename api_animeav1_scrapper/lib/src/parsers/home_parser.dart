import 'package:html/parser.dart' as html_parser;

import '../models/featured_anime_dto.dart';
import '../models/home_page_dto.dart';
import '../models/latest_episode_dto.dart';

/// Parses the homepage HTML to extract featured anime and latest episodes.
class HomeParser {
  /// Parses the homepage HTML.
  static HomePageDto parse(String htmlContent) {
    final document = html_parser.parse(htmlContent);
    final featured = <FeaturedAnimeDto>[];
    final latestEpisodes = <LatestEpisodeDto>[];

    // Parse featured anime from the carousel
    // Each featured anime is in an <article> inside the carousel div
    final carouselArticles = document.querySelectorAll(
      'div.overflow-hidden > div.flex > article',
    );

    for (final article in carouselArticles) {
      final titleEl = article.querySelector('h1');
      final linkEl = article.querySelector('a[href^="/media/"]');

      if (titleEl == null || linkEl == null) continue;

      final href = linkEl.attributes['href'] ?? '';
      final slug = href.replaceFirst('/media/', '');

      // Extract metadata spans
      final metaSpans = article.querySelectorAll(
        'div.flex.flex-wrap.items-center.gap-2.text-sm > span',
      );
      String? type;
      String? year;
      String? status;
      for (final span in metaSpans) {
        final text = span.text.trim();
        if (text == '•') continue;
        if (text.contains('emisión') || text.contains('Finalizado')) {
          status = text;
        } else if (RegExp(r'^\d{4}$').hasMatch(text)) {
          year = text;
        } else {
          type ??= text;
        }
      }

      // Extract genres
      final genreLinks = article.querySelectorAll('a[href*="genre="]');
      final genres = genreLinks.map((g) => g.text.trim()).toList();

      // Extract synopsis
      final synopsisEl = article.querySelector('div.entry');
      final synopsis = synopsisEl?.text.trim();

      // Extract backdrop
      final backdropImg = article.querySelector('img[src*="backdrops"]');
      final backdropUrl = backdropImg?.attributes['src'];

      featured.add(FeaturedAnimeDto(
        title: titleEl.text.trim(),
        slug: slug,
        type: type,
        year: year,
        status: status,
        synopsis: synopsis,
        genres: genres,
        backdropUrl: backdropUrl,
      ));
    }

    // Parse latest episodes grid
    // Episodes are in article elements inside the "Episodios" section
    final episodesSection = document.querySelectorAll(
      'section article.group\\/item',
    );

    for (final article in episodesSection) {
      final linkEl = article.querySelector('a[href*="/media/"]');
      if (linkEl == null) continue;

      final href = linkEl.attributes['href'] ?? '';
      // URL pattern: /media/{slug}/{episode_number}
      final parts = href.split('/');
      if (parts.length < 4) continue;

      final episodeNumber = int.tryParse(parts.last);
      if (episodeNumber == null) continue;

      // slug is everything between /media/ and the last segment
      final slug = parts.sublist(2, parts.length - 1).join('/');

      // Extract title
      final titleEl = article.querySelector(
        'header div.font-bold.uppercase, header div.text-2xs',
      );
      final title = titleEl?.text.trim() ?? '';

      // Extract thumbnail
      final thumbnailImg = article.querySelector('figure img');
      final thumbnailUrl = thumbnailImg?.attributes['src'];

      // Extract time ago
      final timeEl = article.querySelector('span.absolute.inset-0');
      final timeAgo = timeEl?.text.trim();

      // Extract comment count
      final commentEl = article.querySelector(
        'span[class*="ic-message-text"]',
      );
      final commentText = commentEl?.text.trim();
      final commentCount = int.tryParse(commentText ?? '');

      latestEpisodes.add(LatestEpisodeDto(
        animeTitle: title,
        animeSlug: slug,
        episodeNumber: episodeNumber,
        thumbnailUrl: thumbnailUrl,
        timeAgo: timeAgo,
        commentCount: commentCount,
      ));
    }

    return HomePageDto(
      featured: featured,
      latestEpisodes: latestEpisodes,
    );
  }
}
