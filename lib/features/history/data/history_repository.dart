import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aniku/core/account/profile_service.dart';

/// A watched episode recorded in the watch history.
class HistoryEntry {
  final String animeSlug;
  final String animeTitle;
  final String? coverUrl;
  final int episodeNumber;
  final DateTime watchedAt;

  const HistoryEntry({
    required this.animeSlug,
    required this.animeTitle,
    required this.episodeNumber,
    required this.watchedAt,
    this.coverUrl,
  });

  String get key => '$animeSlug:$episodeNumber';

  Map<String, dynamic> toJson() => {
    'animeSlug': animeSlug,
    'animeTitle': animeTitle,
    'coverUrl': coverUrl,
    'episodeNumber': episodeNumber,
    'watchedAt': watchedAt.toIso8601String(),
  };

  factory HistoryEntry.fromJson(Map<String, dynamic> json) {
    return HistoryEntry(
      animeSlug: json['animeSlug'] as String,
      animeTitle: json['animeTitle'] as String,
      coverUrl: json['coverUrl'] as String?,
      episodeNumber: json['episodeNumber'] as int,
      watchedAt:
          DateTime.tryParse(json['watchedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// Persists the watched-episode history in shared_preferences.
///
/// A [ChangeNotifier]: pages (anime details, player, history) listen so the
/// "watched" checks and the history list stay in sync without reloads.
class HistoryRepository extends ChangeNotifier {
  HistoryRepository._();

  static final HistoryRepository instance = HistoryRepository._();

  static const _prefsKey = 'watch_history_v1';

  List<HistoryEntry> _entries = [];
  bool _loaded = false;
  String _loadedProfileId = '';

  /// Per-profile history: cuenta0 keeps the ORIGINAL key (existing
  /// watched marks preserved untouched); every other profile gets
  /// its own bucket keyed by its unique id
  /// (`watch_history_v1_<id>` — for the dev-era 'cuenta1' profile
  /// this is the same key the slot scheme used).
  String get _activeProfileId => ProfileService.instance.loaded
      ? (ProfileService.instance.activeProfile?.id ?? 'cuenta0')
      : 'cuenta0';

  String _keyFor(String profileId) =>
      profileId == 'cuenta0' ? _prefsKey : '${_prefsKey}_$profileId';

  /// Merges [fromProfileId]'s bucket into [toProfileId]'s (newest
  /// watch wins per episode) and removes the source bucket. Used
  /// when a guest profile links an account that already exists.
  Future<void> mergeBucketInto(String fromProfileId, String toProfileId) async {
    if (fromProfileId == toProfileId) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      List<HistoryEntry> read(String pid) {
        final raw = prefs.getString(_keyFor(pid));
        if (raw == null || raw.isEmpty) return [];
        final decoded = jsonDecode(raw) as List<dynamic>;
        return decoded
            .map((e) => HistoryEntry.fromJson(e as Map<String, dynamic>))
            .where((e) => e.episodeNumber > 0 && e.animeSlug.isNotEmpty)
            .toList();
      }

      final byKey = <String, HistoryEntry>{};
      for (final e in [...read(fromProfileId), ...read(toProfileId)]) {
        final cur = byKey[e.key];
        if (cur == null || e.watchedAt.isAfter(cur.watchedAt)) {
          byKey[e.key] = e;
        }
      }
      final merged = byKey.values.toList()
        ..sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
      await prefs.setString(
        _keyFor(toProfileId),
        jsonEncode(merged.map((e) => e.toJson()).toList()),
      );
      await prefs.remove(_keyFor(fromProfileId));
      if (_loadedProfileId == toProfileId) {
        _entries = merged;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Drops the in-memory history and reloads the ACTIVE profile's
  /// bucket (called after a profile switch at startup).
  Future<void> reloadForActiveProfile() async {
    _loaded = false;
    _loadedProfileId = '';
    _entries = [];
    await ensureLoaded();
    notifyListeners();
  }

  Future<void> ensureLoaded() async {
    final profileId = _activeProfileId;
    if (_loaded && _loadedProfileId == profileId) return;
    _loaded = true;
    _loadedProfileId = profileId;
    _entries = [];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyFor(profileId));
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        _entries =
            decoded
                .map((e) => HistoryEntry.fromJson(e as Map<String, dynamic>))
                .where((e) => e.episodeNumber > 0 && e.animeSlug.isNotEmpty)
                .toList()
              ..sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
        // First run after the mirror existed: create historial.json
        // from the preserved prefs history right away.
        unawaited(_mirrorToFile(profileId));
        return;
      }
      // No prefs bucket yet (fresh install / restored folder):
      // recover from the visible historial.json backup if present.
      await _loadFromFile(profileId);
    } catch (_) {
      _entries = [];
    }
  }

  /// `Kaori/Cuenta(<id>)/listas/historial.json` — the human-readable
  /// mirror of this profile's history, next to its list files.
  Future<File?> _historialFile(String profileId) async {
    final dir = ProfileService.listasDirForId(profileId);
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}historial.json');
  }

  Future<void> _loadFromFile(String profileId) async {
    final file = await _historialFile(profileId);
    if (file == null || !await file.exists()) return;
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! List) return;
    _entries =
        decoded
            .whereType<Map>()
            .map((e) => HistoryEntry.fromJson(e.cast<String, dynamic>()))
            .where((e) => e.episodeNumber > 0 && e.animeSlug.isNotEmpty)
            .toList()
          ..sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
  }

  bool isWatched(String animeSlug, int episodeNumber) {
    if (!_loaded) return false;
    return _entries.any(
      (e) => e.animeSlug == animeSlug && e.episodeNumber == episodeNumber,
    );
  }

  /// Most recently watched first.
  List<HistoryEntry> get entries => List.unmodifiable(_entries);

  /// History grouped per anime, each group sorted with the newest episode
  /// first, anime groups ordered by their latest watch.
  List<
    ({String slug, String title, String? coverUrl, List<HistoryEntry> episodes})
  >
  get groupedByAnime {
    final groups = <String, List<HistoryEntry>>{};
    for (final entry in _entries) {
      groups.putIfAbsent(entry.animeSlug, () => []).add(entry);
    }
    final result = groups.values.map((list) {
      list.sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
      final first = list.first;
      return (
        slug: first.animeSlug,
        title: first.animeTitle,
        coverUrl: first.coverUrl,
        episodes: List<HistoryEntry>.unmodifiable(list),
      );
    }).toList();
    result.sort((a, b) {
      return b.episodes.first.watchedAt.compareTo(a.episodes.first.watchedAt);
    });
    return result;
  }

  Future<void> markWatched({
    required String animeSlug,
    required String animeTitle,
    required int episodeNumber,
    String? coverUrl,
  }) async {
    await ensureLoaded();
    final entry = HistoryEntry(
      animeSlug: animeSlug,
      animeTitle: animeTitle,
      coverUrl: coverUrl,
      episodeNumber: episodeNumber,
      watchedAt: DateTime.now(),
    );
    final index = _entries.indexWhere((e) => e.key == entry.key);
    if (index >= 0) {
      _entries[index] = entry;
    } else {
      _entries.insert(0, entry);
    }
    notifyListeners();
    await _persist();
  }

  /// Removes a single watched episode (un-marks it).
  Future<void> removeEpisode(String animeSlug, int episodeNumber) async {
    await ensureLoaded();
    final before = _entries.length;
    _entries.removeWhere(
      (e) => e.animeSlug == animeSlug && e.episodeNumber == episodeNumber,
    );
    if (_entries.length != before) {
      notifyListeners();
      await _persist();
    }
  }

  Future<void> removeAnime(String animeSlug) async {
    await ensureLoaded();
    final before = _entries.length;
    _entries.removeWhere((e) => e.animeSlug == animeSlug);
    if (_entries.length != before) {
      notifyListeners();
      await _persist();
    }
  }

  /// Replaces the whole history (used by backup import in Ajustes).
  Future<void> replaceAll(List<HistoryEntry> entries) async {
    await ensureLoaded();
    _entries =
        entries
            .where((e) => e.episodeNumber > 0 && e.animeSlug.isNotEmpty)
            .toList()
          ..sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
    notifyListeners();
    await _persist();
  }

  Future<void> clearAll() async {
    await ensureLoaded();
    if (_entries.isEmpty) return;
    _entries = [];
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    final profileId = _loadedProfileId.isNotEmpty
        ? _loadedProfileId
        : _activeProfileId;
    final encoded = jsonEncode(_entries.map((e) => e.toJson()).toList());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFor(profileId), encoded);
    await _mirrorToFile(profileId);
  }

  /// Writes the visible historial.json mirror (best effort: folder
  /// access may be denied, prefs remain the primary store; the
  /// existing history itself is never modified by mirroring).
  Future<void> _mirrorToFile(String profileId) async {
    try {
      final file = await _historialFile(profileId);
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent(
          '  ',
        ).convert(_entries.map((e) => e.toJson()).toList()),
        flush: true,
      );
    } catch (_) {}
  }
}
