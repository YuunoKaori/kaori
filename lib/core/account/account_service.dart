import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_config.dart';
import 'profile_service.dart';

import '../../features/history/data/history_repository.dart';
import '../../features/player/data/anime_language_store.dart';
import '../../features/settings/data/settings_repository.dart';

/// The lists a user can keep for an anime.
enum UserListType { favorite, watchlist, watched }

extension UserListTypeExt on UserListType {
  String get tableValue => switch (this) {
    UserListType.favorite => 'favorite',
    UserListType.watchlist => 'watchlist',
    UserListType.watched => 'watched',
  };

  static UserListType? fromTableValue(String? value) => switch (value) {
    'favorite' => UserListType.favorite,
    'watchlist' => UserListType.watchlist,
    'watched' => UserListType.watched,
    _ => null,
  };
}

/// A signed-in user (backed by Supabase Auth).
class AppUser {
  final String id;
  final String email;
  final String? displayName;
  final String? avatarUrl;

  const AppUser({
    required this.id,
    required this.email,
    this.displayName,
    this.avatarUrl,
  });
}

/// Outcome of one lists change across every storage backend.
/// Null = that backend was not attempted (e.g. no Drive token, no local
/// consent, or Supabase not configured).
class SyncReport {
  final bool? supabase;
  final bool? drive;
  final bool? local;

  const SyncReport({this.supabase, this.drive, this.local});

  bool get hasFailure => supabase == false || drive == false || local == false;

  List<String> get failedBackends => [
    if (supabase == false) 'la base de datos',
    if (drive == false) 'tu Google Drive',
    if (local == false) 'las carpetas locales',
  ];

  List<String> get savedBackends => [
    if (supabase == true) 'la base de datos',
    if (drive == true) 'tu Google Drive',
    if (local == true) 'este dispositivo',
  ];
}

class _ListEntry {
  final String slug;
  final String? title;
  final String? image;
  final int addedAtMs;

  const _ListEntry({
    required this.slug,
    this.title,
    this.image,
    required this.addedAtMs,
  });

  Map<String, dynamic> toJson() => {
    'slug': slug,
    'title': title,
    'image': image,
    'addedAt': addedAtMs,
  };

  factory _ListEntry.fromJson(Map<String, dynamic> json) => _ListEntry(
    slug: json['slug'] as String? ?? '',
    title: json['title'] as String?,
    image: json['image'] as String?,
    addedAtMs: (json['addedAt'] as num?)?.toInt() ?? 0,
  );
}

/// Accounts + per-user lists backed by Supabase (third-party backend).
///
/// Why Supabase and not a direct Google connection:
/// - The developer account is created with **email + password** at
///   supabase.com — no Google account is involved in owning/running it.
/// - Users register with email/password or sign in with Google through
///   Supabase's provider (Google's OAuth client secret lives server-side
///   in Supabase, the app only exchanges ID tokens). Sessions are managed
///   by Supabase Auth and restored automatically on every platform —
///   nothing disconnects on its own.
/// - Lists live in the `user_lists` table (Postgres) with row-level
///   security: each user only sees their own rows. The developer
///   administers users/lists from the Supabase dashboard.
/// - Offline: lists are cached locally per user and re-synced on login.
class AccountService {
  AccountService._();

  static final AccountService instance = AccountService._();

  bool _ready = false;
  bool get isReady => _ready;

  final Completer<void> _initDone = Completer<void>();
  Future<void> get initDone => _initDone.future;

  final StreamController<AppUser?> _authController =
      StreamController<AppUser?>.broadcast();
  Stream<AppUser?> get onAuthStateChanged => _authController.stream;

  AppUser? _user;
  AppUser? get currentUser => _user;

  // --- Avatar customization ---------------------------------------------------
  // URL avatar: stored in Supabase user metadata ('avatar_url') — only the
  // URL string ever leaves the device. Local-file avatar: copied into app
  // storage and referenced by path in prefs; never uploaded anywhere.
  static const String _kAvatarUrlOverride = 'kaori_avatar_url_override';
  static const String _kAvatarLocalPath = 'kaori_avatar_local_path';
  String? _avatarUrlOverride;
  String? _localAvatarPath;

  String? get avatarUrlOverride => _avatarUrlOverride;

  /// Session account's local photo; hidden for separate personas.
  String? get localAvatarPath {
    final svc = ProfileService.instance;
    if (svc.loaded && svc.activeIsSeparatePersona) return null;
    return _localAvatarPath;
  }

  /// URL to SHOW and to SHARE in rooms: my custom override, else the
  /// Google/Supabase avatar. (Local-file avatars are device-only.)
  /// Profile-aware: a guest/separate persona only ever shows its own
  /// chosen Google photo — never the session account's picture.
  String? get effectiveAvatarUrl {
    final svc = ProfileService.instance;
    if (svc.loaded && svc.activeProfile != null) {
      final p = svc.activeProfile!;
      if (p.photoUrl != null) return p.photoUrl;
      if (svc.activeIsSeparatePersona) return null;
    }
    final override = _avatarUrlOverride;
    if (override != null && override.isNotEmpty) return override;
    return _user?.avatarUrl;
  }

