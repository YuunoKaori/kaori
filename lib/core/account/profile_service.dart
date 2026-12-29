import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../features/settings/data/settings_repository.dart';
import 'account_service.dart';

/// One local device profile ("pantalla"): up to 5, each with its own
/// slot folder for visible lists (`Kaori/Cuenta<slot>/listas`), an
/// optional 4-digit PIN, and an optional linked account (guest
/// profiles stay guests until the user signs in from within them).
class LocalProfile {
  final String id;
  final int slot;
  String name;
  int faceIndex;
  String? pinHash;
  String? linkedEmail;

  /// Supabase uid once linked: the account folder is then
  /// `Cuenta(<linkedUserId>)` (permanent, never reused).
  String? linkedUserId;
  String? googleAvatarUrl;
  bool useGooglePhoto;
  bool isGuest;

  /// Whether this profile already went through the welcome wizard
  /// (each NEW profile gets its own first time it's selected).
  bool welcomeSeen;

  LocalProfile({
    required this.id,
    required this.slot,
    required this.name,
    this.faceIndex = 0,
    this.pinHash,
    this.linkedEmail,
    this.linkedUserId,
    this.googleAvatarUrl,
    this.useGooglePhoto = false,
    this.isGuest = true,
    this.welcomeSeen = false,
  });

  bool get hasPin => pinHash != null && pinHash!.isNotEmpty;

  /// Photo to show when the user picked their Google picture.
  String? get photoUrl =>
      useGooglePhoto && googleAvatarUrl != null && googleAvatarUrl!.isNotEmpty
      ? googleAvatarUrl
      : null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'slot': slot,
    'name': name,
    'faceIndex': faceIndex,
    'pinHash': pinHash,
    'linkedEmail': linkedEmail,
    'linkedUserId': linkedUserId,
    'googleAvatarUrl': googleAvatarUrl,
    'useGooglePhoto': useGooglePhoto,
    'isGuest': isGuest,
    'welcomeSeen': welcomeSeen,
  };

  factory LocalProfile.fromJson(Map<String, dynamic> j) => LocalProfile(
    id: j['id'] as String,
    slot: (j['slot'] as num?)?.toInt() ?? 0,
    name: j['name'] as String? ?? 'Invitado',
    faceIndex: (j['faceIndex'] as num?)?.toInt() ?? 0,
    pinHash: j['pinHash'] as String?,
    linkedEmail: j['linkedEmail'] as String?,
    linkedUserId: j['linkedUserId'] as String?,
    googleAvatarUrl: j['googleAvatarUrl'] as String?,
    useGooglePhoto: j['useGooglePhoto'] as bool? ?? false,
    isGuest: j['isGuest'] as bool? ?? true,
    // Profiles saved before this field existed already lived their
    // welcome: default true so they are not re-welcomed.
    welcomeSeen: j['welcomeSeen'] as bool? ?? true,
  );
}

/// Registry + active/default profile, persisted as JSON in the app
/// support folder. The Supabase session itself stays global (one
/// signed-in account at a time); profiles are the device personas
/// that own the visible local folders and the startup picker.
class ProfileService extends ChangeNotifier {
  static ProfileService? _shared;
  static ProfileService get instance => _shared ??= ProfileService._();

  ProfileService._();

  static const int maxProfiles = 5;

  final List<LocalProfile> _profiles = [];
  String? _activeId;
  String? _defaultId;
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<LocalProfile> get profiles => List.unmodifiable(_profiles);

  LocalProfile? get activeProfile {
    for (final p in _profiles) {
      if (p.id == _activeId) return p;
    }
    return _profiles.firstOrNull;
  }

  /// Slot of the active profile (folder `Kaori/Cuenta<slot>/`); 0
  /// before load / when empty (the pre-profiles default).
  int get activeSlot => activeProfile?.slot ?? 0;

  String? get defaultProfileId => _defaultId;

  /// True when no profile is pinned to always start: ask every launch.
  bool get askEveryLaunch => _defaultId == null;

