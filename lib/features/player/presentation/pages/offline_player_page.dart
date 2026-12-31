import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../radio/data/radio_service.dart';

/// Minimal player for downloaded episodes (local files, works fully
/// offline). Uses media_kit/mpv on every platform.
class OfflinePlayerPage extends StatefulWidget {
  final String filePath;
  final String title;

  const OfflinePlayerPage({
    super.key,
    required this.filePath,
    required this.title,
  });

  @override
  State<OfflinePlayerPage> createState() => _OfflinePlayerPageState();
}

class _OfflinePlayerPageState extends State<OfflinePlayerPage> {
  late final Player _player;
  late final VideoController _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _controller = VideoController(_player);
    _open();
  }

  Future<void> _open() async {
    unawaited(RadioService.instance.pausePlayback());
    try {
      final uri = Uri.file(widget.filePath);
      await _player.open(Media(uri.toString()), play: true);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: _failed
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No se pudo reproducir este archivo.\n'
                  'Verifica que siga en la carpeta de descargas.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70),
                ),
              ),
            )
          : Video(controller: _controller, fit: BoxFit.contain, wakelock: true),
    );
  }
}

/// True when [path] exists on disk (used by the downloads queue UI).
Future<bool> downloadedFileExists(String? path) async {
  if (path == null || path.isEmpty) return false;
  try {
    return await File(path).exists();
  } catch (_) {
    return false;
  }
}
