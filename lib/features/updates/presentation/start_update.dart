import 'dart:io';

import 'package:aniku/core/config/app_config.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/update_checker.dart';

/// Live download state shared with Ajustes → Actualizaciones: while
/// an update downloads in the background, Settings shows the same
/// progress there.
final ValueNotifier<double?> updateDownloadProgress = ValueNotifier(null);
final ValueNotifier<bool> updateDownloading = ValueNotifier(false);

/// A fully downloaded update file awaiting installation (system
/// installer cancelled, Android install permission pending, or the
/// app was restarted before installing). Persisted across restarts:
/// Ajustes → Actualizaciones and the startup prompt offer to INSTALL
/// this file instead of downloading again. Deleted automatically once
/// the installed app reaches that version.
final ValueNotifier<String?> updateDownloadedFile = ValueNotifier(null);
final ValueNotifier<String?> updateDownloadedVersion = ValueNotifier(null);

const _kFilePath = 'update_file_path';
const _kFileVersion = 'update_file_version';
const _installerChannel = MethodChannel('com.kaori.yd/installer');

/// Whether [version] is already downloaded and ready to install.
bool downloadedForVersion(String version) {
  final path = updateDownloadedFile.value;
  if (path == null || updateDownloadedVersion.value != version) return false;
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

/// Restores a pending downloaded update from the previous session and
/// cleans up files whose version is already installed (the update
/// succeeded before the restart). Safe to call more than once.
Future<void> restoreDownloadedUpdate() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final path = prefs.getString(_kFilePath);
    final version = prefs.getString(_kFileVersion);
    if (path == null || version == null) return;
    final file = File(path);
    // Downloads from the broken build used a backslash path inside
    // code_cache (not covered by the FileProvider): discard them.
    if (!kIsWeb && Platform.isAndroid && path.contains('\\')) {
      try {
        if (file.existsSync()) await file.delete();
      } catch (_) {}
      await prefs.remove(_kFilePath);
      await prefs.remove(_kFileVersion);
      return;
    }
    final stillPending = UpdateInfo(
      version: version,
    ).isNewerThan(AppConfig.appVersion);
    if (!stillPending || !file.existsSync()) {
      // Already installed (or gone): remove the stale file for good.
      try {
        if (file.existsSync()) await file.delete();
      } catch (_) {}
      await prefs.remove(_kFilePath);
      await prefs.remove(_kFileVersion);
      updateDownloadedFile.value = null;
      updateDownloadedVersion.value = null;
      return;
    }
    updateDownloadedFile.value = path;
    updateDownloadedVersion.value = version;
  } catch (_) {}
}

Future<void> _persistDownloaded(String path, String version) async {
  updateDownloadedFile.value = path;
  updateDownloadedVersion.value = version;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kFilePath, path);
    await prefs.setString(_kFileVersion, version);
  } catch (_) {}
}

/// Downloads an update in the BACKGROUND (non-modal progress banner:
/// the user keeps using the app) and, when the download finishes,
/// opens the platform installer directly:
/// - Windows: launches the downloaded setup exe (the bootstrapper
///   closes the app itself while installing, then deletes the temp
///   setup copy).
/// - Android: opens the SYSTEM installer for the downloaded APK from
///   inside the app (FileProvider). If the "install from unknown
///   sources" grant is missing, the system settings screen for it is
///   opened first; the downloaded file is kept (persisted) and both
///   Ajustes and the next startup prompt offer to retry installing
///   it. The browser/WebView is NEVER used for updates.
Future<void> startUpdate(
  BuildContext context,
  ReleaseAsset asset, {
  required String version,
}) async {
  // Single flight: a second tap must not restart the same download.
  if (updateDownloading.value) return;
  final messenger = ScaffoldMessenger.of(context);
  final isWindows = !kIsWeb && Platform.isWindows;
  final ext = isWindows ? '.exe' : '.apk';
  // Android: Directory.systemTemp is code_cache, which the FileProvider
  // does not cover ("Failed to find configured root"). Use the app
  // cache dir (cache-path in file_paths.xml) and a '/' separator —
  // '\' becomes a literal filename character on Linux.
  Directory dir;
  if (!kIsWeb && Platform.isAndroid) {
    try {
      dir = await getApplicationCacheDirectory();
    } catch (_) {
      dir = Directory.systemTemp;
    }
  } else {
    dir = Directory.systemTemp;
  }
  final file = File('${dir.path}/kaori-update$ext');
  var cancelled = false;

  updateDownloading.value = true;
  updateDownloadProgress.value = null;
  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(hours: 1),
      content: ValueListenableBuilder<double?>(
        valueListenable: updateDownloadProgress,
        builder: (_, p, _) => Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                p == null
                    ? 'Descargando actualización en segundo plano…'
                    : 'Descargando actualización… ${(p * 100).round()}%',
              ),
            ),
          ],
        ),
      ),
      action: SnackBarAction(
        label: 'Cancelar',
        onPressed: () => cancelled = true,
      ),
    ),
  );

  try {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    final request = await client.getUrl(Uri.parse(asset.downloadUrl));
    final response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final total = response.contentLength;
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response) {
        if (cancelled) break;
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) updateDownloadProgress.value = received / total;
      }
    } finally {
      await sink.close();
      client.close(force: true);
    }
    messenger.hideCurrentSnackBar();
    if (cancelled) {
      try {
        await file.delete();
      } catch (_) {}
      return;
    }
    // Integrity gate: a truncated download must never be launched.
    if (total > 0 && received != total) {
      throw const HttpException('Descarga incompleta');
    }
    await _persistDownloaded(file.path, version);
    await _installWithMessenger(messenger);
  } catch (e) {
    messenger.hideCurrentSnackBar();
    if (!cancelled) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo descargar la actualización: $e')),
      );
    }
  } finally {
    updateDownloading.value = false;
    updateDownloadProgress.value = null;
  }
}

