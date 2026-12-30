import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/account/profile_service.dart';

/// Persists user settings like preferred video server.
///
/// Per-account since build 2101: every local profile owns its
/// settings. Cuenta0 (the original profile) keeps the legacy
/// SharedPreferences storage untouched; other profiles store a JSON
/// file (`kaori_settings_<id>.json` in app-support) via the same API.
class SettingsRepository {
  static const _keyPreferredServer = 'preferred_server';
  static const _keyPreferredLang = 'preferred_language';
  static const _keyAspectRatio = 'aspect_ratio';
  static const _keyAutoPlayNext = 'auto_play_next';
  static const _keyAdBanner = 'ad_banner_enabled';
  static const _keyAdInterstitial = 'ad_interstitial_enabled';
  static const _keyWindowTitle = 'window_title';

  static const defaultWindowTitle = 'Kaori';

  /// Shared prefs key: the user said "No volver a recordar" on the startup
  /// update prompt. Revertible from Ajustes → Actualizaciones.
  static const String updatePromptDisabledKey = 'update_prompt_disabled';

  /// Shared prefs key: first-launch welcome wizard finished. Cleared from
  /// Ajustes → Ayuda y sugerencias ("Reiniciar bienvenida").
  static const String onboardingDoneKey = 'onboarding_done';

  /// Shared prefs key: the first-time player tutorial was completed or
  /// skipped. Cleared from Ajustes → Ayuda y sugerencias.
  static const String playerTutorialDoneKey = 'player_tutorial_done';

  /// Player tutorial seen-state is PER PROFILE (cuenta0 keeps the
  /// legacy prefs key, so an already-seen tutorial stays seen).
  Future<bool> getPlayerTutorialDone() async =>
      await _get<bool>(playerTutorialDoneKey) ?? false;

  Future<void> setPlayerTutorialDone(bool done) =>
      _set(playerTutorialDoneKey, done);

  static const defaultServer = 'MP4Upload';
  static const defaultLang = 'SUB';

  /// Video fit: 'original' keeps the source aspect ratio (letterboxed),
  /// 'fill' stretches the video to cover the whole device screen.
  static const aspectRatioOriginal = 'original';
  static const aspectRatioFill = 'fill';
  static const defaultAspectRatio = aspectRatioFill;

  /// Server preference order everywhere (welcome, Ajustes): the two
  /// never-seen-to-fail servers first (TransferIt, MP4Upload), then
  /// UPNShare, and Zilla LAST (user request).
  static const availableServers = [
    'TransferIt',
    'MP4Upload',
    'UPNShare',
    'Zilla',
  ];
  static const availableLanguages = ['SUB', 'DUB'];

  static const _keyWaitMarginSecs = 'wait_margin_secs';
  static const _keyWaitButtonColor = 'wait_button_color';
  static const defaultWaitMarginSecs = 5;
  static const waitMarginOptions = [5, 10, 15, 30];
  static const defaultWaitButtonColor = 0xFFFFB300;

  // --- Per-profile storage ---------------------------------------------------

  String get _profileId {
    final svc = ProfileService.instance;
    if (!svc.loaded) return 'cuenta0';
    return svc.activeProfile?.id ?? 'cuenta0';
  }

  bool get _isLegacyProfile => _profileId == 'cuenta0';

  static final Map<String, Map<String, dynamic>> _profileCache = {};

