import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/update_checker.dart';

/// Downloads an update in the BACKGROUND (non-modal progress banner:
/// the user keeps using the app) and, when the download finishes,
/// takes them to the installation screen:
/// - Windows: opens the setup GUI (the app stays open until the
///   installer closes it while installing).
/// - Android: opens the downloaded APK with the system installer
///   (falling back to the browser download if the file can't open).
Future<void> startUpdate(BuildContext context, ReleaseAsset asset) async {
  final messenger = ScaffoldMessenger.of(context);
  final isWindows = !kIsWeb && Platform.isWindows;
  final ext = isWindows ? '.exe' : '.apk';
  final file = File('${Directory.systemTemp.path}\\kaori-update$ext');
  final progress = ValueNotifier<double?>(null);
  var cancelled = false;

  messenger.showSnackBar(
    SnackBar(
      duration: const Duration(hours: 1),
      content: ValueListenableBuilder<double?>(
        valueListenable: progress,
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
        if (total > 0) progress.value = received / total;
      }
    } finally {
      await sink.close();
      client.close(force: true);
    }
    messenger.hideCurrentSnackBar();
    progress.dispose();
    if (cancelled) {
      try {
        await file.delete();
      } catch (_) {}
      return;
    }
    if (isWindows) {
      // Installation screen: the setup GUI takes over from here (it
      // closes this app instance while installing).
      await Process.start(file.path, [], mode: ProcessStartMode.detached);
    } else {
      final opened = await launchUrl(
        Uri.file(file.path),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) {
        await launchUrl(
          Uri.parse(asset.downloadUrl),
          mode: LaunchMode.externalApplication,
        );
      }
    }
  } catch (e) {
    messenger.hideCurrentSnackBar();
    progress.dispose();
    if (!cancelled) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo descargar la actualización: $e')),
      );
    }
  }
}
