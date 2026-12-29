import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

import '../models/schedule_dto.dart';

/// Parses the schedule/horario page.
///
/// The site is a SvelteKit SPA: the initial HTML renders an empty grid and
/// the real data ships as a devalue-encoded JSON payload at
/// `/horario/__data.json`. Parsing that payload (see [_parseFromJson]) is
/// the primary path; the old HTML-based fallback ([_parseFromHtml]) is kept
/// in case the endpoint ever disappears.
class ScheduleParser {
  static const List<String> _dayNames = [
    'Lunes',
    'Martes',
    'Miércoles',
    'Jueves',
    'Viernes',
    'Sábado',
    'Domingo',
  ];

  /// Parses either the `__data.json` payload or the page HTML.
  static ScheduleDto parse(String content) {
    if (content.trimLeft().startsWith('{')) {
      return _parseFromJson(content);
    }
    return _parseFromHtml(content);
  }

  /// Parses the SvelteKit devalue payload.
  ///
  /// Layout: nodes[i].data = [{"media":k}, <list of entry indexes>, ...pool].
  /// Every object value inside the pool is an index into the pool itself.
  static ScheduleDto _parseFromJson(String jsonText) {
    try {
      final root = jsonDecode(jsonText) as Map<String, dynamic>;
      final nodes = root['nodes'];
      if (nodes is! List) return const ScheduleDto();

      List<dynamic>? pool;
      int? listIndex;
      for (final node in nodes) {
        if (node is! Map<String, dynamic>) continue;
        final nodeData = node['data'];
        if (nodeData is! List || nodeData.isEmpty) continue;
        final marker = nodeData.first;
        if (marker is Map<String, dynamic> && marker['media'] is int) {
          pool = nodeData;
          listIndex = marker['media'] as int;
          break;
        }
      }
      if (pool == null || listIndex == null) return const ScheduleDto();

      dynamic resolve(Object? value) =>
          value is int && value >= 0 && value < pool!.length ? pool[value] : value;

      final list = pool[listIndex];
      if (list is! List) return const ScheduleDto();

      final byDay = <String, List<ScheduleAnimeDto>>{};
      for (final index in list) {
        if (index is! int || index >= pool.length) continue;
        final entry = pool[index];
        if (entry is! Map<String, dynamic>) continue;

        final title = resolve(entry['title']);
        final slug = resolve(entry['slug']);
        final startDate = resolve(entry['startDate']);
        if (title is! String || slug is! String || startDate is! String) {
          continue;
        }

        final id = resolve(entry['id']);
        final latestEpisode = resolve(entry['latestEpisode']);
        int? episodeNumber;
        String? createdAt;
        if (latestEpisode is Map<String, dynamic>) {
          final number = resolve(latestEpisode['number']);
          if (number is int) episodeNumber = number;
          final created = resolve(latestEpisode['createdAt']);
          if (created is String) createdAt = created;
        }

        final day = _weekdayName(DateTime.tryParse(startDate));
        if (day == null) continue;

        // The site renders the badge ("Emitido - 04:57 am" / "11:37 am")
        // from the release time of the latest episode converted to the
        // viewer's timezone; mirror that rule.
        final airing = _airTime(createdAt);

        byDay.putIfAbsent(day, () => []).add(ScheduleAnimeDto(
              title: title,
              slug: slug,
              coverUrl: id is int
                  ? 'https://cdn.animeav1.com/covers/$id.jpg'
                  : null,
              time: airing?.$1,
              status: airing?.$2,
              episodeNumber: episodeNumber,
            ));
      }

      final days = [
        for (final name in _dayNames)
          if (byDay[name] != null)
            ScheduleDayDto(dayName: name, animes: byDay[name]!),
      ];
      return ScheduleDto(days: days);
    } catch (_) {
      return const ScheduleDto();
    }
  }

  /// Parses the schedule page HTML (fallback path).
  static ScheduleDto _parseFromHtml(String htmlContent) {
    final document = html_parser.parse(htmlContent);
    final days = <ScheduleDayDto>[];

    // The schedule page has sections per day, each with anime entries.
    // Look for day headers and their corresponding anime lists.
    final sections = document.querySelectorAll('section');

    for (final section in sections) {
      final dayHeader = section.querySelector('h2, h3');
      if (dayHeader == null) continue;

      final dayName = dayHeader.text.trim();
      if (dayName.isEmpty) continue;

      // Skip non-day sections
      if (!_isDayName(dayName)) continue;

      final dayAnimes = <ScheduleAnimeDto>[];

      final articles = section.querySelectorAll('article');
      for (final article in articles) {
        final linkEl = article.querySelector('a[href*="/media/"]');
        if (linkEl == null) continue;

        final href = linkEl.attributes['href'] ?? '';
        final slug = href.replaceFirst('/media/', '');

        final titleEl = article.querySelector('h3, div.font-bold');
        final title = titleEl?.text.trim() ?? '';

        final coverImg = article.querySelector('img');
        final coverUrl = coverImg?.attributes['src'];

        if (title.isNotEmpty) {
          dayAnimes.add(ScheduleAnimeDto(
            title: title,
            slug: slug,
            coverUrl: coverUrl,
          ));
        }
      }

      if (dayAnimes.isNotEmpty) {
        days.add(ScheduleDayDto(
          dayName: dayName,
          animes: dayAnimes,
        ));
      }
    }

    return ScheduleDto(days: days);
  }

  /// Maps a [DateTime] to the Spanish weekday name, or null if [date] is null.
  static String? _weekdayName(DateTime? date) {
    if (date == null) return null;
    // DateTime.weekday: 1 = Monday ... 7 = Sunday.
    return _dayNames[date.weekday - 1];
  }

  /// Converts an ISO release timestamp into (time, status) in the viewer's
  /// local timezone. The status is 'Emitido' when the episode came out
  /// today, 'Próximo' otherwise.
  static (String, String)? _airTime(String? createdAt) {
    if (createdAt == null) return null;
    final date = DateTime.tryParse(createdAt)?.toLocal();
    if (date == null) return null;
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour < 12 ? 'am' : 'pm';
    final now = DateTime.now();
    final isToday = date.year == now.year &&
        date.month == now.month &&
        date.day == now.day;
    return ('$hour:$minute $period', isToday ? 'Emitido' : 'Próximo');
  }

  static bool _isDayName(String text) {
    final lower = text.toLowerCase();
    return lower.contains('lunes') ||
        lower.contains('martes') ||
        lower.contains('miércoles') ||
        lower.contains('miercoles') ||
        lower.contains('jueves') ||
        lower.contains('viernes') ||
        lower.contains('sábado') ||
        lower.contains('sabado') ||
        lower.contains('domingo') ||
        lower.contains('monday') ||
        lower.contains('tuesday') ||
        lower.contains('wednesday') ||
        lower.contains('thursday') ||
        lower.contains('friday') ||
        lower.contains('saturday') ||
        lower.contains('sunday');
  }
}
