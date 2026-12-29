/// Episode domain entity.
class Episode {
  final int id;
  final int number;
  final String? screenshotUrl;

  const Episode({required this.id, required this.number, this.screenshotUrl});
}