  Future<File> _settingsFile(String profileId) async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/kaori_settings_$profileId.json');
  }

  Future<Map<String, dynamic>> _profileMap() => _profileMapFor(_profileId);

  Future<Map<String, dynamic>> _profileMapFor(String id) async {
    final cached = _profileCache[id];
    if (cached != null) return cached;
    var map = <String, dynamic>{};
    try {
      final file = await _settingsFile(id);
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) map = decoded.cast<String, dynamic>();
      }
    } catch (_) {}
    _profileCache[id] = map;
    return map;
  }

  /// Settings snapshot for a SPECIFIC profile (merge source/target).
  Future<Map<String, dynamic>> exportProfileSettingsFor(String id) async {
    if (id == 'cuenta0') {
      final prefs = await SharedPreferences.getInstance();
      return {
        _keyPreferredServer:
            prefs.getString(_keyPreferredServer) ?? defaultServer,
        _keyPreferredLang: prefs.getString(_keyPreferredLang) ?? defaultLang,
        _keyAspectRatio: prefs.getString(_keyAspectRatio) ?? defaultAspectRatio,
        _keyAutoPlayNext: prefs.getBool(_keyAutoPlayNext) ?? true,
        _keyAdBanner: prefs.getBool(_keyAdBanner) ?? true,
        _keyAdInterstitial: prefs.getBool(_keyAdInterstitial) ?? true,
        _keyWindowTitle: prefs.getString(_keyWindowTitle) ?? defaultWindowTitle,
        _keyWaitMarginSecs:
            prefs.getInt(_keyWaitMarginSecs) ?? defaultWaitMarginSecs,
        _keyWaitButtonColor:
            prefs.getInt(_keyWaitButtonColor) ?? defaultWaitButtonColor,
      };
    }
    final map = await _profileMapFor(id);
    return {
      _keyPreferredServer: map[_keyPreferredServer] ?? defaultServer,
      _keyPreferredLang: map[_keyPreferredLang] ?? defaultLang,
      _keyAspectRatio: map[_keyAspectRatio] ?? defaultAspectRatio,
      _keyAutoPlayNext: map[_keyAutoPlayNext] ?? true,
      _keyAdBanner: map[_keyAdBanner] ?? true,
      _keyAdInterstitial: map[_keyAdInterstitial] ?? true,
      _keyWindowTitle: map[_keyWindowTitle] ?? defaultWindowTitle,
      _keyWaitMarginSecs: map[_keyWaitMarginSecs] ?? defaultWaitMarginSecs,
      _keyWaitButtonColor: map[_keyWaitButtonColor] ?? defaultWaitButtonColor,
    };
  }

  Future<void> _writeProfileMap(String id, Map<String, dynamic> map) async {
    _profileCache[id] = map;
    try {
      final file = await _settingsFile(id);
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(map), flush: true);
    } catch (_) {}
  }

  Future<T?> _get<T>(String key) async {
    if (_isLegacyProfile) {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.get(key);
      return v is T ? v : null;
    }
    final map = await _profileMap();
    final v = map[key];
    return v is T ? v : null;
  }

  Future<void> _set(String key, Object? value) async {
    if (_isLegacyProfile) {
      final prefs = await SharedPreferences.getInstance();
      if (value is bool) {
        await prefs.setBool(key, value);
      } else if (value is int) {
        await prefs.setInt(key, value);
      } else if (value is String) {
        await prefs.setString(key, value);
      }
      return;
    }
    final map = await _profileMap();
    map[key] = value;
    await _writeProfileMap(_profileId, map);
  }

  /// Snapshot of the ACTIVE profile's settings (used to seed a newly
  /// created profile with the same preferences, then diverge).
  Future<Map<String, dynamic>> exportProfileSettings() async {
    return {
      _keyPreferredServer: await getPreferredServer(),
      _keyPreferredLang: await getPreferredLanguage(),
      _keyAspectRatio: await getAspectRatio(),
      _keyAutoPlayNext: await getAutoPlayNext(),
      _keyAdBanner: await getAdBanner(),
      _keyAdInterstitial: await getAdInterstitial(),
      _keyWindowTitle: await getWindowTitle(),
      _keyWaitMarginSecs: await getWaitMarginSecs(),
      _keyWaitButtonColor: await getWaitButtonColor(),
    };
  }

  /// Writes [map] as the settings of profile [profileId] (creation seed).
  Future<void> seedProfileSettings(
    String profileId,
    Map<String, dynamic> map,
  ) async {
    if (profileId == 'cuenta0') return;
    await _writeProfileMap(profileId, {...map});
  }

  /// Re-reads the active profile's settings after a profile switch
  /// (ads notifier included).
  Future<void> reloadForActiveProfile() async {
    _profileCache.remove(_profileId);
    final v = await getAdBanner();
    adBannerNotifier.value = v;
    _adBannerSeeded = true;
  }

  // --- Fields ----------------------------------------------------------------

  /// Seconds of drift before the "Esperar a {name}" button appears.
  Future<int> getWaitMarginSecs() async =>
      await _get<int>(_keyWaitMarginSecs) ?? defaultWaitMarginSecs;

  Future<void> setWaitMarginSecs(int secs) => _set(_keyWaitMarginSecs, secs);

  /// ARGB color of the Esperar button in the player controls.
  Future<int> getWaitButtonColor() async =>
      await _get<int>(_keyWaitButtonColor) ?? defaultWaitButtonColor;

  Future<void> setWaitButtonColor(int argb) => _set(_keyWaitButtonColor, argb);

  Future<String> getPreferredServer() async =>
      await _get<String>(_keyPreferredServer) ?? defaultServer;

  Future<void> setPreferredServer(String server) =>
      _set(_keyPreferredServer, server);

  Future<String> getPreferredLanguage() async =>
      await _get<String>(_keyPreferredLang) ?? defaultLang;

  Future<void> setPreferredLanguage(String lang) =>
      _set(_keyPreferredLang, lang);

  Future<String> getAspectRatio() async =>
      await _get<String>(_keyAspectRatio) ?? defaultAspectRatio;

  Future<void> setAspectRatio(String mode) => _set(_keyAspectRatio, mode);

  Future<bool> getAutoPlayNext() async =>
      await _get<bool>(_keyAutoPlayNext) ?? true;

  Future<void> setAutoPlayNext(bool value) => _set(_keyAutoPlayNext, value);

  /// Master ads switch: ads are disabled by default everywhere
  /// ("Próximamente" in Ajustes). Flip to re-enable all surfaces.
  static const bool adsFeatureEnabled = false;

  /// Live mirror of the banner-ads switch: tiles, strips and feed
  /// slots listen to it so toggling in Ajustes applies instantly
  /// (no restart, no stale holes). Seeded by the first getAdBanner()
  /// of the active profile.
  static final ValueNotifier<bool> adBannerNotifier = ValueNotifier<bool>(
    adsFeatureEnabled,
  );
  static bool _adBannerSeeded = false;

  Future<bool> getAdBanner() async {
    if (!adsFeatureEnabled) {
      if (!_adBannerSeeded) {
        _adBannerSeeded = true;
        adBannerNotifier.value = false;
      }
      return false;
    }
    final value = await _get<bool>(_keyAdBanner) ?? true;
    if (!_adBannerSeeded) {
      _adBannerSeeded = true;
      adBannerNotifier.value = value;
    }
    return value;
  }

  Future<void> setAdBanner(bool value) async {
    if (!adsFeatureEnabled) {
      adBannerNotifier.value = false;
      return;
    }
    await _set(_keyAdBanner, value);
    adBannerNotifier.value = value;
  }

  Future<bool> getAdInterstitial() async {
    if (!adsFeatureEnabled) return false;
    return await _get<bool>(_keyAdInterstitial) ?? true;
  }

  Future<void> setAdInterstitial(bool value) => _set(_keyAdInterstitial, value);

  Future<String> getWindowTitle() async =>
      await _get<String>(_keyWindowTitle) ?? defaultWindowTitle;

  Future<void> setWindowTitle(String value) => _set(_keyWindowTitle, value);
}
