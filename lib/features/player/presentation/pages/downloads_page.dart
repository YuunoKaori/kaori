import 'dart:async';

import 'package:flutter/material.dart';

import 'package:aniku/features/player/data/download_service.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';

import 'offline_player_page.dart';
import 'player_page.dart';

/// Ajustes → Descargas: the per-account download queue (Ukiku-style):
/// active downloads with progress and pause/resume/cancel, then
/// completed and failed items.
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final DownloadService _service = DownloadService.instance;

  @override
  void initState() {
    super.initState();
    _service.addListener(_rebuild);
    unawaited(_service.load());
  }

  @override
  void dispose() {
    _service.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  String _statusLabel(DownloadItem i) => switch (i.status) {
    DownloadStatus.queued => 'En cola',
    DownloadStatus.downloading => 'Descargando',
    DownloadStatus.paused => 'Pausada',
    DownloadStatus.completed => 'Completada',
    DownloadStatus.failed => 'Falló',
  };

  String _speed(double bytesPerSec) {
    if (bytesPerSec >= 1024 * 1024) {
      return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytesPerSec / 1024).toStringAsFixed(0)} KB';
  }

  String _size(int bytes) {
    if (bytes <= 0) return '—';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  Widget _itemTile(DownloadItem item) {
    final active =
        item.status == DownloadStatus.downloading ||
        item.status == DownloadStatus.paused ||
        item.status == DownloadStatus.queued;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${item.title} · Ep. ${item.episode}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Chip(
                  label: Text(
                    _statusLabel(item),
                    style: const TextStyle(fontSize: 11),
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${item.serverName} · ${item.languageType}'
              '${item.status == DownloadStatus.downloading && item.speedBytesPerSec > 0 ? ' · ${_speed(item.speedBytesPerSec)}/s' : ''}'
              '${item.totalBytes > 0 ? ' · ${_size(item.downloadedBytes)} / ${_size(item.totalBytes)}' : ''}'
              '${item.isHls ? ' · HLS→MP4' : ''}'
              '${item.ownerProfileId != null && item.ownerProfileId != DownloadService.instance.currentProfileIdForDisplay ? ' · otra cuenta' : ''}',
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (item.error != null) ...[
              const SizedBox(height: 4),
              Text(
                item.error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, color: Colors.redAccent),
              ),
            ],
            if (active) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: item.progress.clamp(0, 1)),
              const SizedBox(height: 4),
              Text(
                '${(item.progress * 100).toStringAsFixed(0)}%',
                style: const TextStyle(fontSize: 12),
              ),
            ],
            if (item.filePath != null) ...[
              const SizedBox(height: 4),
              Text(
                item.filePath!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                if (item.status == DownloadStatus.downloading)
                  TextButton.icon(
                    onPressed: () => unawaited(_service.pause(item.id)),
                    icon: const Icon(Icons.pause, size: 18),
                    label: const Text('Pausar'),
                  ),
                if (item.status == DownloadStatus.paused)
                  TextButton.icon(
                    onPressed: () => unawaited(_service.resume(item.id)),
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('Reanudar'),
                  ),
                if (item.status == DownloadStatus.failed)
                  TextButton.icon(
                    onPressed: () async {
                      await _service.remove(item.id);
                      if (!mounted) return;
                      unawaited(
                        _service.enqueue(
                          slug: item.slug,
                          title: item.title,
                          episode: item.episode,
                        ),
                      );
                    },
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Reintentar'),
                  ),
                if (item.status == DownloadStatus.completed &&
                    item.filePath != null)
                  TextButton.icon(
                    onPressed: () async {
                      if (!await downloadedFileExists(item.filePath)) {
                        if (!mounted) return;
                        ScaffoldMessenger.of(context)
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            const SnackBar(
                              content: Text(
                                'El archivo ya no está en la carpeta de descargas.',
                              ),
                            ),
                          );
                        return;
                      }
                      if (!mounted) return;
                      unawaited(
                        Navigator.push<void>(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => PlayerPage(
                              slug: item.slug,
                              episodeNumber: item.episode,
                              filePath: item.filePath,
                              offlineTitle: item.title,
                              offlineCoverUrl: item.coverUrl,
                              offlineLanguage: item.languageType,
                            ),
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('Ver'),
                  ),
                const Spacer(),
                if (active)
                  TextButton.icon(
                    onPressed: () => unawaited(_service.remove(item.id)),
                    icon: const Icon(Icons.cancel_outlined, size: 18),
                    label: const Text('Cancelar'),
                  )
                else
                  TextButton.icon(
                    onPressed: () =>
                        unawaited(_service.remove(item.id, deleteFile: true)),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Quitar'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _service.items;
    final active = items
        .where(
          (i) =>
              i.status == DownloadStatus.downloading ||
              i.status == DownloadStatus.paused ||
              i.status == DownloadStatus.queued,
        )
        .toList();
    // Own completed + other profiles' completed (shared folder).
    final completed = _service.allCompleted;
    final failed = items
        .where((i) => i.status == DownloadStatus.failed)
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cola de descarga'),
        actions: [
          if (completed.isNotEmpty || failed.isNotEmpty)
            TextButton(
              onPressed: () => unawaited(_service.clearFinished()),
              child: const Text('Limpiar'),
            ),
        ],
      ),
      body: items.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    KaoriIcon(KaoriIconKind.download, size: 48),
                    SizedBox(height: 14),
                    Text('Sin descargas todavía.', textAlign: TextAlign.center),
                    SizedBox(height: 6),
                    Text(
                      'Descarga episodios desde la ficha del anime '
                      '(botón Descargar) o desde el reproductor.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
              children: [
                if (active.isNotEmpty) ...[
                  const Text(
                    'En curso',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  for (final i in active) _itemTile(i),
                ],
                if (completed.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'Completadas',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  for (final i in completed) _itemTile(i),
                ],
                if (failed.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'Fallidas',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  for (final i in failed) _itemTile(i),
                ],
              ],
            ),
    );
  }
}
