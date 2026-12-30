import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme_controller.dart';

/// Static decorated background painted BEHIND the Navigator on every route.
///
/// The old animated waves/rain ticker repainted the whole screen at 60fps
/// for the entire session — a constant battery/GPU cost that also janked
/// scrolling. This replacement is painted ONCE (no AnimationController):
/// a deep-navy gradient with two very soft radial glows, a faint SAO grid
/// and sparse sparkle dots. [BgPattern] now picks the static style:
/// - [BgPattern.waves] → "Neón suave" (glows + diagonal speed lines)
/// - [BgPattern.rain] → "Cuadrícula SAO" (grid + glows)
class SamaBackground extends StatelessWidget {
  const SamaBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final c = ThemeController.instance;
    final scheme = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    return CustomPaint(
      painter: _SamaBackgroundPainter(
        pattern: c.bgPattern,
        colorA: c.bgColorA,
        colorB: c.bgColorB,
        base: isLight ? scheme.surface : const Color(0xFF070B1A),
        isLight: isLight,
      ),
      size: Size.infinite,
    );
  }
}

/// Backwards-compatible name: every existing import keeps working, but the
/// widget is no longer animated.
typedef AnimatedBackground = SamaBackground;

class _SamaBackgroundPainter extends CustomPainter {
  final BgPattern pattern;
  final Color colorA;
  final Color colorB;
  final Color base;
  final bool isLight;

  _SamaBackgroundPainter({
    required this.pattern,
    required this.colorA,
    required this.colorB,
    required this.base,
    required this.isLight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;

    // Base vertical gradient.
    final topColor = isLight ? base : Color.lerp(base, colorA, 0.16) ?? base;
    final bottomColor = isLight
        ? base
        : Color.lerp(base, const Color(0xFF12081F), 0.55) ?? base;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topColor, base, bottomColor],
          stops: const [0, 0.45, 1],
        ).createShader(rect),
    );

    // Two soft, stationary glows (very low alpha so text stays readable).
    _glow(
      canvas,
      size,
      Offset(size.width * 0.18, size.height * 0.10),
      size.longestSide * 0.55,
      colorA,
      isLight ? 0.10 : 0.20,
    );
    _glow(
      canvas,
      size,
      Offset(size.width * 0.88, size.height * 0.92),
      size.longestSide * 0.50,
      colorB,
      isLight ? 0.08 : 0.16,
    );

    switch (pattern) {
      case BgPattern.rain:
        _paintGrid(canvas, size);
        break;
      case BgPattern.sakura:
        _paintSakura(canvas, size);
        break;
      case BgPattern.stars:
        _paintStars(canvas, size);
        break;
      case BgPattern.bubbles:
        _paintBubbles(canvas, size);
        break;
      case BgPattern.waves:
        _paintDiagonals(canvas, size);
        break;
    }
    _paintSparkles(canvas, size);
  }

  void _glow(
    Canvas canvas,
    Size size,
    Offset center,
    double radius,
    Color color,
    double alpha,
  ) {
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: alpha),
          color.withValues(alpha: alpha * 0.35),
          Colors.transparent,
        ],
        stops: const [0, 0.5, 1],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawRect(Offset.zero & size, paint);
  }

  /// Faint perspective-flavoured grid, like a game UI hologram.
  void _paintGrid(Canvas canvas, Size size) {
    final step = 56.0;
    final paint = Paint()
      ..color = colorA.withValues(alpha: isLight ? 0.05 : 0.07)
      ..strokeWidth = 1;
    for (double x = step; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = step; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  /// Sparse diagonal "speed lines" in the lower corners.
  void _paintDiagonals(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = colorA.withValues(alpha: isLight ? 0.05 : 0.08)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.square;
    final rng = math.Random(42);
    for (var i = 0; i < 14; i++) {
      final x = rng.nextDouble() * size.width;
      final y = size.height * (0.55 + rng.nextDouble() * 0.45);
      final len = 40 + rng.nextDouble() * 110;
      canvas.drawLine(
        Offset(x, y),
        Offset(x + len * 0.55, y + len * 0.3),
        paint,
      );
    }
  }

  /// Soft drifting sakura petals (static layout, painted once).
  void _paintSakura(Canvas canvas, Size size) {
    final rng = math.Random(777);
    final petal = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 46; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height;
      final r = 3.0 + rng.nextDouble() * 5.0;
      final c = (i % 3 == 0 ? colorB : colorA).withValues(
        alpha: isLight ? 0.22 : 0.30,
      );
      petal.color = c;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(rng.nextDouble() * 3.14);
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: r * 1.7, height: r),
        petal,
      );
      canvas.restore();
    }
  }

  /// Dense starfield with a few brighter stars.
  void _paintStars(Canvas canvas, Size size) {
    final rng = math.Random(2024);
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 150; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height;
      final r = 0.7 + rng.nextDouble() * 1.9;
      final bright = rng.nextDouble() < 0.12;
      paint.color = (bright ? colorA : Colors.white).withValues(
        alpha: bright ? (isLight ? 0.5 : 0.85) : (isLight ? 0.22 : 0.45),
      );
      canvas.drawCircle(Offset(x, y), bright ? r * 1.5 : r, paint);
    }
  }

  /// Hollow floating bubbles with a soft highlight.
  void _paintBubbles(Canvas canvas, Size size) {
    final rng = math.Random(99);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = colorB.withValues(alpha: isLight ? 0.18 : 0.28);
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = colorA.withValues(alpha: isLight ? 0.05 : 0.09);
    final hi = Paint()
      ..style = PaintingStyle.fill
      ..color = Colors.white.withValues(alpha: isLight ? 0.35 : 0.5);
    for (var i = 0; i < 26; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height;
      final r = 8.0 + rng.nextDouble() * 26.0;
      canvas.drawCircle(Offset(x, y), r, fill);
      canvas.drawCircle(Offset(x, y), r, stroke);
      canvas.drawCircle(Offset(x - r * 0.35, y - r * 0.35), r * 0.16, hi);
    }
  }

  /// Deterministic tiny sparkles/diamonds (same layout on every repaint,
  /// painted once because the widget is static).
  void _paintSparkles(Canvas canvas, Size size) {
    final rng = math.Random(1337);
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..color = Colors.white.withValues(alpha: isLight ? 0.25 : 0.35);
    for (var i = 0; i < 26; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height;
      final r = 1 + rng.nextDouble() * 1.8;
      final path = Path()
        ..moveTo(x, y - r * 1.8)
        ..lineTo(x + r * 0.7, y)
        ..lineTo(x, y + r * 1.8)
        ..lineTo(x - r * 0.7, y)
        ..close();
      paint.color = (rng.nextBool() ? colorA : Colors.white).withValues(
        alpha: isLight ? 0.18 : 0.30,
      );
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SamaBackgroundPainter old) =>
      old.pattern != pattern ||
      old.colorA != colorA ||
      old.colorB != colorB ||
      old.base != base ||
      old.isLight != isLight;
}
