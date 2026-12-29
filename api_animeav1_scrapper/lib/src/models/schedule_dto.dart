/// A single anime entry in the schedule.
class ScheduleAnimeDto {
  final String title;
  final String slug;
  final String? coverUrl;

  /// Air time in 12-hour format ("04:57 am") derived from the release time
  /// of the latest episode, in the viewer's local timezone (same rule the
  /// site uses).
  final String? time;

  /// 'Emitido' when the latest episode came out today, 'Próximo' otherwise.
  final String? status;

  final int? episodeNumber;

  const ScheduleAnimeDto({
    required this.title,
    required this.slug,
    this.coverUrl,
    this.time,
    this.status,
    this.episodeNumber,
  });
}

/// A day in the schedule.
class ScheduleDayDto {
  final String dayName;
  final List<ScheduleAnimeDto> animes;

  const ScheduleDayDto({
    required this.dayName,
    this.animes = const [],
  });
}

/// Full weekly schedule.
class ScheduleDto {
  final List<ScheduleDayDto> days;

  const ScheduleDto({this.days = const []});
}
