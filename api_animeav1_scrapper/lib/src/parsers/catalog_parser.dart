import 'package:html/parser.dart' as html_parser;

import '../models/catalog_page_dto.dart';

/// Parses the catalog/directory page.
class CatalogParser {
  /// Parses the catalog page HTML.
  static CatalogPageDto parse(String htmlContent) {
    final document = html_parser.parse(htmlContent);
    final animes = <CatalogAnimeDto>[];

    // Pagination metadata from the embedded SvelteKit data payload.
    // The mobile layout omits the visible counter and pagination links,
    // so the payload is the reliable source on every viewport.
    final paginationMatch = RegExp(
      r'pagination:\{currentPage:(\d+),recordsPerPage:\d+,totalPages:(\d+),totalRecords:(\d+)\}',
    ).firstMatch(htmlContent);
    final payloadCurrentPage = int.tryParse(paginationMatch?.group(1) ?? '');
    final payloadTotalPages = int.tryParse(paginationMatch?.group(2) ?? '');
    final payloadTotalRecords = int.tryParse(paginationMatch?.group(3) ?? '');

    // Extract total results (desktop counter, payload as fallback)
    final resultsSpan = document.querySelector('span.font-bold');
    final totalResults =
        int.tryParse(resultsSpan?.text.trim() ?? '') ??
        payloadTotalRecords ??
        0;

    // Parse anime cards from the grid
    // Each anime is an article.group/item with a poster cover
    final articles = document.querySelectorAll('section article.group\\/item');

    for (final article in articles) {
      final linkEl = article.querySelector('a[href*="/media/"]');
      if (linkEl == null) continue;

      final href = linkEl.attributes['href'] ?? '';
      final slug = href.replaceFirst('/media/', '');

      // Extract title
      final titleEl = article.querySelector('h3');
      final title = titleEl?.text.trim() ?? '';

      // Extract cover image
      final coverImg = article.querySelector('figure img');
      final coverUrl = coverImg?.attributes['src'];

      // Extract type badge
      final typeEl = article.querySelector(
        'div.rounded.bg-line span, div.rounded.bg-line',
      );
      // Fallback: look for the type text in the badge
      String? type;
      final typeBadge = article.querySelector('div.bg-line');
      if (typeBadge != null) {
        type = typeBadge.text.trim();
      }
      if (type == null || type.isEmpty) {
        type = typeEl?.text.trim();
      }

      // Extract synopsis from hover overlay (desktop only)
      final synopsisEl = article.querySelector('p.line-clamp-6');
      final synopsis = synopsisEl?.text.trim();

      // Status badge: only short badge/span texts can be a status (scanning
      // the whole card text would match words inside the synopsis).
      String? status;
      for (final el in article.querySelectorAll('span, div')) {
        final text = el.text.trim().toLowerCase();
        if (text.length > 24) continue;
        if (text == 'en emisión' || text == 'en emision') {
          status = 'En emisión';
          break;
        }
        if (text == 'finalizado') {
          status = 'Finalizado';
          break;
        }
        if (text == 'próximamente' || text == 'proximamente') {
          status = 'Próximamente';
          break;
        }
      }

      if (title.isNotEmpty) {
        animes.add(
          CatalogAnimeDto(
            title: title,
            slug: slug,
            type: type,
            status: status,
            coverUrl: coverUrl,
            synopsis: synopsis,
          ),
        );
      }
    }

    // Determine current page (URL param, payload as fallback)
    int currentPage = 1;
    final pageParam = RegExp(r'page=(\d+)').firstMatch(htmlContent);
    if (pageParam != null) {
      currentPage = int.tryParse(pageParam.group(1) ?? '') ?? 1;
    } else if (payloadCurrentPage != null) {
      currentPage = payloadCurrentPage;
    }

    // Pagination: desktop next link, payload totalPages as fallback
    final hasNextLink =
        document.querySelector('a[aria-label="Siguiente"]') != null;
    final hasNextByPages =
        payloadTotalPages != null && currentPage < payloadTotalPages;
    final hasNextPage = hasNextLink || hasNextByPages;

    return CatalogPageDto(
      animes: animes,
      totalResults: totalResults,
      currentPage: currentPage,
      hasNextPage: hasNextPage,
    );
  }
}
