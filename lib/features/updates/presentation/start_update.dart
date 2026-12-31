import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/update_checker.dart';

/// Live download state shared with Ajustes → Actualizaciones: while
/// an update downloads in the background, Settings shows the same
/// progress there.
final ValueNotifier<double?> updateDownloadProgress = ValueNotifier(null);
final ValueNotifier<bool> updateDownloading = ValueNotifier(false);

/// Downloads an update in the BACKGROUND (non-modal progress banner:
/// the user keeps using the app) and, when the download finishes,
/// takes them to the installation screen:
/// - Windows: opens the setup GUI directly (the app stays open until
///   the installer closes it while installing). If the launch fails,
///   a persistent banner offers "Instalar ahora" to retry.
/// - Android: opens the system installer from inside the app
///   (FileProvider channel), falling back to the browser download.
Future<void> startUpdate(BuildContext context, ReleaseAsset asset) async {
  final messenger = ScaffoldMessenger.of(context);
  final isWindows = !kIsWeb && Platform.isWindows;
  final ext = isWindows ? '.exe' : '.apk';
  final file = File('${Directory.systemTemp.path}\\kaori-update$ext');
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
    if (isWindows) {
      final launched = await _launchInstaller(file.path);
      if (!launched) {
        messenger.showSnackBar(
          SnackBar(
            duration: const Duration(hours: 1),
            content: const Text(
              'Actualización descargada. Toca para abrir el instalador.',
            ),
            action: SnackBarAction(
              label: 'Instalar ahora',
              onPressed: () => _launchInstaller(file.path),
            ),
          ),
        );
      }
    } else {
      final opened = await _openAndroidInstaller(file.path);
      if (!opened) {
        await launchUrl(
          Uri.parse(asset.downloadUrl),
          mode: LaunchMode.externalApplication,
        );
      }
    }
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

Future<bool> _openAndroidInstaller(String path) async {
  try {
    const channel = MethodChannel('com.kaori.yd/installer');
    final ok = await channel.invokeMethod<bool>('installApk', {'path': path});
    if (ok == true) return true;
  } catch (_) {}
  try {
    return await launchUrl(
      Uri.file(path),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}
