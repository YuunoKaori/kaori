class EpisodeDto {
  final int id;
  final int number;

  const EpisodeDto({
    required this.id,
    required this.number,
  });

  factory EpisodeDto.fromJson(Map<String, dynamic> json) {
    return EpisodeDto(
      id: (json['id'] as num).toInt(),
      number: (json['number'] as num).toInt(),
    );
  }
}
