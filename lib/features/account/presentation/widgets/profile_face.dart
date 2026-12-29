import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:aniku/shared/widgets/kaori_image.dart';

/// Netflix-style colored square faces, drawn from scratch: 8 presets
/// (background color + expression). Order matters (existing
/// profiles reference presets by index): the four favorites come
/// first — blue, magenta, orange, red — the rest were replaced.
const List<(Color, int)> profileFacePresets = [
  (Color(0xFF0277BD), 0), // blue · classic smile
  (Color(0xFFD81B60), 2), // magenta · happy closed eyes
  (Color(0xFFF4511E), 6), // orange · grin teeth
  (Color(0xFFC62828), 3), // red · wow single eye
  (Color(0xFF4FC3F7), 0), // sky blue · classic smile (gray removed)
  (Color(0xFFFF8F00), 4), // amber · sleepy
  (Color(0xFF7CB342), 5), // green · wink smile
  (Color(0xFF5E35B1), 7), // purple · calm smile
];

/// Avatar for a local profile: the linked Google photo when chosen,
/// otherwise its colored face tile. Faces come alive: a greeting
/// wobble + blink on appear (the picker mounting them), then a
/// gentle idle bob/blink loop — each expression keeps its character.
class ProfileFaceAvatar extends StatefulWidget {
  final int faceIndex;
  final String? photoUrl;
  final double size;

  /// Disable the idle animation (e.g. tiny settings avatars).
  final bool animate;

  const ProfileFaceAvatar({
    super.key,
    required this.faceIndex,
    this.photoUrl,
    required this.size,
    this.animate = true,
  });

  @override
  State<ProfileFaceAvatar> createState() => _ProfileFaceAvatarState();
}

class _ProfileFaceAvatarState extends State<ProfileFaceAvatar>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void initState() {
    super.initState();
    if (widget.animate &&
        (widget.photoUrl == null || widget.photoUrl!.isEmpty)) {
      _controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 3200),
      )..repeat();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final photoUrl = widget.photoUrl;
    if (photoUrl != null && photoUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.size * 0.08),
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: KaoriImage(
            url: photoUrl,
            width: widget.size,
            height: widget.size,
          ),
        ),
      );
    }
    final (color, variant) =
        profileFacePresets[widget.faceIndex.abs() % profileFacePresets.length];
    final face = SizedBox(
      width: widget.size,
      height: widget.size,
      child: CustomPaint(painter: _FacePainter(color, variant)),
    );
    final ctrl = _controller;
    if (ctrl == null) return face;
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, child) {
        final t = ctrl.value;
        // Faces never translate/rotate (user request): they only
        // blink and gesture in place. Sleepy faces blink slower/
        // longer, the rest a quick natural blink.
        final blinkWidth = variant == 4 ? 0.2 : 0.08;
        final blinkStart = variant == 4 ? 0.45 : 0.42;
        final blinkPhase = (t - blinkStart) / blinkWidth;
        final blink = (blinkPhase >= 0 && blinkPhase <= 1)
            ? math.sin(blinkPhase * math.pi)
            : 0.0;
        return SizedBox(
          width: widget.size,
          height: widget.size,
          child: CustomPaint(
            painter: _FacePainter(color, variant, blink: blink, animT: t),
          ),
        );
      },
    );
  }
}

class _FacePainter extends CustomPainter {
  final Color bg;
  final int variant;

  /// 0 = eyes open, 1 = fully blinked shut.
  final double blink;

  /// Animation cycle 0..1 (per-expression gestures, in place only).
  final double animT;

  const _FacePainter(this.bg, this.variant, {this.blink = 0, this.animT = 0});

