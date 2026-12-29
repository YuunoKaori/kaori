class CategoryDto {
  final int id;
  final String name;
  final String slug;

  const CategoryDto({
    required this.id,
    required this.name,
    required this.slug,
  });

  factory CategoryDto.fromJson(Map<String, dynamic> json) {
    return CategoryDto(
      id: (json['id'] as num).toInt(),
      name: json['name'] as String,
      slug: json['slug'] as String,
    );
  }
}
