import 'package:flutter/material.dart';

/// Chamfered-corner geometry (the cinematic game-menu look: panels with
/// diagonally cut corners instead of rounded or plain square corners).
///
/// Two corners are cut — top-right and bottom-left — which reads as a
/// directional, "hologram UI" panel without becoming a full parallelogram.

/// Builds the chamfered path for [rect] with top-right cut [tr] and
/// bottom-left cut [bl] (in logical pixels, clamped to the rect size).
Path chamferPath(Rect rect, {double tr = 14, double bl = 10}) {
  final maxCutW = rect.width / 2;
  final maxCutH = rect.height / 2;
  final limit = maxCutW < maxCutH ? maxCutW : maxCutH;
  final cutTr = tr.clamp(0.0, limit);
  final cutBl = bl.clamp(0.0, limit);
  final path = Path()
    ..moveTo(rect.left, rect.top)
    ..lineTo(rect.right - cutTr, rect.top)
    ..lineTo(rect.right, rect.top + cutTr)
    ..lineTo(rect.right, rect.bottom)
    ..lineTo(rect.left + cutBl, rect.bottom)
    ..lineTo(rect.left, rect.bottom - cutBl)
    ..close();
  return path;
}

/// [CustomClipper] applying [chamferPath] to a widget.
class ChamferClipper extends CustomClipper<Path> {
  final double tr;
  final double bl;

  const ChamferClipper({this.tr = 14, this.bl = 10});

  @override
  Path getClip(Size size) => chamferPath(Offset.zero & size, tr: tr, bl: bl);

  @override
  bool shouldReclip(covariant ChamferClipper old) =>
      old.tr != tr || old.bl != bl;
}

/// An [OutlinedBorder] with chamfered top-right/bottom-left corners, for
/// buttons, dialogs, cards and InkWell splashes.
class ChamferBorder extends OutlinedBorder {
  final double tr;
  final double bl;

  const ChamferBorder({
    this.tr = 12,
    this.bl = 8,
    super.side = BorderSide.none,
  });

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      chamferPath(rect, tr: tr, bl: bl);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      chamferPath(rect, tr: tr, bl: bl);

  @override
  bool get preferPaintInterior => true;

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) {
    canvas.drawPath(getOuterPath(rect), paint);
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none) return;
    final borderPaint = Paint()
      ..color = side.color
      ..style = PaintingStyle.stroke
      ..strokeWidth = side.width;
    canvas.drawPath(getOuterPath(rect.deflate(side.width / 2)), borderPaint);
  }

  @override
  OutlinedBorder copyWith({BorderSide? side}) =>
      ChamferBorder(tr: tr, bl: bl, side: side ?? this.side);

  @override
  ShapeBorder scale(double t) =>
      ChamferBorder(tr: tr * t, bl: bl * t, side: side.scale(t));

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) =>
      b is ChamferBorder ? this : super.lerpTo(b, t);

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) =>
      a is ChamferBorder ? this : super.lerpFrom(a, t);
}

/// Paints a chamfered focus/border ring around a panel.
class ChamferRingPainter extends CustomPainter {
  final double tr;
  final double bl;
  final Color color;
  final double width;

  const ChamferRingPainter({
    required this.tr,
    required this.bl,
    required this.color,
    required this.width,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (color == Colors.transparent || size.isEmpty) return;
    final rect = Offset.zero & size;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    canvas.drawPath(
      chamferPath(rect.deflate(width / 2), tr: tr, bl: bl),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant ChamferRingPainter old) =>
      old.color != color || old.tr != tr || old.bl != bl;
}