  Future<void> _loadAvatarPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _avatarUrlOverride = prefs.getString(_kAvatarUrlOverride);
      _localAvatarPath = prefs.getString(_kAvatarLocalPath);
      final rawUids = prefs.getString(_kPasswordSetUids);
      if (rawUids != null && rawUids.isNotEmpty) {
        final decoded = jsonDecode(rawUids);
        if (decoded is List) {
          _passwordSetUids = decoded.map((e) => e.toString()).toSet();
        }
      }
    } catch (_) {}
  }

  /// Offline cache of `user_metadata.password_set` (the server-side
  /// source of truth, stamped by setAccountPassword in Supabase).
  /// Supabase doesn't reliably surface "has password" by itself
  /// (identities may stay google-only and JWT claims lag), so the
  /// authoritative marker lives in the user's Supabase metadata.
  static const String _kPasswordSetUids = 'kaori_password_set_uids';
  Set<String> _passwordSetUids = {};

  Future<void> _rememberPasswordSet(String uid) async {
    _passwordSetUids = {..._passwordSetUids, uid};
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kPasswordSetUids,
        jsonEncode(_passwordSetUids.toList()),
      );
    } catch (_) {}
  }

  /// Sets (or clears, with null/empty) my custom avatar URL. The URL is
  /// saved locally AND in Supabase user metadata (URL only, no image
  /// bytes), so other devices/room members can load it.
  Future<void> setAvatarUrl(String? url) async {
    final trimmed = url?.trim();
    final value = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    _avatarUrlOverride = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value == null) {
        await prefs.remove(_kAvatarUrlOverride);
      } else {
        await prefs.setString(_kAvatarUrlOverride, value);
      }
    } catch (_) {}
    final user = _user;
    if (user != null) {
      _user = AppUser(
        id: user.id,
        email: user.email,
        displayName: user.displayName,
        avatarUrl: value ?? user.avatarUrl,
      );
    }
    if (_ready) {
      try {
        await _auth.updateUser(
          UserAttributes(data: {'avatar_url': value ?? ''}),
        );
      } catch (e) {
        debugPrint('Kaori: avatar URL metadata update failed -> $e');
      }
    }
    _emitAuth();
  }

  /// Copies a picked image into app storage and uses it LOCALLY only.
  Future<void> setLocalAvatarFromFile(String pickedPath) async {
    final docs = await getApplicationSupportDirectory();
    final ext = pickedPath.contains('.')
        ? pickedPath.substring(pickedPath.lastIndexOf('.'))
        : '.png';
    final dest = File('${docs.path}/kaori_avatar$ext');
    await File(pickedPath).copy(dest.path);
    _localAvatarPath = dest.path;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kAvatarLocalPath, dest.path);
    } catch (_) {}
    _emitAuth();
  }

  Future<void> clearLocalAvatar() async {
    final path = _localAvatarPath;
    _localAvatarPath = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kAvatarLocalPath);
    } catch (_) {}
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
    _emitAuth();
  }

  bool _googleInitialized = false;
  String? _driveToken;
  String? _driveFileId;

  /// Last change's per-backend result (drives the failure notices).
  SyncReport? lastSyncReport;
  final ValueNotifier<SyncReport?> syncReportNotifier =
      ValueNotifier<SyncReport?>(null);

  /// Supabase ops not yet confirmed by the server (replayed on the next
  /// pull, so offline changes are never lost).
  final List<Map<String, dynamic>> _pendingOps = [];

  static const MethodChannel _storageChannel = MethodChannel(
    'com.kaori.yd/storage',
  );
  static const String _kLocalConsent = 'kaori_local_export_consent';
  static const String _driveFileName = 'kaori_lists_v1.json';
  static const List<String> _driveScopes = [
    'https://www.googleapis.com/auth/drive.appdata',
    'email',
    'profile',
  ];

  // --- Lists state -----------------------------------------------------------
  final Map<UserListType, List<_ListEntry>> _lists = {
    for (final t in UserListType.values) t: [],
  };
  bool _listsLoaded = false;
  bool _listsLoading = false;

  /// Raw session-account name (Google display name / chosen
  /// username), ignoring local profiles. Used for the Supabase
  /// profile row and friends identity.
  String? get _sessionUsername {
    final user = _user;
    if (user == null) return null;
    final name = user.displayName;
    if (name != null && name.isNotEmpty) return name;
    return user.email.split('@').first;
  }

  String? get sessionUsername => _sessionUsername;

  /// Name to SHOW/JOIN rooms with: the active local profile's name
  /// when profiles are loaded (guest personas never borrow the
  /// signed-in account's name), else the session name.
  String? get currentUsername {
    final svc = ProfileService.instance;
    if (svc.loaded && svc.activeProfile != null) {
      return svc.activeProfile!.name;
    }
    return _sessionUsername;
  }

  String? get currentAvatarUrl => effectiveAvatarUrl;

  bool get isGoogleUser {
    final user = _supabaseUser;
    if (user == null) return false;
    return user.appMetadata['provider'] == 'google';
  }

  /// Signed in ONLY via Google (no email/password identity yet): the
  /// account must gain a password so it survives Google failures.
  /// Reads the live IDENTITIES (not the JWT app_metadata claims,
  /// which stay stale until the next token refresh — that was the
  /// "keeps asking after I created it" bug).
  bool get needsPassword {
    final user = _supabaseUser;
    if (user == null) return false;
    // Server-side truth: setAccountPassword stamps
    // user_metadata.password_set=true IN Supabase (same updateUser
    // call that sets the password), so every device agrees. The
    // local uid list is only an offline cache of the same fact.
    if (user.userMetadata?['password_set'] == true) return false;
    if (_passwordSetUids.contains(user.id)) return false;
    final fromIdentities = user.identities?.map((i) => i.provider).toSet();
    if (fromIdentities != null && fromIdentities.isNotEmpty) {
      return fromIdentities.contains('google') &&
          !fromIdentities.contains('email');
    }
    final providers =
        (user.appMetadata['providers'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        [user.appMetadata['provider']?.toString() ?? ''];
    return providers.contains('google') && !providers.contains('email');
  }

  /// Adds a password to the current (Google) account, enabling
  /// email+password sign-in with the same email. Returns null on ok.
  Future<String?> setAccountPassword(String password) async {
    if (!_ready) return _setupMessage;
    try {
      // The password AND its server-side marker go to Supabase in
      // one update: user_metadata.password_set=true lives on the
      // auth user row, readable from any device/session.
      await _auth.updateUser(
        UserAttributes(password: password, data: {'password_set': true}),
      );
      final uid = _supabaseUser?.id;
      if (uid != null) await _rememberPasswordSet(uid);
      // Refresh the session so local claims/identities reflect the
      // new email identity right away (no more false "needs password").
      try {
        await _auth.refreshSession();
      } catch (_) {}
      return null;
    } on AuthException catch (e) {
      return e.message;
    } catch (_) {
      return 'No se pudo guardar la contraseña. Revisa tu conexión.';
    }
  }

  /// Google profile photo URL from the OAuth metadata, if any.
  String? get googleAvatarUrl {
    final meta = _supabaseUser?.userMetadata;
    return meta?['avatar_url'] as String?;
  }

  User? get _supabaseUser =>
      _ready ? Supabase.instance.client.auth.currentUser : null;

  SupabaseClient get _client => Supabase.instance.client;
  GoTrueClient get _auth => _client.auth;

  void _emitAuth() {
    if (!_authController.isClosed) _authController.add(_user);
  }

  bool get _configured =>
      !AppConfig.supabaseUrl.contains('PEGAR') &&
      !AppConfig.supabaseAnonKey.contains('PEGAR');

  static const String _setupMessage =
      'El servidor de cuentas aún no está configurado. '
      'Falta la URL y la clave del proyecto en AppConfig.';

  // ---------------------------------------------------------------------------
  // Init
  // ---------------------------------------------------------------------------

  Future<void> init() async {
    unawaited(_loadAvatarPrefs());
    try {
      if (!_configured) {
        _ready = false;
        return;
      }
      await Supabase.initialize(
        url: AppConfig.supabaseUrl,
        publishableKey: AppConfig.supabaseAnonKey,
      );
      _ready = true;
      _auth.onAuthStateChange.listen((state) {
        final user = state.event == AuthChangeEvent.signedOut
            ? null
            : _auth.currentUser;
        _setUser(user == null ? null : _mapUser(user));
        if (user != null) {
          unawaited(_loadLists());
          unawaited(_ensureProfile(null));
        }
        _emitAuth();
      });
      final existing = _auth.currentUser;
      if (existing != null) {
        _setUser(_mapUser(existing));
        await _loadLists();
      }
      // NOTE: no silent Google re-auth at startup. The Supabase session
      // persists on its own; GoogleSignIn's lightweight auth RAISED the
      // account picker on every launch even with an active session,
      // which is exactly what users complained about. The Drive mirror
      // token is (re)acquired only when the user enables it from the
      // Account page or signs in interactively.
    } catch (e) {
      debugPrint('Kaori: account init failed -> $e');
      _ready = false;
    } finally {
      if (!_initDone.isCompleted) _initDone.complete();
      _emitAuth();
    }
  }

  AppUser _mapUser(User user) {
    final meta = user.userMetadata ?? {};
    return AppUser(
      id: user.id,
      email: user.email ?? '',
      displayName:
          (meta['username'] ?? meta['full_name'] ?? meta['name']) as String?,
      avatarUrl: meta['avatar_url'] as String?,
    );
  }

  void _setUser(AppUser? user) {
    _user = user;
    _listsLoaded = false;
    _listsLoading = false;
    for (final t in UserListType.values) {
      _lists[t] = [];
    }
  }

  Future<void> _ensureProfile(String? username) async {
    final user = _supabaseUser;
    if (user == null) return;
    try {
      await _client.from('profiles').upsert({
        'id': user.id,
        'username': username ?? _sessionUsername ?? user.email,
      });
    } catch (_) {
      // Non-fatal: the DB trigger in schema.sql also creates profiles.
    }
  }

  // ---------------------------------------------------------------------------
  // Email/password auth
  // ---------------------------------------------------------------------------

  /// Returns an error message, or null on success.
  Future<String?> signUp({
    required String email,
    required String password,
    required String username,
  }) async {
    if (!_ready) return _setupMessage;
    try {
      final res = await _auth.signUp(
        email: email,
        password: password,
        data: {'username': username},
      );
      if (res.user == null) {
        return 'No se pudo crear la cuenta. Revisa los datos e inténtalo de nuevo.';
      }
      await _ensureProfile(username);
      return null;
    } on AuthException catch (e) {
      return e.message;
    } catch (_) {
      return 'Error de conexión. Inténtalo de nuevo.';
    }
  }

  Future<String?> signIn({
    required String email,
    required String password,
  }) async {
    if (!_ready) return _setupMessage;
    try {
      await _auth.signInWithPassword(email: email, password: password);
      await _ensureProfile(null);
      return null;
    } on AuthException catch (e) {
      return e.message;
    } catch (_) {
      return 'Error de conexión. Inténtalo de nuevo.';
    }
  }

  // ---------------------------------------------------------------------------
  // Google sign-in (via Supabase)
  // ---------------------------------------------------------------------------

  /// Android: native picker + ID-token exchange. Desktop: browser loopback
  /// through Supabase's OAuth URL (Supabase holds the Google secret).
  /// Returns an error message, or null on success/cancellation.
  Future<String?> signInWithGoogle() async {
    if (!_ready) return _setupMessage;
    try {
      if (!kIsWeb && Platform.isAndroid) {
        String? nativeError;
        try {
          return await _nativeGoogleSignIn();
        } on GoogleSignInException catch (e) {
          if (e.code == GoogleSignInExceptionCode.canceled ||
              e.code == GoogleSignInExceptionCode.interrupted) {
            return null;
          }
          nativeError =
              'Google no pudo abrir el selector de cuentas '
              '(${e.description ?? e.code.name}). Revisa el cliente OAuth '
              '"Android" (paquete com.kaori.yd + SHA-1 de la llave actual).';
        } catch (e) {
          debugPrint('Kaori: google native failed -> $e');
          nativeError =
              'Google falló al obtener tu sesión '
              '(${e.runtimeType}). Inténtalo de nuevo.';
        }
        final browserError = await _browserGoogleSignIn();
        if (browserError == null && _user != null) return null;
        return nativeError;
      }
      return await _browserGoogleSignIn();
    } on AuthException catch (e) {
      return 'Google: ${e.message}';
    } catch (e) {
      debugPrint('Kaori: google sign-in failed -> $e');
      return 'No se pudo completar el inicio con Google.';
    }
  }

  Future<void> _ensureGoogleInit() async {
    if (_googleInitialized) return;
    await GoogleSignIn.instance.initialize(
      serverClientId: AppConfig.googleWebClientId,
    );
    _googleInitialized = true;
  }

  Future<String?> _nativeGoogleSignIn() async {
    await _ensureGoogleInit();
    GoogleSignInAccount? account;
    Object? lastError;
    // Retry once: GMS token fetches fail transiently on real devices
    // (AuthRetryableFetchException observed in production logs).
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        account = await GoogleSignIn.instance.authenticate();
        break;
      } on GoogleSignInException catch (e) {
        if (e.code == GoogleSignInExceptionCode.canceled ||
            e.code == GoogleSignInExceptionCode.interrupted) {
          return null;
        }
        lastError = e;
      } catch (e) {
        lastError = e;
      }
      if (attempt == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    }
    if (account == null) {
      if (lastError is GoogleSignInException) throw lastError;
      throw lastError ?? StateError('Sin cuenta elegida');
    }
    final idToken = account.authentication.idToken;
    if (idToken == null) {
      return 'Google no devolvió sesión (revisa el cliente OAuth '
          '"Android": paquete com.kaori.yd y SHA-1).';
    }
    String? accessToken;
    try {
      final authz = await account.authorizationClient.authorizationForScopes(
        const ['email', 'profile'],
      );
      accessToken = authz?.accessToken;
    } catch (e) {
      debugPrint('Kaori: google access token failed -> $e');
    }
    final res = await _auth.signInWithIdToken(
      provider: OAuthProvider.google,
      idToken: idToken,
      accessToken: accessToken,
    );
    if (res.user == null) {
      return 'Google verificó la cuenta pero Supabase no devolvió sesión.';
    }
    final photo = account.photoUrl;
    if (photo != null && photo.isNotEmpty) {
      unawaited(_auth.updateUser(UserAttributes(data: {'avatar_url': photo})));
    }
    // NOTE: Drive permission is NOT requested here on purpose. Asking at
    // Google sign-in dumps test-mode users on a scary 403 consent page;
    // the mirror is opt-in later (Account → Activar copia en Google Drive).
    await _ensureProfile(null);
    return null;
  }

  /// Browser + localhost callback (desktop; Android fallback). Completion
  /// is driven by a Completer so success returns immediately; only `/`
  /// requests count as callbacks (favicon hits are ignored).
  Future<String?> _browserGoogleSignIn() async {
    const port = 3000;
    const redirectTo = 'http://localhost:$port';
    final HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      return 'El puerto 3000 está ocupado por otro programa. '
          'Ciérralo e inténtalo de nuevo.';
    }

    final completer = Completer<String?>();
    var finished = false;
    Future<void> finish(String? result) async {
      if (finished) return;
      finished = true;
      if (!completer.isCompleted) completer.complete(result);
      unawaited(server.close(force: true));
    }

    final subscription = server.listen((request) async {
      try {
        if (request.uri.path != '/' && request.uri.path.isNotEmpty) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        final params = request.uri.queryParameters;
        if (params.containsKey('error')) {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(_oauthPage(false));
          await request.response.close();
          await finish('Google devolvió un error (${params['error']}).');
          return;
        }
        if (params.containsKey('code')) {
          await _auth.getSessionFromUrl(request.uri);
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(_oauthPage(true));
          await request.response.close();
          await _ensureProfile(null);
          await finish(null);
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      } catch (e) {
        debugPrint('Kaori: google callback error -> $e');
        try {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(_oauthPage(false));
          await request.response.close();
        } catch (_) {}
        await finish('No se pudo completar el inicio con Google.');
      }
    });

    try {
      final oauthUrl = await _auth.getOAuthSignInUrl(
        provider: OAuthProvider.google,
        redirectTo: redirectTo,
      );
      final launched = await launchUrl(Uri.parse(oauthUrl.url));
      if (!launched) {
        await finish('No se pudo abrir el navegador.');
        return completer.future;
      }
      try {
        return await completer.future.timeout(const Duration(minutes: 3));
      } on TimeoutException {
        const message =
            'El inicio con Google tardó demasiado. Inténtalo de nuevo.';
        await finish(message);
        return message;
      }
    } finally {
      await subscription.cancel();
      await finish(null);
    }
  }

  String _oauthPage(bool ok) =>
      '''
<!DOCTYPE html>
<html lang="es"><head><meta charset="utf-8"><title>Kaori</title>
<style>body{font-family:Segoe UI,Arial,sans-serif;background:#070B1A;color:#fff;
display:flex;align-items:center;justify-content:center;height:100vh;margin:0}
.card{text-align:center;padding:32px}h1{font-size:20px}p{color:#9aa3b8}</style></head>
<body><div class="card"><h1>${ok ? 'Sesión iniciada en Kaori' : 'No se pudo iniciar sesión'}</h1>
<p>${ok ? 'Ya puedes cerrar esta pestaña y volver a la app.' : 'Cierra esta pestaña y vuelve a intentarlo en la app.'}</p></div></body></html>
''';

  /// Whether the Drive mirror currently has a usable token.
  bool get driveMirrorActive => _driveToken != null;

  /// Opt-in Drive mirror activation (called from Account page):
  /// requests the drive.appdata scope interactively and uploads the
  /// current lists immediately. Returns false if declined/unavailable
  /// (Google login itself is unaffected either way).
  Future<bool> enableDriveMirror() async {
    try {
      if (kIsWeb || !Platform.isAndroid) return false;
      await _ensureGoogleInit();
      final account = await GoogleSignIn.instance
          .attemptLightweightAuthentication();
      if (account == null) return false;
      final authz = await account.authorizationClient.authorizeScopes(
        _driveScopes,
      );
      _driveToken = authz.accessToken;
      _driveFileId = await _findDriveFileId(_driveToken!);
      final ok = await _uploadToDrive(_driveToken!, _drivePayload());
      return ok;
    } catch (e) {
      debugPrint('Kaori: enableDriveMirror failed -> $e');
      _driveToken = null;
      return false;
    }
  }

  /// Changes the session username (Supabase metadata + profiles
  /// row); syncs the active persona name when it owns this session.
  Future<String?> updateUsername(String name) async {
    if (!_ready) return _setupMessage;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'El nombre no puede estar vacío.';
    try {
      final res = await _auth.updateUser(
        UserAttributes(data: {'username': trimmed}),
      );
      final u = res.user ?? _supabaseUser;
      if (u != null) _setUser(_mapUser(u));
      await _ensureProfile(trimmed);
      final svc = ProfileService.instance;
      final p = svc.loaded ? svc.activeProfile : null;
      if (p != null &&
          !p.isGuest &&
          p.linkedEmail != null &&
          _user != null &&
          p.linkedEmail!.toLowerCase() == _user!.email.toLowerCase()) {
        p.name = trimmed;
        await svc.updateProfile(p);
      }
      _emitAuth();
      return null;
    } on AuthException catch (e) {
      return e.message;
    } catch (_) {
      return 'No se pudo guardar el nombre. Revisa tu conexión.';
    }
  }

  /// Links the active GUEST profile to the just-established session:
  /// - No other profile owns this account: the guest converts in
  ///   place (folder renamed to `Cuenta(<uid>)`, its local lists
  ///   merge into the cloud lists).
  /// - Another profile already owns it: the guest's folder files,
  ///   history bucket, settings and language presets merge INTO
  ///   that profile, the guest is removed and becomes active target.
  /// Returns null on success, or an error to show.
  Future<String?> linkGuestProfileToCurrentSession(LocalProfile guest) async {
    final user = _supabaseUser;
    if (user == null) return 'Inicia sesión primero.';
    final svc = ProfileService.instance;
    await svc.load();
    final email = (user.email ?? '').toLowerCase();
    if (email.isEmpty) return 'Esta cuenta no tiene correo asociado.';
    LocalProfile? existing;
    for (final p in svc.profiles) {
      if (p.id != guest.id &&
          p.linkedEmail != null &&
          p.linkedEmail!.toLowerCase() == email) {
        existing = p;
        break;
      }
    }

    if (existing == null) {
      // Capture the guest-scoped lists currently in memory so the
      // cloud merge below doesn't lose guest-only entries.
      final guestLists = <UserListType, List<_ListEntry>>{
        for (final t in UserListType.values) t: List.of(_lists[t]!),
      };
      guest.linkedEmail = user.email;
      guest.linkedUserId = user.id;
      guest.isGuest = false;
      guest.googleAvatarUrl ??= googleAvatarUrl;
      if (guest.googleAvatarUrl != null) guest.useGooglePhoto = true;
      // A freshly created default guest is still called "Invitado":
      // show the Google account's name in the profile picker.
      final gName = (currentUser?.displayName ?? '').trim();
      if ((guest.name.trim().isEmpty || guest.name.trim() == 'Invitado') &&
          gName.isNotEmpty) {
        guest.name = gName;
      }
      await svc.updateProfile(guest);
      await svc.renameAccountFolderToLinked(guest);
      _listsLoaded = false;
      _listsLoading = false;
      for (final t in UserListType.values) {
        _lists[t] = [];
      }
      await _loadLists();
      // Merge guest-only entries over the cloud result, then push.
      for (final t in UserListType.values) {
        final have = _lists[t]!.map((e) => e.slug).toSet();
        for (final e in guestLists[t]!) {
          if (!have.contains(e.slug)) {
            _lists[t]!.insert(0, e);
            await _enqueueOp({
              'op': 'upsert',
              'slug': e.slug,
              'type': t.tableValue,
              'title': e.title,
              'image': e.image,
            });
          }
        }
        _lists[t]!.sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
      }
      await _persistLocal();
      await _flushPendingOps();
      await _syncAfterChange(supabaseOk: _pendingOps.isEmpty);
      _emitAuth();
      return null;
    }

    // Merge guest INTO the existing account profile.
    await svc.mergeAccountFolders(
      guest.id,
      existing.linkedUserId ?? existing.id,
    );
    await HistoryRepository.instance.mergeBucketInto(guest.id, existing.id);
    final guestSettings = await SettingsRepository().exportProfileSettingsFor(
      guest.id,
    );
    final targetSettings = await SettingsRepository().exportProfileSettingsFor(
      existing.id,
    );
    await SettingsRepository().seedProfileSettings(existing.id, {
      ...guestSettings,
      ...targetSettings,
    });
    await AnimeLanguageStore.instance.mergeFromInto(guest.id, existing.id);
    await svc.removeProfile(guest.id);
    await svc.setActive(existing.id);
    return null;
  }

  Future<void> signOut() async {
    final signedOutEmail = _user?.email;
    _user = null;
    _driveToken = null;
    _driveFileId = null;
    _listsLoaded = false;
    for (final t in UserListType.values) {
      _lists[t] = [];
    }
    if (_ready) {
      try {
        await _auth.signOut();
      } catch (_) {}
    }
    if (!kIsWeb && Platform.isAndroid && _googleInitialized) {
      try {
        await GoogleSignIn.instance.signOut();
      } catch (_) {}
    }
    // The signed-out account leaves the device picker (its folders
    // stay archived on disk untouched).
    try {
      await ProfileService.instance.removeProfilesLinkedTo(signedOutEmail);
    } catch (_) {}
    _emitAuth();
  }

  // ---------------------------------------------------------------------------
  // Lists: local cache + Supabase `user_lists` table
  // ---------------------------------------------------------------------------

  /// Cloud sync is allowed only when the active local profile owns
  /// the current session (or profiles haven't loaded yet — legacy
  /// path). Guest/separate personas keep their lists 100% local in
  /// their Cuenta<slot> folder + a per-slot cache.
  bool get _cloudListsAllowed {
    final svc = ProfileService.instance;
    if (!svc.loaded || svc.activeProfile == null) return true;
    return !svc.activeIsSeparatePersona;
  }

  String _cacheKey() {
    if (!_cloudListsAllowed) {
      final id = ProfileService.instance.activeProfile?.id ?? 'cuenta0';
      return 'kaori_lists_v1_$id';
    }
    return 'kaori_lists_v1_${_user?.id ?? 'guest'}';
  }

  /// Re-reads lists for the now-active profile (picker selection):
  /// drops the previous persona's in-memory lists first.
  Future<void> reloadListsForActiveProfile() async {
    _listsLoaded = false;
    _listsLoading = false;
    for (final t in UserListType.values) {
      _lists[t] = [];
    }
    await _loadLists();
    _emitAuth();
  }

  /// Guest/separate-persona lists come from the visible
  /// Cuenta<slot>/listas/*.json files written by earlier exports.
  Future<void> _loadFromLocalFolder() async {
    try {
      final dir = _localListsDir();
      if (!await dir.exists()) return;
      const fileNames = {
        UserListType.favorite: 'Favoritos.json',
        UserListType.watched: 'Vistos.json',
        UserListType.watchlist: 'Deseados.json',
      };
      for (final type in UserListType.values) {
        final file = File(
          '${dir.path}${Platform.pathSeparator}${fileNames[type]}',
        );
        if (!await file.exists()) continue;
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! List) continue;
        _lists[type] =
            decoded
                .whereType<Map>()
                .map((e) => _ListEntry.fromJson(e.cast<String, dynamic>()))
                .where((e) => e.slug.isNotEmpty)
                .toList()
              ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
      }
    } catch (_) {}
  }

  Future<void> _loadLists() async {
    if (_listsLoaded || _listsLoading) return;
    _listsLoading = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey());
      if (raw != null && raw.isNotEmpty) {
        _deserialize(raw);
      } else if (!_cloudListsAllowed) {
        await _loadFromLocalFolder();
      }
      await _loadPendingOps();
      _listsLoaded = true;
      // Online refresh from the database (source of truth when
      // reachable) — only for the profile that owns the session.
      if (_cloudListsAllowed && _ready && _user != null) {
        await _pullFromSupabase();
      }
    } catch (e) {
      debugPrint('Kaori: lists load failed -> $e');
      _listsLoaded = true;
    } finally {
      _listsLoading = false;
    }
  }

  Future<void> _ensureListsLoaded() => _loadLists();

  /// Public hook for Ajustes → Datos (export) so the snapshot is fresh.
  Future<void> ensureListsLoadedForExport() => _ensureListsLoaded();

  Future<void> _pullFromSupabase() async {
    final uid = _user?.id;
    if (uid == null || !_ready) return;
    try {
      final rows = await _client
          .from('user_lists')
          .select('anime_slug, list_type, anime_title, anime_image, added_at')
          .eq('user_id', uid);
      // Merge instead of replace: local-only entries (offline adds whose
      // ops are still pending) survive, then pending ops are replayed so
      // deletions/additions made offline reach the server untouched.
      final merged = <UserListType, Map<String, _ListEntry>>{
        for (final t in UserListType.values) t: {},
      };
      for (final row in (rows as List<dynamic>).cast<Map<String, dynamic>>()) {
        final type = UserListTypeExt.fromTableValue(
          row['list_type'] as String?,
        );
        final slug = row['anime_slug'] as String?;
        if (type == null || slug == null) continue;
        final added = DateTime.tryParse(row['added_at'] as String? ?? '');
        merged[type]![slug] = _ListEntry(
          slug: slug,
          title: row['anime_title'] as String?,
          image: row['anime_image'] as String?,
          addedAtMs: added?.millisecondsSinceEpoch ?? 0,
        );
      }
      for (final t in UserListType.values) {
        for (final e in _lists[t]!) {
          merged[t]!.putIfAbsent(e.slug, () => e);
        }
      }
      for (final t in UserListType.values) {
        _lists[t] = merged[t]!.values.toList()
          ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
      }
      await _flushPendingOps();
      await _persistLocal();
      if (_pendingOps.isNotEmpty) {
        // Deleted offline but still on the server until the flush lands:
        // re-apply removals so the UI does not resurrect them meanwhile.
        for (final op in _pendingOps) {
          final type = UserListTypeExt.fromTableValue(op['type'] as String?);
          if (type == null) continue;
          if (op['op'] == 'delete') {
            _lists[type]!.removeWhere((e) => e.slug == op['slug']);
          } else if (op['op'] == 'clear') {
            for (final t in UserListType.values) {
              _lists[t] = [];
            }
          }
        }
        await _persistLocal();
      }
    } catch (e) {
      debugPrint('Kaori: lists pull failed -> $e');
    }
  }

  String _serialize() {
    return jsonEncode({
      'lists': {
        for (final t in UserListType.values)
          t.tableValue: _lists[t]!.map((e) => e.toJson()).toList(),
      },
    });
  }

  void _deserialize(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final lists = map['lists'] as Map<String, dynamic>? ?? {};
    for (final t in UserListType.values) {
      final entries = (lists[t.tableValue] as List<dynamic>?) ?? [];
      _lists[t] =
          entries
              .map((e) => _ListEntry.fromJson(e as Map<String, dynamic>))
              .where((e) => e.slug.isNotEmpty)
              .toList()
            ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
    }
  }

  Future<void> _persistLocal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey(), _serialize());
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Local visible export (Kaori/listas) + Drive mirror (Google users)
  //
  // Storage order for a user's lists:
  // 1. Supabase `user_lists` (primary, when signed in).
  // 2. Google Drive mirror — only when the user signed in WITH Google and
  //    accepted the Drive permission: private file in their appDataFolder.
  // 3. Visible local folders — only after the user accepts the consent
  //    prompt once: Android `/storage/emulated/0/Kaori/listas/`, Windows
  //    `<carpeta de instalación>/Kaori/listas/` (fallback Documentos).
  // 4. Internal cache (SharedPreferences per user) for offline badges.
  // ---------------------------------------------------------------------------

  /// Local-export consent: null = not asked yet, true/false = answered.
  Future<bool?> localExportConsent() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_kLocalConsent);
    if (value == 'yes') return true;
    if (value == 'no') return false;
    return null;
  }

  Future<void> setLocalExportConsent(bool allow) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLocalConsent, allow ? 'yes' : 'no');
    if (allow) {
      await requestAllFilesAccessIfNeeded();
      await exportLocalLists();
    }
  }

  /// Human-readable path shown in the consent prompt and Settings.
  /// Per-account folders since build 2092: `Kaori/Cuenta(<id>)/listas/`
  /// (ids are never reused; deleted profiles leave their folder as
  /// the archive).
  static String _accountFolderName() {
    final p = ProfileService.instance.activeProfile;
    if (p != null) return ProfileService.instance.folderNameFor(p);
    return ProfileService.folderNameForId('cuenta0');
  }

  static String localListsPathLabel() {
    final folder = _accountFolderName();
    if (!kIsWeb && Platform.isAndroid) {
      return '/storage/emulated/0/Kaori/$folder/listas/';
    }
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return '$exeDir\\Kaori\\$folder\\listas\\';
  }

  Directory _localListsDir() {
    final folder = _accountFolderName();
    if (!kIsWeb && Platform.isAndroid) {
      return Directory('/storage/emulated/0/Kaori/$folder/listas');
    }
    final exeDir = File(Platform.resolvedExecutable).parent;
    return Directory('${exeDir.path}/Kaori/$folder/listas');
  }

  Future<bool> hasAllFilesAccess() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _storageChannel.invokeMethod<bool>('hasAllFilesAccess') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Android: opens the system "all files access" settings for this app.
  Future<void> requestAllFilesAccessIfNeeded() async {
    if (kIsWeb || !Platform.isAndroid) return;
    if (await hasAllFilesAccess()) return;
    try {
      await _storageChannel.invokeMethod<void>('requestAllFilesAccess');
    } catch (e) {
      debugPrint('Kaori: all-files request failed -> $e');
    }
  }

  /// Writes Favoritos/Vistos/Deseados JSON files into the visible local
  /// folder. No-ops unless the user accepted the consent prompt.
  Future<bool> exportLocalLists() async {
    if (await localExportConsent() != true) return false;
    var dir = _localListsDir();
    try {
      await dir.create(recursive: true);
    } catch (_) {
      // Windows installs under Program Files may be read-only: fall back
      // to Documents\Kaori\listas.
      final docs = Platform.environment['USERPROFILE'] ?? '.';
      dir = Directory(
        '$docs${Platform.pathSeparator}Documents'
        '${Platform.pathSeparator}Kaori${Platform.pathSeparator}${_accountFolderName()}'
        '${Platform.pathSeparator}listas',
      );
      try {
        await dir.create(recursive: true);
      } catch (e) {
        debugPrint('Kaori: local export dir failed -> $e');
        return false;
      }
    }
    try {
      const fileNames = {
        UserListType.favorite: 'Favoritos.json',
        UserListType.watched: 'Vistos.json',
        UserListType.watchlist: 'Deseados.json',
      };
      for (final type in UserListType.values) {
        final entries = _lists[type]!
            .map(
              (e) => {
                'slug': e.slug,
                'title': e.title,
                'image': e.image,
                'addedAt': DateTime.fromMillisecondsSinceEpoch(
                  e.addedAtMs,
                ).toIso8601String(),
              },
            )
            .toList();
        final file = File(
          '${dir.path}${Platform.pathSeparator}${fileNames[type]}',
        );
        await file.writeAsString(
          const JsonEncoder.withIndent('  ').convert(entries),
        );
      }
      final readme = File('${dir.path}${Platform.pathSeparator}LEEME.txt');
      if (!await readme.exists()) {
        await readme.writeAsString(
          'Listas de Kaori exportadas automáticamente.\n'
          'Favoritos.json / Vistos.json / Deseados.json\n'
          'Puedes abrirlas con cualquier editor de texto.\n'
          'Si borras esta carpeta, la app la vuelve a crear si aceptaste '
          'la copia local.\n',
        );
      }
      return true;
    } catch (e) {
      debugPrint('Kaori: local export failed -> $e');
      return false;
    }
  }

  String _drivePayload() {
    return jsonEncode({
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'lists': {
        for (final t in UserListType.values)
          t.tableValue: _lists[t]!.map((e) => e.toJson()).toList(),
      },
    });
  }

  Future<String?> _findDriveFileId(String token) async {
    final uri = Uri.parse(
      'https://www.googleapis.com/drive/v3/files'
      '?spaces=appDataFolder'
      '&q=${Uri.encodeQueryComponent("name='$_driveFileName'")}'
      '&fields=files(id)',
    );
    final res = await http.get(
      uri,
      headers: {'Authorization': 'Bearer $token'},
    );
    if (res.statusCode != 200) return null;
    final map = jsonDecode(res.body) as Map<String, dynamic>;
    final files = (map['files'] as List<dynamic>?) ?? [];
    if (files.isEmpty) return null;
    return (files.first as Map<String, dynamic>)['id'] as String?;
  }

  Future<bool> _uploadToDrive(String token, String content) async {
    try {
      final boundary =
          'kaori_boundary_${DateTime.now().microsecondsSinceEpoch}';
      final metadata = jsonEncode(
        _driveFileId == null
            ? {
                'name': _driveFileName,
                'parents': ['appDataFolder'],
              }
            : {'name': _driveFileName},
      );
      final body =
          '--$boundary\r\n'
          'Content-Type: application/json; charset=UTF-8\r\n\r\n'
          '$metadata\r\n'
          '--$boundary\r\n'
          'Content-Type: application/json\r\n\r\n'
          '$content\r\n'
          '--$boundary--\r\n';
      final uri = _driveFileId == null
          ? Uri.parse(
              'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart',
            )
          : Uri.parse(
              'https://www.googleapis.com/upload/drive/v3/files/$_driveFileId?uploadType=multipart',
            );
      final headers = {
        'Authorization': 'Bearer $token',
        'Content-Type': 'multipart/related; boundary=$boundary',
      };
      final res = _driveFileId == null
          ? await http.post(uri, headers: headers, body: body)
          : await http.patch(uri, headers: headers, body: body);
      if (res.statusCode == 200 || res.statusCode == 201) {
        if (_driveFileId == null) {
          final map = jsonDecode(res.body) as Map<String, dynamic>;
          _driveFileId = map['id'] as String?;
        }
        return true;
      }
      debugPrint('Kaori: drive upload ${res.statusCode} ${res.body}');
      return false;
    } catch (e) {
      debugPrint('Kaori: drive upload failed -> $e');
      return false;
    }
  }

  // --- Pending Supabase ops (offline queue, replayed on pull) ---------------

  String _opsCacheKey() => 'kaori_pending_ops_${_user?.id ?? 'guest'}';

  Future<void> _loadPendingOps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_opsCacheKey());
      _pendingOps.clear();
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw) as List<dynamic>;
        for (final e in list) {
          _pendingOps.add((e as Map).cast<String, dynamic>());
        }
      }
    } catch (_) {}
  }

  Future<void> _persistPendingOps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_opsCacheKey(), jsonEncode(_pendingOps));
    } catch (_) {}
  }

  Future<void> _enqueueOp(Map<String, dynamic> op) async {
    final key = jsonEncode(op);
    if (_pendingOps.any((o) => jsonEncode(o) == key)) return;
    _pendingOps.add(op);
    await _persistPendingOps();
  }

  Future<void> _dequeueOp(Map<String, dynamic> op) async {
    final key = jsonEncode(op);
    _pendingOps.removeWhere((o) => jsonEncode(o) == key);
    await _persistPendingOps();
  }

  Future<bool> _executeOp(Map<String, dynamic> op) async {
    final uid = _user?.id;
    if (uid == null || !_ready) return false;
    try {
      final kind = op['op'] as String? ?? 'upsert';
      if (kind == 'clear') {
        await _client.from('user_lists').delete().eq('user_id', uid);
        return true;
      }
      final type = UserListTypeExt.fromTableValue(op['type'] as String?);
      final slug = op['slug'] as String?;
      if (type == null || slug == null) return true;
      if (kind == 'delete') {
        await _client
            .from('user_lists')
            .delete()
            .eq('user_id', uid)
            .eq('anime_slug', slug)
            .eq('list_type', type.tableValue);
      } else {
        await _client.from('user_lists').upsert({
          'user_id': uid,
          'anime_slug': slug,
          'list_type': type.tableValue,
          'anime_title': op['title'],
          'anime_image': op['image'],
        }, onConflict: 'user_id,anime_slug,list_type');
      }
      return true;
    } catch (e) {
      debugPrint('Kaori: pending op failed -> $e');
      return false;
    }
  }

  Future<void> _flushPendingOps() async {
    if (_pendingOps.isEmpty || !_ready) return;
    for (final op in [..._pendingOps]) {
      if (await _executeOp(op)) {
        _pendingOps.remove(op);
      }
    }
    await _persistPendingOps();
  }

  /// Syncs the current lists to every available backend and records the
  /// per-backend result in [lastSyncReport] for user notices. Full-state
  /// writes (Drive file / local files) mean any later success replays
  /// everything — nothing is ever lost between backends.
  Future<SyncReport> _syncAfterChange({bool? supabaseOk}) async {
    bool? driveOk;
    if (_cloudListsAllowed && _driveToken != null && _user != null) {
      try {
        _driveFileId ??= await _findDriveFileId(_driveToken!);
        driveOk = await _uploadToDrive(_driveToken!, _drivePayload());
      } catch (_) {
        driveOk = false;
      }
    }
    bool? localOk;
    if (await localExportConsent() == true) {
      localOk = await exportLocalLists();
    }
    final report = SyncReport(
      supabase: supabaseOk,
      drive: driveOk,
      local: localOk,
    );
    lastSyncReport = report;
    syncReportNotifier.value = report;
    return report;
  }

  // --- Backup export/import ---------------------------------------------------

  /// Full lists snapshot for backup files (see Ajustes → Datos).
  Map<String, dynamic> exportListsData() => {
    'version': 1,
    'exportedAt': DateTime.now().toIso8601String(),
    'lists': {
      for (final t in UserListType.values)
        t.tableValue: _lists[t]!.map((e) => e.toJson()).toList(),
    },
  };

  /// Replaces every list with [data] (from [exportListsData]) and syncs
  /// the result to Supabase (clear + upserts), Drive mirror and the
  /// visible local folders. Returns the per-backend report.
  Future<SyncReport> importListsData(Map<String, dynamic> data) async {
    await _ensureListsLoaded();
    final lists = (data['lists'] as Map?)?.cast<String, dynamic>() ?? {};
    for (final t in UserListType.values) {
      final entries = (lists[t.tableValue] as List<dynamic>?) ?? [];
      _lists[t] =
          entries
              .map(
                (e) => _ListEntry.fromJson((e as Map).cast<String, dynamic>()),
              )
              .where((e) => e.slug.isNotEmpty)
              .toList()
            ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
    }
    await _persistLocal();
    bool? supabaseOk;
    if (_cloudListsAllowed && _ready && _user != null) {
      supabaseOk = true;
      await _enqueueOp({'op': 'clear'});
      for (final t in UserListType.values) {
        for (final e in _lists[t]!) {
          await _enqueueOp({
            'op': 'upsert',
            'slug': e.slug,
            'type': t.tableValue,
            'title': e.title,
            'image': e.image,
          });
        }
      }
      await _flushPendingOps();
      supabaseOk = _pendingOps.isEmpty;
    }
    final report = await _syncAfterChange(supabaseOk: supabaseOk);
    _emitAuth();
    return report;
  }

  // --- Public lists API (same shape the UI already consumes) ----------------

  Future<bool> inList(String slug, UserListType type) async {
    await _ensureListsLoaded();
    return _lists[type]!.any((e) => e.slug == slug);
  }

  Future<bool> addToList(
    String slug,
    UserListType type, {
    String? animeTitle,
    String? animeImage,
  }) async {
    await _ensureListsLoaded();
    final cloud = _cloudListsAllowed;
    if (cloud && _user == null) return false;
    final list = _lists[type]!;
    if (!list.any((e) => e.slug == slug)) {
      list.insert(
        0,
        _ListEntry(
          slug: slug,
          title: animeTitle,
          image: animeImage,
          addedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    await _persistLocal();
    if (!cloud) {
      // Guest/separate persona: local cache + visible CuentaN folder
      // only — never the signed-in account's cloud lists.
      _emitAuth();
      await _syncAfterChange(supabaseOk: null);
      return true;
    }
    final op = {
      'op': 'upsert',
      'slug': slug,
      'type': type.tableValue,
      'title': animeTitle,
      'image': animeImage,
    };
    await _enqueueOp(op);
    bool? supabaseOk;
    if (_ready) {
      supabaseOk = await _executeOp(op);
      if (supabaseOk) await _dequeueOp(op);
    }
    _emitAuth();
    await _syncAfterChange(supabaseOk: supabaseOk);
    return true;
  }

  Future<bool> removeFromList(String slug, UserListType type) async {
    await _ensureListsLoaded();
    final uid = _user?.id;
    _lists[type]!.removeWhere((e) => e.slug == slug);
    await _persistLocal();
    if (!_cloudListsAllowed) {
      _emitAuth();
      await _syncAfterChange(supabaseOk: null);
      return false;
    }
    final op = {'op': 'delete', 'slug': slug, 'type': type.tableValue};
    await _enqueueOp(op);
    bool? supabaseOk;
    if (_ready && uid != null) {
      supabaseOk = await _executeOp(op);
      if (supabaseOk) await _dequeueOp(op);
    }
    _emitAuth();
    await _syncAfterChange(supabaseOk: supabaseOk);
    return false;
  }

  Future<bool> toggleInList(
    String slug,
    UserListType type, {
    String? animeTitle,
    String? animeImage,
  }) async {
    if (await inList(slug, type)) {
      return removeFromList(slug, type);
    }
    return addToList(
      slug,
      type,
      animeTitle: animeTitle,
      animeImage: animeImage,
    );
  }

  /// All anime the current user has in [type], newest first.
  /// Each row: {anime_slug, anime_title, anime_image}.
  Future<List<Map<String, dynamic>>> getUserList(UserListType type) async {
    await _ensureListsLoaded();
    if (_user == null) return const [];
    return _lists[type]!
        .map(
          (e) => <String, dynamic>{
            'anime_slug': e.slug,
            'anime_title': e.title ?? e.slug,
            'anime_image': e.image,
            'added_at': DateTime.fromMillisecondsSinceEpoch(
              e.addedAtMs,
            ).toIso8601String(),
          },
        )
        .toList();
  }

  /// For a batch of slugs, which lists each one is in.
  Future<Map<String, Set<UserListType>>> listsForSlugs(
    List<String> slugs,
  ) async {
    await _ensureListsLoaded();
    if (_user == null || slugs.isEmpty) return {};
    final wanted = slugs.toSet();
    final map = <String, Set<UserListType>>{};
    for (final t in UserListType.values) {
      for (final e in _lists[t]!) {
        if (wanted.contains(e.slug)) {
          map.putIfAbsent(e.slug, () => {}).add(t);
        }
      }
    }
    return map;
  }
}
