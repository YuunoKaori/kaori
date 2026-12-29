import 'dart:convert';

/// Extracts embedded SvelteKit data from HTML pages.
///
/// AnimeAV1 is a SvelteKit app that embeds structured JSON data
/// in script blocks as part of the server-side rendering. This class
/// extracts that data, which is far more reliable than parsing HTML.
class SvelteKitDataExtractor {
  /// Extracts the SvelteKit page data from the HTML.
  ///
  /// The data is embedded in the `__sveltekit_*` script block as part of
  /// `kit.start(app, element, { node_ids: [...], data: [...] })`.
  ///
  /// Returns the list of data entries from the `data` array, or null if
  /// extraction fails.
  static List<dynamic>? extractPageData(String html) {
    // Look for the data array in the SvelteKit bootstrap script.
    // Pattern: data: [null, {...}, {...}]
    // The data array contains one entry per layout/page node.
    final dataMatch = RegExp(
      r'data:\s*\[(.*)\]\s*,?\s*\n?\s*form',
      dotAll: true,
    ).firstMatch(html);

    if (dataMatch == null) {
      // Try alternative pattern without 'form' at the end
      return _extractDataAlternative(html);
    }

    final rawData = dataMatch.group(1);
    if (rawData == null) return null;

    return _parseDataArray(rawData);
  }

  /// Alternative extraction when the primary pattern doesn't match.
  static List<dynamic>? _extractDataAlternative(String html) {
    // Look for the pattern: data: [null,{type:"data",data:{...
    final match = RegExp(
      r'data:\s*\[(.+?)\]\s*\}',
      dotAll: true,
    ).firstMatch(html);

    if (match == null) return null;

    final rawData = match.group(1);
    if (rawData == null) return null;

    return _parseDataArray(rawData);
  }

  /// Parses the raw data array string into a list of dynamic objects.
  static List<dynamic>? _parseDataArray(String rawData) {
    try {
      final jsonString = '[$rawData]';
      return jsonDecode(jsonString) as List<dynamic>;
    } catch (_) {
      // The data might not be valid JSON directly (SvelteKit uses a custom
      // serialization). Try to extract individual data objects.
      return _extractDataObjects(rawData);
    }
  }

  /// Extracts individual data objects from the raw string.
  /// Handles the SvelteKit format: {type:"data",data:{...},uses:{...}}
  static List<dynamic>? _extractDataObjects(String rawData) {
    final results = <dynamic>[];

    // Find each {type:"data",data:{...}} block
    final objectPattern = RegExp(
      r'\{type:"data",data:(\{.+?\})\s*(?:,uses:\{[^}]*\})?\}',
      dotAll: true,
    );

    for (final match in objectPattern.allMatches(rawData)) {
      final dataJson = match.group(1);
      if (dataJson != null) {
        try {
          results.add(jsonDecode(dataJson));
        } catch (_) {
          // Skip malformed entries
        }
      }
    }

    return results.isEmpty ? null : results;
  }

  /// Extracts the media (anime) data specifically from an episode or detail page.
  ///
  /// Looks for the `media:{...}` pattern in the embedded data.
  static Map<String, dynamic>? extractMediaData(String html) {
    // The media data is embedded as: media:{id:197,...}
    // within the SvelteKit data block.
    // First try to find it as part of a proper JSON structure.
    final dataList = extractPageData(html);
    if (dataList != null) {
      for (final entry in dataList) {
        if (entry is Map<String, dynamic>) {
          if (entry.containsKey('media')) {
            return entry['media'] as Map<String, dynamic>?;
          }
          // Check nested data
          if (entry.containsKey('data') && entry['data'] is Map) {
            final data = entry['data'] as Map<String, dynamic>;
            if (data.containsKey('media')) {
              return data['media'] as Map<String, dynamic>?;
            }
          }
        }
      }
    }

    // Fallback: extract directly from the raw script content
    return _extractMediaFromScript(html);
  }

  /// Direct extraction of media data from script content.
  static Map<String, dynamic>? _extractMediaFromScript(String html) {
    // Find the script that contains __sveltekit
    final scriptMatch = RegExp(
      r'__sveltekit_\w+\s*=\s*\{[^}]*\};\s*.*?data:\s*\[',
      dotAll: true,
    ).firstMatch(html);

    if (scriptMatch == null) return null;

    // Find the media JSON block
    final mediaMatch = RegExp(
      r'media:\{(.*?)\}(?:,episode|\})',
      dotAll: true,
    ).firstMatch(html);

    if (mediaMatch == null) return null;

    try {
      final mediaJson = '{${mediaMatch.group(1)}}';
      return jsonDecode(mediaJson) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Extracts environment variables from the SvelteKit bootstrap.
  static Map<String, String>? extractEnv(String html) {
    final envMatch = RegExp(
      r'env:\s*(\{[^}]+\})',
    ).firstMatch(html);

    if (envMatch == null) return null;

    try {
      final envJson = envMatch.group(1)!;
      final map = jsonDecode(envJson) as Map<String, dynamic>;
      return map.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return null;
    }
  }
}
