import 'package:flutter/material.dart';

import 'sao_panel.dart';

/// SAO-style label system: flat corner tags with NO margin (flush to the
/// cover edges), sharp corners and a solid color per meaning.
///
/// Type colors: Película = red, TV Anime = cyan, Especial = orange,
/// OVA = pink, ONA = purple. Status colors: En emisión = lime green,
/// Finalizado = light grey, Próximamente = amber.
class SaoColors {
  SaoColors._();

  static const Color navy = Color(0xFF070B1A);
  static const Color navyPanel = Color(0xFF0D1428);
  static const Color cyan = Color(0xFF00E5FF);
  static const Color lime = Color(0xFFA6FF00);
  static const Color movieRed = Color(0xFFFF2D55);
  static const Color specialOrange = Color(0xFFFF9F1C);
  static const Color ovaPink = Color(0xFFFF6EC7);
  static const Color onaPurple = Color(0xFFB388FF);
  static const Color finishedGrey = Color(0xFFD7DBE2);
  static const Color upcomingAmber = Color(0xFFFFC400);

  /// Season colors: Verano = yellow, Invierno = dark blue,
  /// Primavera = soft green, Otoño = orange.
  static Color seasonColor(String? season) {
    switch (season?.toLowerCase().trim()) {
      case 'verano':
        return const Color(0xFFFFD740);
      case 'invierno':
        return const Color(0xFF1E5AA8);
      case 'primavera':
        return const Color(0xFF69F0AE);
      case 'otoño':
      case 'otono':
        return const Color(0xFFFB8C00);
      default:
        return cyan;
    }
  }

  /// Hairline border color for a cover, derived from its type.
  static Color typeColor(String? type) => typeInfo(type).color;

  static ({Color color, Color onColor, String label}) typeInfo(String? type) {
    final t = _normalize(type);
    if (t.contains('pelicula') || t.contains('movie')) {
      return (
        color: movieRed,
        onColor: Colors.white,
        label: _displayLabel(type, 'PELÍCULA'),
      );
    }
    if (t.contains('ova')) {
      return (
        color: ovaPink,
        onColor: const Color(0xFF2A0A1E),
        label: _displayLabel(type, 'OVA'),
      );
    }
    if (t.contains('ona')) {
      return (
        color: onaPurple,
        onColor: const Color(0xFF1D0A38),
        label: _displayLabel(type, 'ONA'),
      );
    }
    if (t.contains('especial') || t.contains('special')) {
      return (
        color: specialOrange,
        onColor: const Color(0xFF2E1A00),
        label: _displayLabel(type, 'ESPECIAL'),
      );
    }
    // TV / Serie / Anime / anything else: cyan.
    return (
      color: cyan,
      onColor: const Color(0xFF00222B),
      label: _displayLabel(type, 'TV ANIME'),
    );
  }

  /// Normalizes the many spellings coming from the site
  /// ("TV", "Anime", "Serie", "Película", "emision", "En emisión"...).
  static String normalizeKey(String? value) => _normalize(value);

  static ({Color color, Color onColor, String? label}) statusInfo(
    String? status,
  ) {
    final s = _normalize(status);
    if (s.isEmpty || s == 'unknown' || s == 'desconocido') {
      return (color: finishedGrey, onColor: Colors.black87, label: null);
    }
    if (s.contains('emision') ||
        s.contains('airing') ||
        s.contains('emitiendo')) {
      return (color: lime, onColor: const Color(0xFF1E3300), label: 'EMISIÓN');
    }
    if (s.contains('proxim') ||
        s.contains('upcoming') ||
        s.contains('pronto')) {
      return (
        color: upcomingAmber,
        onColor: const Color(0xFF332500),
        label: 'PRÓXIMAMENTE',
      );
    }
    // finalizado / finished / default
    return (
      color: finishedGrey,
      onColor: const Color(0xFF23262E),
      label: 'FINALIZADO',
    );
  }

  static String _normalize(String? value) {
    if (value == null) return '';
    var s = value.toLowerCase().trim();
    const replacements = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ñ': 'n',
      'ü': 'u',
    };
    for (final entry in replacements.entries) {
      s = s.replaceAll(entry.key, entry.value);
    }
    return s;
  }

  static String _displayLabel(String? type, String fallback) {
    final raw = type?.trim();
    if (raw == null || raw.isEmpty) return fallback;
    // Keep short canonical badges as the site shows them ("TV", "OVA"),
    // but never let a long phrase overflow a phone-sized cover.
    if (raw.length <= 12) return raw.toUpperCase();
    return fallback;
  }
}

/// A flat corner tag: flush to its corner (no margin), sharp corners.
/// The only inner space is the minimum needed for the text to breathe.
class CornerLabel extends StatelessWidget {
  final String text;
  final Color color;
  final Color onColor;
  final double fontSize;

  const CornerLabel({
    super.key,
    required this.text,
    required this.color,
    this.onColor = Colors.white,
    this.fontSize = 9,
  });

  @override
  Widget build(BuildContext context) {
    // Chamfered tag (cut slanting ends) instead of a plain rectangle.
    return ClipPath(
      clipper: const ChamferClipper(tr: 6, bl: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        color: color,
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'Rajdhani',
            color: onColor,
            fontSize: fontSize + 1,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

/// Type tag for covers: Película red, TV cyan, Especial orange, OVA pink,
/// ONA purple. Flush with the bottom-left corner.
class TypeCornerLabel extends StatelessWidget {
  final String? type;
  final double fontSize;

  const TypeCornerLabel({super.key, this.type, this.fontSize = 9});

  @override
  Widget build(BuildContext context) {
    if (type == null || type!.trim().isEmpty) return const SizedBox.shrink();
    final info = SaoColors.typeInfo(type);
    return CornerLabel(
      text: info.label,
      color: info.color,
      onColor: info.onColor,
      fontSize: fontSize,
    );
  }
}

/// Status tag for covers: Emisión lime, Finalizado light grey.
/// Flush with the bottom-right corner.
class StatusCornerLabel extends StatelessWidget {
  final String? status;
  final double fontSize;

  const StatusCornerLabel({super.key, this.status, this.fontSize = 9});

  @override
  Widget build(BuildContext context) {
    final info = SaoColors.statusInfo(status);
    if (info.label == null) return const SizedBox.shrink();
    return CornerLabel(
      text: info.label!,
      color: info.color,
      onColor: info.onColor,
      fontSize: fontSize,
    );
  }
}

/// "VISTO" tag for episode thumbnails: lime green, flush top-right.
class WatchedCornerLabel extends StatelessWidget {
  final double fontSize;

  const WatchedCornerLabel({super.key, this.fontSize = 9});

  @override
  Widget build(BuildContext context) {
    return CornerLabel(
      text: 'VISTO',
      color: SaoColors.lime,
      onColor: const Color(0xFF1E3300),
      fontSize: fontSize,
    );
  }
}
