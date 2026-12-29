import 'dart:io';

import 'package:flutter/material.dart';

/// A user's avatar: local-file photo first (device-only), then a URL
/// photo (Google custom or Supabase-stored URL), else their initial
/// letter on a solid color (their progress-bar color in rooms).
class UserAvatar extends StatelessWidget {
  final String? name;
  final String? url;
  final String? localPath;
  final double size;

  /// Fallback background (the person's bar color in the player).
  final Color? fallbackColor;

  const UserAvatar({
    super.key,
    this.name,
    this.url,
    this.localPath,
    this.size = 36,
    this.fallbackColor,
  });

  String get _initial {
    final n = (name ?? '').trim();
    if (n.isEmpty) return '?';
    return n.substring(0, 1).toUpperCase();
  }

  Widget _fallback(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = fallbackColor ?? scheme.primaryContainer;
    return Container(
      width: size,
      height: size,
      color: bg,
      alignment: Alignment.center,
      child: Text(
        _initial,
        style: TextStyle(
          fontSize: size * 0.45,
          fontWeight: FontWeight.w700,
          color: fallbackColor != null ? const Color(0xFF10131A) : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final path = localPath;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      if (file.existsSync()) {
        return ClipOval(
          child: SizedBox(
            width: size,
            height: size,
            child: Image.file(
              file,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _fallback(context),
            ),
          ),
        );
      }
    }
    final u = url;
    if (u != null && u.isNotEmpty && u.startsWith('http')) {
      return ClipOval(
        child: SizedBox(
          width: size,
          height: size,
          child: Image.network(
            u,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _fallback(context),
            loadingBuilder: (context, child, progress) =>
                progress == null ? child : _fallback(context),
          ),
        ),
      );
    }
    return ClipOval(child: _fallback(context));
  }
}
