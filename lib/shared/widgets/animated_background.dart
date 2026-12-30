import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme_controller.dart';

/// Decorated background painted BEHIND the Navigator on every route.
///
/// Deep-navy gradient with two very soft radial glows, a faint SAO grid
/// and sparse sparkle dots. [BgPattern] picks the style:
/// - [BgPattern.waves] → "Neón suave" (glows + diagonal speed lines)
/// - [BgPattern.rain] → "Cuadrícula SAO" (grid + glows)
/// - [BgPattern.sakura] → falling petals with wind (animated)
/// - [BgPattern.stars] → twinkling starfield (animated)
/// - [BgPattern.bubbles] → hollow bubbles (static)
/// Animation only runs for sakura/stars and only while the
/// background-animations setting is on; everything else is painted
/// once (no per-frame cost while scrolling).
class SamaBackground extends StatefulWidget {
  const SamaBackground({super.key});

  @override
  State<SamaBackground> createState() => _SamaBackgroundState();
}

class _SamaBackgroundState extends State<SamaBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    );
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ThemeController.instance;
    final scheme = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    // Only sakura and stars move; every other pattern stays static
    // even when animations are enabled.
    final animate =
        c.bgAnimations &&
        (c.bgPattern == BgPattern.sakura || c.bgPattern == BgPattern.stars);
    if (animate && !_anim.isAnimating) {
      _anim.repeat();
    } else if (!animate && _anim.isAnimating) {
      _anim
        ..stop()
        ..value = 0;
    }
    Widget paint(double t) => CustomPaint(
      painter: _SamaBackgroundPainter(
        pattern: c.bgPattern,
        colorA: c.bgColorA,
        colorB: c.bgColorB,
        base: isLight ? scheme.surface : const Color(0xFF070B1A),
        isLight: isLight,
        t: t,
      ),
      size: Size.infinite,
    );
    if (!animate) return paint(0);
    return AnimatedBuilder(
      animation: _anim,
      builder: (_, _) => paint(_anim.value),
    );
  }
}

/// Backwards-compatible name: every existing import keeps working.
/// (Sakura/stars animate when the background-animations setting is on.)
typedef AnimatedBackground = SamaBackground;

class _SamaBackgroundPainter extends CustomPainter {
  final BgPattern pattern;
  final Color colorA;
  final Color colorB;
  final Color base;
  final bool isLight;

  /// Animation phase 0..1 (sakura/stars only; 0 = static snapshot).
  final double t;

  _SamaBackgroundPainter({
    required this.pattern,
    required this.colorA,
    required this.colorB,
    required this.base,
    required this.isLight,
    this.t = 0,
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
        _paintSakura(canvas, size, t);
        break;
      case BgPattern.stars:
        _paintStars(canvas, size, t);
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

  /// Sakura petals falling gently with wind sway, in varied pink
  /// shades. [t] is the 0..1 animation phase (0 = static snapshot).
  void _paintSakura(Canvas canvas, Size size, double t) {
    final rng = math.Random(777);
    final petal = Paint()..style = PaintingStyle.fill;
    const shades = [
      Color(0xFFFFB7C5),
      Color(0xFFFF8FAB),
      Color(0xFFFFC9D6),
      Color(0xFFF783AC),
    ];
    final cycle = size.height + 40;
    for (var i = 0; i < 46; i++) {
      final baseX = rng.nextDouble() * size.width;
      final baseY = rng.nextDouble() * size.height;
      final r = 3.0 + rng.nextDouble() * 5.0;
      final fallLoops = 0.8 + rng.nextDouble() * 0.7;
      final swayAmp = 8.0 + rng.nextDouble() * 18.0;
      final swayFreq = 1.0 + rng.nextDouble() * 2.0;
      final phase = rng.nextDouble() * 6.283;
      final spin = rng.nextDouble() * 6.283;
      final wind = 0.02 + rng.nextDouble() * 0.05;
      petal.color = shades[i % shades.length].withValues(
        alpha: isLight ? 0.35 : 0.55,
      );
      final y = ((baseY + t * fallLoops * cycle) % cycle) - 20;
      var x =
          baseX +
          math.sin(t * 6.283 * swayFreq + phase) * swayAmp +
          t * wind * cycle * 0.35;
      x = x % (size.width + 40) - 20;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(spin + t * 6.283 * (0.4 + swayFreq * 0.3));
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: r * 1.7, height: r),
        petal,
      );
      canvas.restore();
    }
  }

  /// Dense starfield whose stars twinkle in and out of brightness.
  /// [t] is the 0..1 animation phase (0 = static snapshot).
  void _paintStars(Canvas canvas, Size size, double t) {
    final rng = math.Random(2024);
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 150; i++) {
      final x = rng.nextDouble() * size.width;
      final y = rng.nextDouble() * size.height;
      final r = 0.7 + rng.nextDouble() * 1.9;
      final bright = rng.nextDouble() < 0.12;
      final twSpeed = 0.5 + rng.nextDouble() * 1.8;
      final twPhase = rng.nextDouble() * 6.283;
      final tw = (0.55 + 0.45 * math.sin(t * 6.283 * twSpeed + twPhase)).clamp(
        0.12,
        1.0,
      );
      final baseAlpha = bright
          ? (isLight ? 0.5 : 0.85)
          : (isLight ? 0.22 : 0.45);
      paint.color = (bright ? colorA : Colors.white).withValues(
        alpha: baseAlpha * tw,
      );
      final rr = bright ? r * 1.5 : r;
      canvas.drawCircle(Offset(x, y), rr, paint);
      if (bright) {
        // Sparkle cross that breathes with the twinkle.
        final len = rr * (2.2 + 1.6 * tw);
        final cross = Paint()
          ..color = paint.color.withValues(alpha: baseAlpha * tw * 0.55)
          ..strokeWidth = 1;
        canvas.drawLine(Offset(x - len, y), Offset(x + len, y), cross);
        canvas.drawLine(Offset(x, y - len), Offset(x, y + len), cross);
      }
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
      old.isLight != isLight ||
      old.t != t;
}
