import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:path_provider/path_provider.dart';

import 'package:aniku/core/account/profile_service.dart';
import 'package:aniku/shared/domain/entities/anime.dart';
import 'package:aniku/shared/domain/entities/anime_category.dart';
import 'package:aniku/shared/domain/entities/anime_status.dart';
import 'package:aniku/shared/domain/entities/genre.dart';

/// Full anime sheet cached the first time an episode finishes
/// downloading (title, cover, banner, synopsis, genres, score, year,
/// type, status, season), so the detail page works offline showing
/// the downloaded episodes with their images.
class OfflineAnimeData {
  final String slug;
  final int animeId;
  final String title;
  final String coverUrl;
  final String backdropUrl;
  final String? synopsis;
  final List<String> genres;
  final double? score;
  final String? year;
  final String? typeLabel;
  final String? statusLabel;
  final String? season;
  final int episodesCount;

  const OfflineAnimeData({
    required this.slug,
    required this.animeId,
    required this.title,
    required this.coverUrl,
    required this.backdropUrl,
    this.synopsis,
    this.genres = const [],
    this.score,
    this.year,
    this.typeLabel,
    this.statusLabel,
    this.season,
    this.episodesCount = 0,
  });

  Anime toAnime() => Anime(
    id: animeId,
    title: title,
    synopsis: synopsis,
    coverUrl: coverUrl,
    backdropUrl: backdropUrl,
    genres: genres
        .map((n) => Genre(id: 0, name: n, slug: n.toLowerCase()))
        .toList(),
    status: switch (statusLabel) {
      'Finalizado' => AnimeStatus.finished,
      'En emisión' => AnimeStatus.airing,
      'Próximamente' => AnimeStatus.upcoming,
      _ => AnimeStatus.unknown,
    },
    category: typeLabel == null
        ? null
        : AnimeCategory(id: 0, name: typeLabel!, slug: ''),
    year: year,
    season: season,
    score: score,
    slug: slug,
    episodesCount: episodesCount,
  );

  Map<String, dynamic> toJson() => {
    'slug': slug,
    'animeId': animeId,
    'title': title,
    'coverUrl': coverUrl,
    'backdropUrl': backdropUrl,
    'synopsis': synopsis,
    'genres': genres,
    'score': score,
    'year': year,
    'typeLabel': typeLabel,
    'statusLabel': statusLabel,
    'season': season,
    'episodesCount': episodesCount,
  };

  factory OfflineAnimeData.fromJson(Map<String, dynamic> j) => OfflineAnimeData(
    slug: j['slug'] as String? ?? '',
    animeId: (j['animeId'] as num?)?.toInt() ?? 0,
    title: j['title'] as String? ?? '',
    coverUrl: j['coverUrl'] as String? ?? '',
    backdropUrl: j['backdropUrl'] as String? ?? '',
    synopsis: j['synopsis'] as String?,
    genres: (j['genres'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList(),
    score: (j['score'] as num?)?.toDouble(),
    year: j['year'] as String?,
    typeLabel: j['typeLabel'] as String?,
    statusLabel: j['statusLabel'] as String?,
    season: j['season'] as String?,
    episodesCount: (j['episodesCount'] as num?)?.toInt() ?? 0,
  );
}

class OfflineAnimeCache {
  OfflineAnimeCache._();
  static final OfflineAnimeCache instance = OfflineAnimeCache._();

  final Map<String, OfflineAnimeData> _cache = {};
  bool _loaded = false;
  Future<void>? _loadFuture;

  bool contains(String slug) => _cache.containsKey(slug);
  OfflineAnimeData? operator [](String slug) => _cache[slug];

  String get _profileId {
    final svc = ProfileService.instance;
    if (!svc.loaded) return 'cuenta0';
    return svc.activeProfile?.id ?? 'cuenta0';
  }

  /// Visible per-account file (`Kaori/Cuenta(<id>)/offline_animes.json`)
  /// so the cached sheets are inspectable/restorable like the lists;
  /// the legacy app-support file is read as a fallback (migration).
  Future<File> _file() async {
    final base = ProfileService.visibleKaoriBaseDir();
    if (base != null) {
      return File(
        '${base.path}${Platform.pathSeparator}Cuenta($_profileId)'
        '${Platform.pathSeparator}offline_animes.json',
      );
    }
    return _legacyFile();
  }

  Future<File> _legacyFile() async {
    final dir = await getApplicationSupportDirectory();
    final name = _profileId == 'cuenta0'
        ? 'kaori_offline_animes.json'
        : 'kaori_offline_animes_$_profileId.json';
    return File('${dir.path}/$name');
  }

  Future<void> load() => _loadFuture ??= _doLoad();

  Future<void> _doLoad() async {
    try {
      var file = await _file();
      if (!await file.exists()) {
        final legacy = await _legacyFile();
        if (await legacy.exists()) file = legacy;
      }
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is List) {
          for (final e in decoded.whereType<Map>()) {
            final data = OfflineAnimeData.fromJson(e.cast<String, dynamic>());
            if (data.slug.isNotEmpty) _cache[data.slug] = data;
          }
        }
      }
    } catch (_) {}
    _loaded = true;
  }

  Future<void> reloadForActiveProfile() async {
    _loaded = false;
    _loadFuture = null;
    _cache.clear();
    await load();
  }

  Future<void> put(Anime anime) async {
    await load();
    _cache[anime.slug] = OfflineAnimeData(
      slug: anime.slug,
      animeId: anime.id,
      title: anime.title,
      coverUrl: anime.coverUrl,
      backdropUrl: anime.backdropUrl,
      synopsis: anime.synopsis,
      genres: anime.genres.map((g) => g.name).toList(),
      score: anime.score,
      year: anime.year,
      typeLabel: anime.category?.name,
      statusLabel: anime.status.displayName,
      season: anime.season,
      episodesCount: anime.episodesCount,
    );
    await _save();
  }

  Future<void> _save() async {
    final encoded = jsonEncode(_cache.values.map((e) => e.toJson()).toList());
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(encoded, flush: true);
      debugPrint(
        'Kaori: offline anime cache saved (${_cache.length}) at ${file.path}',
      );
      return;
    } catch (e) {
      debugPrint('Kaori: offline cache visible save failed -> $e');
    }
    try {
      final legacy = await _legacyFile();
      await legacy.parent.create(recursive: true);
      await legacy.writeAsString(encoded, flush: true);
    } catch (_) {}
  }
}