/// Opens the platform installer for the already-downloaded update.
/// Used right after a download and by Ajustes → Actualizaciones →
/// "Instalar actualización descargada" (retry after cancelling the
/// system installer or after granting the Android install permission).
Future<void> installDownloaded(BuildContext context) async {
  await _installWithMessenger(ScaffoldMessenger.of(context));
}

Future<void> _installWithMessenger(ScaffoldMessengerState messenger) async {
  final path = updateDownloadedFile.value;
  if (path == null) return;
  if (!kIsWeb && Platform.isWindows) {
    final launched = await _launchInstaller(path);
    if (!launched) {
      _showInstallBanner(
        messenger,
        'Actualización descargada. Toca para abrir el instalador.',
      );
      return;
    }
    // The setup is on screen: close Kaori itself right away so the
    // installer owns the machine (files replaced, no session left
    // running behind it). The detached setup survives our exit.
    debugPrint('Kaori: closing app for windows update install');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    exit(0);
  }
  if (!kIsWeb && Platform.isAndroid) {
    final outcome = await _tryAndroidInstall(path);
    debugPrint('Kaori: android install outcome=$outcome path=$path');
    switch (outcome) {
      case _AndroidInstall.opened:
        break; // system installer is on screen; cleanup happens next launch
      case _AndroidInstall.needsPermission:
        _showInstallBanner(
          messenger,
          'Kaori necesita tu permiso para instalar actualizaciones. '
          'Actívalo en la pantalla del sistema y luego toca Instalar.',
        );
      case _AndroidInstall.failed:
        _showInstallBanner(
          messenger,
          'No se pudo abrir el instalador del sistema. La actualización '
          'ya está descargada: toca Instalar para reintentar.',
        );
    }
  }
}

void _showInstallBanner(ScaffoldMessengerState messenger, String message) {
  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(hours: 1),
      content: Text(message),
      action: SnackBarAction(
        label: 'Instalar',
        // NOTE: reuse the captured messenger directly. Calling
        // ScaffoldMessenger.of(messenger.context) throws — the
        // messenger's own context has no ScaffoldMessenger ancestor.
        onPressed: () => _installWithMessenger(messenger),
      ),
    ),
  );
}

Future<bool> _launchInstaller(String path) async {
  try {
    await Process.start(path, [], mode: ProcessStartMode.detached);
    debugPrint('Kaori: update installer launched: $path');
    return true;
  } catch (e) {
    debugPrint('Kaori: update installer launch failed: $e');
    return false;
  }
}

enum _AndroidInstall { opened, needsPermission, failed }

Future<_AndroidInstall> _tryAndroidInstall(String path) async {
  bool canInstall;
  try {
    canInstall =
        await _installerChannel.invokeMethod<bool>('canInstall') ?? false;
  } catch (e) {
    debugPrint('Kaori: canInstall channel failed: $e');
    return _AndroidInstall.failed;
  }
  debugPrint('Kaori: canInstall=$canInstall');
  if (!canInstall) {
    try {
      await _installerChannel.invokeMethod<bool>('openInstallPermission');
    } catch (e) {
      debugPrint('Kaori: openInstallPermission failed: $e');
    }
    return _AndroidInstall.needsPermission;
  }
  try {
    final ok = await _installerChannel.invokeMethod<bool>('installApk', {
      'path': path,
    });
    debugPrint('Kaori: installApk result=$ok');
    return ok == true ? _AndroidInstall.opened : _AndroidInstall.failed;
  } catch (e) {
    debugPrint('Kaori: installApk channel failed: $e');
    return _AndroidInstall.failed;
  }
}