  void _smile(Canvas canvas, Size s, double w, {double stretch = 1}) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.06
      ..strokeCap = StrokeCap.round;
    final half = 0.16 * w * stretch;
    final path = Path()
      ..moveTo(s.width * 0.5 - half, s.height * 0.56)
      ..quadraticBezierTo(
        s.width * 0.5,
        s.height * 0.75,
        s.width * 0.5 + half,
        s.height * 0.56,
      );
    canvas.drawPath(path, paint);
  }

  void _eyes(Canvas canvas, Size s, double r, {double glance = 0}) {
    final paint = Paint()..color = Colors.white;
    final squash = (1 - blink * 0.88).clamp(0.12, 1.0);
    for (final cx in [0.32, 0.68]) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(s.width * cx + glance * r, s.height * 0.38),
          width: r * 2,
          height: r * 2 * squash,
        ),
        paint,
      );
    }
  }

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width;
    final bgPaint = Paint()..color = bg;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(w * 0.08)),
      bgPaint,
    );
    final white = Paint()..color = Colors.white;

    switch (variant) {
      case 2: // happy: closed-eye arcs + open smile
        final stroke = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = w * 0.06
          ..strokeCap = StrokeCap.round;
        final bounce = math.sin(animT * math.pi * 2) * s.height * 0.012;
        for (final cx in [0.32, 0.68]) {
          canvas.drawArc(
            Rect.fromCenter(
              center: Offset(s.width * cx, s.height * 0.44 - bounce),
              width: w * 0.18,
              height: w * 0.18,
            ),
            math.pi,
            math.pi,
            false,
            stroke,
          );
        }
        final mouthPath = Path()
          ..moveTo(w * 0.36, s.height * 0.57)
          ..quadraticBezierTo(
            w * 0.5,
            s.height * (0.79 - bounce / s.height),
            w * 0.64,
            s.height * 0.57,
          )
          ..close();
        canvas.drawPath(mouthPath, white);
      case 3: // wow: one big eye, pupil wanders inside it
        canvas.drawCircle(Offset(w * 0.5, s.height * 0.4), w * 0.15, white);
        final pupil = Paint()..color = bg;
        final orbitX = math.cos(animT * math.pi * 2) * w * 0.05;
        final orbitY = math.sin(animT * math.pi * 2) * s.height * 0.035;
        canvas.drawCircle(
          Offset(w * 0.5 + orbitX, s.height * 0.4 + orbitY),
          w * 0.06,
          pupil,
        );
        _smile(canvas, s, w);
      case 4: // sleepy: heavy half-lids (slow blink from widget) + o mouth
        final paint = Paint()..color = Colors.white;
        final squash = (1 - blink * 0.88).clamp(0.12, 1.0) * 0.45;
        for (final cx in [0.32, 0.68]) {
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset(s.width * cx, s.height * 0.40),
              width: w * 0.11,
              height: w * 0.11 * squash,
            ),
            paint,
          );
        }
        canvas.drawCircle(Offset(w * 0.5, s.height * 0.66), w * 0.045, white);
      case 5: // wink: left eye closes for part of each cycle
        final stroke = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = w * 0.06
          ..strokeCap = StrokeCap.round;
        if (animT < 0.2) {
          canvas.drawLine(
            Offset(w * 0.25, s.height * 0.4),
            Offset(w * 0.39, s.height * 0.4),
            stroke,
          );
        } else {
          canvas.drawCircle(
            Offset(w * 0.32, s.height * 0.38),
            w * 0.058,
            white,
          );
        }
        final squash = (1 - blink * 0.88).clamp(0.12, 1.0);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(w * 0.68, s.height * 0.38),
            width: w * 0.12,
            height: w * 0.12 * squash,
          ),
          white,
        );
        _smile(canvas, s, w);
      case 6: // grin: teeth smile, gentle pulse
        _eyes(canvas, s, w * 0.058);
        final grinH =
            s.height * 0.15 * (1 + 0.08 * math.sin(animT * math.pi * 2));
        final grin = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.35, s.height * 0.63 - grinH / 2, w * 0.3, grinH),
          Radius.circular(w * 0.07),
        );
        canvas.drawRRect(grin, white);
        final gap = Paint()
          ..color = bg
          ..strokeWidth = w * 0.028;
        for (final gx in [0.45, 0.55]) {
          canvas.drawLine(
            Offset(w * gx, s.height * 0.63 - grinH / 2 + grinH * 0.15),
            Offset(w * gx, s.height * 0.63 + grinH / 2 - grinH * 0.15),
            gap,
          );
        }
      default: // 0 (blue, richest) & 7 (calm): classic smile
        final isBlue = variant == 0;
        // Blue glances side to side (whole eyes shift a touch); the
        // calm face only breathes its smile width very slightly.
        final glance = isBlue ? math.sin(animT * math.pi * 2) * 0.35 : 0.0;
        _eyes(canvas, s, w * 0.062, glance: glance);
        _smile(
          canvas,
          s,
          w,
          stretch: isBlue
              ? 1 + 0.12 * math.sin(animT * math.pi * 4)
              : 1 + 0.04 * math.sin(animT * math.pi * 2),
        );
    }
  }

  @override
  bool shouldRepaint(covariant _FacePainter old) =>
      old.bg != bg ||
      old.variant != variant ||
      old.blink != blink ||
      old.animT != animT;
}
