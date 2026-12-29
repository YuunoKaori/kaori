import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../core/account/profile_service.dart';

/// Per-anime language memory, persisted as JSON in the app support
/// folder (`kaori_anime_languages.json` — visible/recoverable on
/// Windows too, internal on Android):
///
/// ```json
/// {
///   "version": 1,
///   "animes": { "one-piece": "DUB", "frieren": "SUB" },
///   "globalLang": "DUB",
///   "dialogDismissed": false
/// }
/// ```
///
/// Resolution for an anime: explicit per-anime entry → globalLang
/// (the dialog's "apply to all with dub") → Ajustes preferred
/// language. Applying a language to ALL clears the per-anime map:
/// no anime stays pinned to the opposite language.
class AnimeLanguageStore {
  static AnimeLanguageStore? _shared;
  static AnimeLanguageStore get instance => _shared ??= AnimeLanguageStore._();

  AnimeLanguageStore._();

  final Map<String, String> _animes = {};
  String? _globalLang;
  bool _dialogDismissed = false;
  bool _loaded = false;
  Future<void>? _loadFuture;

  /// Explicit per-anime decisions (slug → 'SUB'/'DUB').
  Map<String, String> get animes => Map.unmodifiable(_animes);

  /// Language applied to every anime with dub (null = not chosen).
  String? get globalLang => _globalLang;

  /// "No mostrar este diálogo otra vez" (reactivated from
  /// Ajustes → Ayuda y sugerencias).
  bool get dialogDismissed => _dialogDismissed;

  Future<void> load() => _loadFuture ??= _doLoad();

  Future<void> _doLoad() async {
    if (_loaded) return;
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final stored = decoded['animes'];
          if (stored is Map) {
            stored.forEach((k, v) {
              if (k is String && v is String) _animes[k] = v;
            });
          }
          _globalLang = decoded['globalLang'] as String?;
          _dialogDismissed = decoded['dialogDismissed'] as bool? ?? false;
        }
      }
    } catch (_) {
      // Corrupt/missing file: start empty (dialog will re-ask).
    } finally {
      _loaded = true;
    }
  }

  /// Effective remembered language for [slug], if any decision exists.
  String? languageFor(String slug) => _animes[slug] ?? _globalLang;

  /// Remembers [lang] for [slug]. With [applyAll], [lang] becomes the
  /// default for every anime with dub and all per-anime pins clear
  /// (so a SUB apply-all removes every dub-pinned anime, and vice
  /// versa).
  Future<void> remember(
    String slug,
    String lang, {
    bool applyAll = false,
  }) async {
    await load();
    if (applyAll) {
      _globalLang = lang;
      _animes.clear();
    } else {
      _animes[slug] = lang;
    }
    await _save();
  }

  Future<void> setDialogDismissed(bool v) async {
    await load();
    _dialogDismissed = v;
    await _save();
  }

  /// Per-account file: cuenta0 keeps the original filename (its
  /// saved choices are preserved); others use their profile id.
  static String get _activeProfileId {
    final svc = ProfileService.instance;
    if (!svc.loaded) return 'cuenta0';
    return svc.activeProfile?.id ?? 'cuenta0';
  }

  static Future<File> fileForId(String id) async {
    final dir = await getApplicationSupportDirectory();
    final name = id == 'cuenta0'
        ? 'kaori_anime_languages.json'
        : 'kaori_anime_languages_$id.json';
    return File('${dir.path}/$name');
  }

  Future<File> _file() => fileForId(_activeProfileId);

  /// Merges [fromId]'s language presets into [toId]'s file (target
  /// wins per anime; global falls back to the source's when unset).
  Future<void> mergeFromInto(String fromId, String toId) async {
    if (fromId == toId) return;
    try {
      Future<Map<String, dynamic>> readFile(File f) async {
        if (!await f.exists()) return {};
        final decoded = jsonDecode(await f.readAsString());
        return decoded is Map ? decoded.cast<String, dynamic>() : {};
      }

      final src = await readFile(await fileForId(fromId));
      final dst = await readFile(await fileForId(toId));
      final srcAnimes = (src['animes'] as Map?)?.cast<String, dynamic>() ?? {};
      final dstAnimes = (dst['animes'] as Map?)?.cast<String, dynamic>() ?? {};
      final merged = {
        'version': 1,
        'animes': {...srcAnimes, ...dstAnimes},
        'globalLang': dst['globalLang'] ?? src['globalLang'],
        'dialogDismissed':
            dst['dialogDismissed'] as bool? ??
            src['dialogDismissed'] as bool? ??
            false,
      };
      final out = await fileForId(toId);
      await out.parent.create(recursive: true);
      await out.writeAsString(jsonEncode(merged), flush: true);
    } catch (_) {}
  }

  /// Drops in-memory state and re-reads the ACTIVE profile's file
  /// (called after a profile switch at startup / from Ajustes).
  Future<void> reloadForActiveProfile() async {
    _loaded = false;
    _loadFuture = null;
    _animes.clear();
    _globalLang = null;
    _dialogDismissed = false;
    await load();
  }

  /// Forgets the remembered language for one anime (Ajustes editor).
  Future<void> removeAnime(String slug) async {
    await load();
    _animes.remove(slug);
    await _save();
  }

  /// Forgets every preset (per-anime + apply-to-all) and re-arms the
  /// dialog: the next dub anime asks again.
  Future<void> clearAllPresets() async {
    await load();
    _animes.clear();
    _globalLang = null;
    _dialogDismissed = false;
    await _save();
  }

  Future<void> _save() async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'version': 1,
          'animes': _animes,
          'globalLang': _globalLang,
          'dialogDismissed': _dialogDismissed,
        }),
        flush: true,
      );
    } catch (_) {
      // Best-effort: memory state still applies for this session.
    }
  }
}
