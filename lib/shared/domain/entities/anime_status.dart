/// Represents the status of an anime.
enum AnimeStatus {
  unknown,
  finished,
  airing,
  upcoming;

  static AnimeStatus fromInt(int value) {
    switch (value) {
      case 1:
        return AnimeStatus.finished;
      case 2:
        return AnimeStatus.airing;
      case 3:
        return AnimeStatus.upcoming;
      default:
        return AnimeStatus.unknown;
    }
  }

  String get displayName {
    switch (this) {
      case AnimeStatus.finished:
        return 'Finalizado';
      case AnimeStatus.airing:
        return 'En emisión';
      case AnimeStatus.upcoming:
        return 'Próximamente';
      case AnimeStatus.unknown:
        return 'Desconocido';
    }
  }
}
