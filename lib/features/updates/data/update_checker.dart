import 'dart:convert';
import 'dart:io';

import 'package:aniku/core/config/app_config.dart';

/// A downloadable asset of a GitHub release.
class ReleaseAsset {
  final String name;
  final String downloadUrl;
  final int sizeBytes;

  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
  });
}

/// The latest GitHub release of the app.
class UpdateInfo {
  final String version;
  final String? title;
  final String? notes;
  final DateTime? publishedAt;
  final List<ReleaseAsset> assets;

  const UpdateInfo({
    required this.version,
    this.title,
    this.notes,
    this.publishedAt,
    this.assets = const [],
  });

  /// Whether [version] is newer than the [current] semver string.
  bool isNewerThan(String current) => _compareVersions(version, current) > 0;

  /// The asset for a platform (by extension), or null.
  ReleaseAsset? assetFor(String extension) {
    for (final a in assets) {
      if (a.name.toLowerCase().endsWith(extension.toLowerCase())) return a;
    }
    return null;
  }
}

/// Checks "Buscar actualizaciones" against the GitHub releases of
/// AppConfig.githubOwner/githubRepo (public API, no token needed for public
/// repos). Returns null when there is no release or the request failed.
class UpdateChecker {
  static const String _apiBase = 'https://api.github.com/repos';

  Future<UpdateInfo?> checkLatest() async {
    final url =
        '$_apiBase/'
        '${Uri.encodeComponent(AppConfig.githubOwner)}/'
        '${Uri.encodeComponent(AppConfig.githubRepo)}/releases/latest';
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set('User-Agent', 'aniku-update-checker');
        request.headers.set('Accept', 'application/vnd.github+json');
        final response = await request.close();
        if (response.statusCode != 200) return null;
        final body = await response.transform(utf8.decoder).join();
        return _parseRelease(jsonDecode(body) as Map<String, dynamic>);
      } finally {
        client.close();
      }
    } catch (_) {
      return null;
    }
  }

  /// All published releases (newest first), used by "Versiones anteriores"
  /// so the user can go back to an older build. Empty on failure.
  Future<List<UpdateInfo>> checkAll() async {
    final url =
        '$_apiBase/'
        '${Uri.encodeComponent(AppConfig.githubOwner)}/'
        '${Uri.encodeComponent(AppConfig.githubRepo)}/releases?per_page=30';
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set('User-Agent', 'aniku-update-checker');
        request.headers.set('Accept', 'application/vnd.github+json');
        final response = await request.close();
        if (response.statusCode != 200) return const [];
        final body = await response.transform(utf8.decoder).join();
        return [
          for (final r in (jsonDecode(body) as List? ?? []))
            if (r is Map<String, dynamic>) _parseRelease(r),
        ];
      } finally {
        client.close();
      }
    } catch (_) {
      return const [];
    }
  }

  UpdateInfo _parseRelease(Map<String, dynamic> json) {
    return UpdateInfo(
      version: (json['tag_name'] as String? ?? '').replaceFirst('v', ''),
      title: json['name'] as String?,
      notes: json['body'] as String?,
      publishedAt: DateTime.tryParse(json['published_at'] as String? ?? ''),
      assets: [
        for (final a in (json['assets'] as List? ?? []))
          if (a is Map<String, dynamic>)
            ReleaseAsset(
              name: a['name'] as String? ?? '',
              downloadUrl: a['browser_download_url'] as String? ?? '',
              sizeBytes: (a['size'] as num?)?.toInt() ?? 0,
            ),
      ],
    );
  }
}

/// Returns > 0 when a > b, 0 when equal, < 0 when a < b (3-part semver;
/// extra parts or missing parts are treated as 0).
int _compareVersions(String a, String b) {
  final ap = a.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final bp = b.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  while (ap.length < 3) {
    ap.add(0);
  }
  while (bp.length < 3) {
    bp.add(0);
  }
  for (var i = 0; i < 3; i++) {
    if (ap[i] != bp[i]) return ap[i] - bp[i];
  }
  return 0;
}
