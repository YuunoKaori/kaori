import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../data/update_checker.dart';

/// Starts an update for the current platform.
///
/// Windows: downloads the setup .exe to %TEMP% and installs it
/// SILENTLY (Inno /VERYSILENT, same AppId → in-place update), then
/// relaunches the updated app automatically. No installer clicks.
/// Other platforms: opens the asset URL (the browser handles the download).
Future<void> startUpdate(BuildContext context, ReleaseAsset asset) async {
  if (!kIsWeb && Platform.isWindows) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(child: Text('Descargando la actualización…')),
          ],
        ),
      ),
    );
    try {
      final file = File('${Directory.systemTemp.path}\\kaori-update-setup.exe');
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      try {
        final request = await client.getUrl(Uri.parse(asset.downloadUrl));
        final response = await request.close();
        final sink = file.openWrite();
        await response.pipe(sink);
        await sink.close();
      } finally {
        client.close();
      }
      if (context.mounted) Navigator.pop(context);
      // Silent install + self-restart: the installer closes the
      // running app (CloseApplications), replaces files, then the
      // PowerShell chain relaunches the updated app. Per-user
      // install ({localappdata}) needs no elevation.
      final exePath = Platform.resolvedExecutable;
      final script =
          "Start-Process -FilePath '${file.path.replaceAll("'", "''")}' "
          "-ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART' -Wait; "
          "Start-Process -FilePath '${exePath.replaceAll("'", "''")}'";
      await Process.start('powershell', [
        '-NoProfile',
        '-Command',
        script,
      ], mode: ProcessStartMode.detached);
      await windowManager.close();
    } catch (_) {
      if (context.mounted) Navigator.pop(context);
      if (context.mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Error al descargar'),
            content: const Text(
              'No se pudo descargar el instalador. Inténtalo de nuevo o '
              'descárgalo manualmente desde GitHub.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cerrar'),
              ),
            ],
          ),
        );
      }
    }
    return;
  }
  await launchUrl(
    Uri.parse(asset.downloadUrl),
    mode: LaunchMode.externalApplication,
  );
}
