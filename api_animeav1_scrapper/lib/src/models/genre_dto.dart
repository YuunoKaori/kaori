class GenreDto {
  final int id;
  final String name;
  final String slug;
  final int? malId;

  const GenreDto({
    required this.id,
    required this.name,
    required this.slug,
    this.malId,
  });

  factory GenreDto.fromJson(Map<String, dynamic> json) {
    return GenreDto(
      id: (json['id'] as num).toInt(),
      name: json['name'] as String,
      slug: json['slug'] as String,
      malId: (json['malId'] as num?)?.toInt(),
    );
  }
}