  LocalProfile? byId(String id) {
    for (final p in _profiles) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<void> load() => _loadFuture ??= _doLoad();

  Future<void> _doLoad() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final list = decoded['profiles'];
          if (list is List) {
            for (final e in list) {
              if (e is Map) {
                _profiles.add(LocalProfile.fromJson(e.cast<String, dynamic>()));
              }
            }
          }
          _activeId = decoded['activeProfileId'] as String?;
          _defaultId = decoded['defaultProfileId'] as String?;
        }
      }
    } catch (_) {
      // Start empty; the initial profile below recreates defaults.
    }
    _loaded = true;
    if (_profiles.isEmpty) {
      // First run of the profiles system: Cuenta0 mirrors whoever is
      // signed in right now (Google name/photo when available).
      final account = AccountService.instance;
      final user = account.currentUser;
      _profiles.add(
        LocalProfile(
          id: 'cuenta0',
          slot: 0,
          name: account.sessionUsername ?? 'Invitado',
          faceIndex: 0,
          linkedEmail: user?.email,
          linkedUserId: user?.id,
          googleAvatarUrl: account.googleAvatarUrl,
          useGooglePhoto: account.googleAvatarUrl != null,
          isGuest: user == null,
        ),
      );
      _activeId = 'cuenta0';
      await _save();
    }
    // One-time folder migration to Cuenta(<id>)/listas (from the
    // pre-profiles `listas/` and the slot-named `Cuenta<slot>/`).
    for (final p in _profiles) {
      await _migrateProfileFolder(p);
    }
    // Every account folder + cuenta.txt exists from the first load
    // (also creates folders for profiles migrated from older builds).
    for (final p in _profiles) {
      await _writeAccountTxt(p);
    }
    if (activeProfile != null) _activeId = activeProfile!.id;
    notifyListeners();
  }

  /// Folder name for a profile id: `Cuenta(<id>)`. Every profile
  /// owns its folder forever (deleted profiles leave theirs behind
  /// as the archive; ids are never reused).
  static String folderNameForId(String id) => 'Cuenta($id)';

  /// Folder for a profile: `Cuenta(<account uid>)` once linked to a
  /// Supabase account, otherwise `Cuenta(<local profile id>)`.
  String folderNameFor(LocalProfile p) =>
      folderNameForId(p.linkedUserId ?? p.id);

  /// Visible Kaori base folder (Android `/storage/emulated/0/Kaori`,
  /// Windows next to the exe). Null on web.
  static Directory? visibleKaoriBaseDir() {
    if (kIsWeb) return null;
    if (Platform.isAndroid) return Directory('/storage/emulated/0/Kaori');
    return Directory('${File(Platform.resolvedExecutable).parent.path}/Kaori');
  }

  Directory? _kaoriBaseDir() => visibleKaoriBaseDir();

  /// The `listas/` folder of one account (`Kaori/Cuenta(<id>)/listas`).
  static Directory? listasDirForId(String profileId) {
    final base = visibleKaoriBaseDir();
    if (base == null) return null;
    return Directory(
      '${base.path}${Platform.pathSeparator}${folderNameForId(profileId)}'
      '${Platform.pathSeparator}listas',
    );
  }

  /// Writes `cuenta.txt` inside the profile's folder (name + PIN if
  /// set), creating the folder automatically. The PIN line already
  /// on disk is preserved when the raw PIN isn't known this session.
  Future<void> _writeAccountTxt(LocalProfile p, {String? rawPin}) async {
    try {
      final base = _kaoriBaseDir();
      if (base == null) return;
      final dir = Directory(
        '${base.path}${Platform.pathSeparator}${folderNameFor(p)}',
      );
      await dir.create(recursive: true);
      final file = File('${dir.path}${Platform.pathSeparator}cuenta.txt');
      String pinLine;
      if (!p.hasPin) {
        pinLine = 'sin PIN';
      } else if (rawPin != null && rawPin.isNotEmpty) {
        pinLine = rawPin;
      } else {
        pinLine = 'configurado';
        if (await file.exists()) {
          for (final line in await file.readAsLines()) {
            if (line.startsWith('PIN:')) {
              pinLine = line.substring(4).trim();
            }
          }
        }
      }
      await file.writeAsString(
        'Cuenta de Kaori\n'
        'Nombre: ${p.name}\n'
        'ID: ${p.id}\n'
        'PIN: $pinLine\n'
        'Tipo: ${p.isGuest ? 'Invitado' : 'Cuenta vinculada${p.linkedEmail != null ? ' (${p.linkedEmail})' : ''}'}\n',
        flush: true,
      );
    } catch (_) {
      // Folder access may be denied (Android permission): the JSON
      // registry in app-support remains the source of truth.
    }
  }

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/kaori_profiles.json');
  }

  Future<void> _save() async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({
          'version': 1,
          'activeProfileId': _activeId,
          'defaultProfileId': _defaultId,
          'profiles': _profiles.map((p) => p.toJson()).toList(),
        }),
        flush: true,
      );
    } catch (_) {}
    // Keep each account folder's cuenta.txt in sync (best effort).
    for (final p in _profiles) {
      await _writeAccountTxt(p);
    }
  }

  /// Copies a profile's lists from its legacy folder (pre-profiles
  /// `listas/` for cuenta0, or slot-named `Cuenta<slot>/`) into
  /// `Cuenta(<id>)/listas/` when the new one doesn't exist yet.
  Future<void> _migrateProfileFolder(LocalProfile p) async {
    try {
      final base = _kaoriBaseDir();
      if (base == null) return;
      final dest = Directory(
        '${base.path}${Platform.pathSeparator}${folderNameFor(p)}'
        '${Platform.pathSeparator}listas',
      );
      if (await dest.exists()) return;
      final candidates = <String>[
        if (p.id == 'cuenta0') '${base.path}/listas',
        '${base.path}/Cuenta${p.slot}',
      ];
      for (final c in candidates) {
        final legacy = Directory('$c/listas');
        if (!await legacy.exists()) continue;
        await dest.create(recursive: true);
        await for (final entity in legacy.list()) {
          if (entity is File) {
            final target = File(
              '${dest.path}${Platform.pathSeparator}${entity.uri.pathSegments.last}',
            );
            await entity.copy(target.path);
          }
        }
        return;
      }
    } catch (_) {
      // Best effort (folder access may be denied): exports recreate.
    }
  }

  String _newProfileId() {
    final rand = math.Random();
    var id = '';
    do {
      final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
      final suffix = List.generate(
        4,
        (_) => rand.nextInt(36).toRadixString(36),
      ).join();
      id = 'u$stamp$suffix';
    } while (byId(id) != null);
    return id;
  }

  int get _nextSlot {
    final used = _profiles.map((p) => p.slot).toSet();
    var slot = 0;
    while (used.contains(slot)) {
      slot++;
    }
    return slot;
  }

  /// Adds a profile; null when the 5-profile limit is reached.
  Future<LocalProfile?> addProfile({
    required String name,
    int faceIndex = 0,
    bool isGuest = true,
    String? linkedEmail,
    String? linkedUserId,
    String? googleAvatarUrl,
    bool useGooglePhoto = false,
  }) async {
    await load();
    if (_profiles.length >= maxProfiles) return null;
    final slot = _nextSlot;
    final profile = LocalProfile(
      // Unique, never-reused id: the account's folder is
      // Cuenta(<id>) forever, so old accounts keep their archived
      // folder even after deletion (ids are never recycled).
      id: _newProfileId(),
      slot: slot,
      name: name.trim().isEmpty ? 'Invitado' : name.trim(),
      faceIndex: faceIndex,
      isGuest: isGuest,
      linkedEmail: linkedEmail,
      linkedUserId: linkedUserId,
      googleAvatarUrl: googleAvatarUrl,
      useGooglePhoto: useGooglePhoto,
    );
    _profiles.add(profile);
    await _save();
    // New profiles start from the current settings, then diverge
    // independently (each account owns its kaori_settings_<id>.json).
    try {
      final snapshot = await SettingsRepository().exportProfileSettings();
      await SettingsRepository().seedProfileSettings(profile.id, snapshot);
    } catch (_) {}
    notifyListeners();
    return profile;
  }

  Future<void> updateProfile(LocalProfile p) async {
    await load();
    await _save();
    notifyListeners();
  }

  /// Merges the JSON files of [fromId]'s folder into [toId]'s
  /// (same-named list/history files union by entry key, target wins
  /// ties by newer timestamp), then deletes the source folder.
  /// Used when a guest links an account that already has a profile,
  /// and when renaming a folder to its account-id name.
  Future<void> mergeAccountFolders(String fromId, String toId) async {
    try {
      final base = visibleKaoriBaseDir();
      if (base == null || fromId == toId) return;
      final srcDir = Directory(
        '${base.path}${Platform.pathSeparator}${folderNameForId(fromId)}',
      );
      final dstDir = Directory(
        '${base.path}${Platform.pathSeparator}${folderNameForId(toId)}',
      );
      if (!await srcDir.exists()) return;
      if (!await dstDir.exists()) {
        await srcDir.rename(dstDir.path);
        return;
      }
      const files = [
        'listas/Favoritos.json',
        'listas/Vistos.json',
        'listas/Deseados.json',
        'listas/historial.json',
        'offline_animes.json',
      ];
      for (final rel in files) {
        final src = File(
          '${srcDir.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}',
        );
        if (!await src.exists()) continue;
        final dst = File(
          '${dstDir.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}',
        );
        if (!await dst.exists()) {
          await dst.parent.create(recursive: true);
          await src.copy(dst.path);
          continue;
        }
        final merged = _mergeJsonFiles(
          await dst.readAsString(),
          await src.readAsString(),
          rel,
        );
        if (merged != null) {
          await dst.writeAsString(merged, flush: true);
        }
      }
      // cuenta.txt of the source is superseded by the target's.
      try {
        await srcDir.delete(recursive: true);
      } catch (_) {}
    } catch (_) {}
  }

  /// Union-merges two JSON payloads of the same kind (target first,
  /// source fills gaps; newer timestamp wins on duplicate keys).
  String? _mergeJsonFiles(String targetRaw, String sourceRaw, String rel) {
    try {
      final target = jsonDecode(targetRaw);
      final source = jsonDecode(sourceRaw);
      if (target is! List || source is! List) return null;
      String keyOf(Map e) {
        if (rel.contains('historial')) {
          return '${e['animeSlug']}:${e['episodeNumber']}';
        }
        if (rel.contains('offline_animes')) {
          return '${e['slug']}';
        }
        return '${e['slug']}';
      }

      String stampOf(Map e) => '${e['addedAt'] ?? e['watchedAt'] ?? ''}';
      final byKey = <String, Map>{};
      for (final e in [...source, ...target].whereType<Map>()) {
        final k = keyOf(e);
        final cur = byKey[k];
        if (cur == null || stampOf(e).compareTo(stampOf(cur)) >= 0) {
          byKey[k] = e;
        }
      }
      return const JsonEncoder.withIndent('  ').convert(byKey.values.toList());
    } catch (_) {
      return null;
    }
  }

  /// Renames [p]'s visible folder to its linked-account name
  /// (`Cuenta(<uid>)`), merging into an existing archived folder
  /// with the same name when there is one.
  Future<void> renameAccountFolderToLinked(LocalProfile p) async {
    final uid = p.linkedUserId;
    if (uid == null || uid == p.id) return;
    await mergeAccountFolders(p.id, uid);
    await _writeAccountTxt(p);
  }

  /// Removes every profile linked to [email] (used on sign-out: the
  /// signed-out account leaves the picker; its folders stay archived
  /// on disk). Guarantees at least one guest profile remains.
  Future<void> removeProfilesLinkedTo(String? email) async {
    if (email == null || email.isEmpty) return;
    await load();
    final doomed = _profiles
        .where((p) => p.linkedEmail?.toLowerCase() == email.toLowerCase())
        .toList();
    if (doomed.isEmpty) return;
    if (_profiles.length - doomed.length < 1) {
      await addProfile(name: 'Invitado', faceIndex: 0, isGuest: true);
    }
    for (final p in doomed) {
      await removeProfile(p.id);
    }
  }

  Future<bool> removeProfile(String id) async {
    await load();
    if (_profiles.length <= 1) return false;
    _profiles.removeWhere((p) => p.id == id);
    if (_activeId == id) _activeId = _profiles.first.id;
    if (_defaultId == id) _defaultId = null;
    await _save();
    notifyListeners();
    return true;
  }

  Future<void> setActive(String id) async {
    await load();
    if (byId(id) == null) return;
    _activeId = id;
    await _save();
    notifyListeners();
  }

  /// Pins [id] as the profile the app always starts with (null = ask
  /// who is watching on every launch).
  Future<void> setDefaultProfile(String? id) async {
    await load();
    _defaultId = (id != null && byId(id) != null) ? id : null;
    await _save();
    notifyListeners();
  }

  String _hashPin(String id, String pin) {
    final digest = crypto_pkg.sha256.convert(utf8.encode('$id:$pin:kaori-pin'));
    return digest.toString();
  }

  Future<void> setPin(String id, String? pin) async {
    final p = byId(id);
    if (p == null) return;
    p.pinHash = (pin == null || pin.isEmpty) ? null : _hashPin(id, pin);
    await _save();
    // cuenta.txt records the PIN digits the user just set.
    await _writeAccountTxt(p, rawPin: pin);
    notifyListeners();
  }

  bool verifyPin(LocalProfile p, String pin) =>
      p.hasPin && p.pinHash == _hashPin(p.id, pin);

  bool get loaded => _loaded;

  /// True when the active profile is a device persona that does NOT
  /// own the current Supabase session (guest, or linked to a
  /// different email): UI identity/lists must not leak the session
  /// account's data into it.
  bool get activeIsSeparatePersona {
    if (!_loaded) return false;
    final p = activeProfile;
    if (p == null) return false;
    if (p.isGuest || p.linkedEmail == null) return true;
    final email = AccountService.instance.currentUser?.email;
    return email == null || email.toLowerCase() != p.linkedEmail!.toLowerCase();
  }
}
