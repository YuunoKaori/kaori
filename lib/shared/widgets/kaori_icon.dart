import 'dart:math' as math;

import 'package:flutter/material.dart';

/// App-owned icon set, drawn from scratch with [CustomPainter] — clean,
/// minimal stroke glyphs (house, clock, gear, magnifier) with no enclosing
/// frames. No Material symbols are reused in the main navigation.
enum KaoriIconKind {
  home,
  catalog,
  schedule,
  settings,
  search,
  back,
  play,
  heart,
  star,
  check,
  checkCircle,
  grid,
  compactGrid,
  list,
  sortDown,
  sortUp,
  close,
  refresh,
  chevronRight,
  chevronLeft,
  download,
  clock,
  calendar,
  layers,
  image,
  error,
  google,
  eye,
  plus,
  info,
  bookmark,
  historyClock,
  people,
  chart,
  server,
  globe,
  expand,
  sparkle,
  bell,
  screenPlay,
  palette,
  brightness,
  user,
  trash,
  login,
  minus,
  square,
  upload,
  radio,
}

/// Draws one [KaoriIconKind] glyph at [size]. Color comes from [color] or
/// from the ambient [IconTheme] (so NavigationBar/Rail tint it correctly).
class KaoriIcon extends StatelessWidget {
  final KaoriIconKind kind;
  final double size;
  final Color? color;

  const KaoriIcon(this.kind, {super.key, this.size = 24, this.color});

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? IconTheme.of(context).color ?? Colors.white;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _KaoriIconPainter(kind, resolved)),
    );
  }
}

class _KaoriIconPainter extends CustomPainter {
  final KaoriIconKind kind;
  final Color color;

  _KaoriIconPainter(this.kind, this.color);

  Paint _stroke(Paint paint, double w) => paint
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.square
    ..strokeJoin = StrokeJoin.miter
    ..color = color;

  Paint _fill(Paint paint) => paint
    ..style = PaintingStyle.fill
    ..color = color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width * 0.085; // stroke weight scales with the glyph
    final stroke = _stroke(Paint(), w);
    final fill = _fill(Paint());
    final cx = size.width / 2, cy = size.height / 2;
    final u = size.width / 24; // 24-unit grid helpers

    switch (kind) {
      case KaoriIconKind.home:
        // Clean house outline: roof + walls + door, no enclosing frame.
        canvas.drawPath(
          Path()
            ..moveTo(cx - 7.6 * u, cy - 0.8 * u)
            ..lineTo(cx, cy - 7.6 * u)
            ..lineTo(cx + 7.6 * u, cy - 0.8 * u),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 5.2 * u, cy + 1.4 * u)
            ..lineTo(cx - 5.2 * u, cy + 6.8 * u)
            ..lineTo(cx + 5.2 * u, cy + 6.8 * u)
            ..lineTo(cx + 5.2 * u, cy + 1.4 * u),
          stroke,
        );
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy + 4.8 * u),
            width: 2.8 * u,
            height: 4 * u,
          ),
          stroke,
        );
      case KaoriIconKind.catalog:
        // Four solid tiles (the catalog grid), no frame.
        for (final (dx, dy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)]) {
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset(cx + dx * 3.3 * u, cy + dy * 3.3 * u),
              width: 4.4 * u,
              height: 4.4 * u,
            ),
            fill,
          );
        }
      case KaoriIconKind.schedule:
      case KaoriIconKind.clock:
        canvas.drawCircle(Offset(cx, cy), 7.6 * u, stroke);
        final hands = Path()
          ..moveTo(cx, cy)
          ..lineTo(cx, cy - 4.6 * u)
          ..moveTo(cx, cy)
          ..lineTo(cx + 3.8 * u, cy + 2 * u);
        canvas.drawPath(hands, stroke);
      case KaoriIconKind.settings:
        // Gear: ring + radial teeth + hub, no enclosing frame.
        final teeth = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w * 1.7
          ..strokeCap = StrokeCap.square
          ..color = color;
        for (var i = 0; i < 8; i++) {
          final a = i * math.pi / 4 + math.pi / 8;
          canvas.drawLine(
            Offset(cx + 5.4 * u * math.cos(a), cy + 5.4 * u * math.sin(a)),
            Offset(cx + 8.2 * u * math.cos(a), cy + 8.2 * u * math.sin(a)),
            teeth,
          );
        }
        canvas.drawCircle(Offset(cx, cy), 4.9 * u, stroke);
        canvas.drawCircle(Offset(cx, cy), 1.8 * u, fill);
      case KaoriIconKind.search:
        canvas.drawCircle(Offset(cx - 1.8 * u, cy - 1.8 * u), 5.2 * u, stroke);
        canvas.drawLine(
          Offset(cx + 1.9 * u, cy + 1.9 * u),
          Offset(cx + 6.9 * u, cy + 6.9 * u),
          stroke,
        );
      case KaoriIconKind.back:
        canvas.drawLine(
          Offset(cx + 6.8 * u, cy),
          Offset(cx - 6.8 * u, cy),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 2.4 * u, cy - 4 * u)
            ..lineTo(cx - 6.8 * u, cy)
            ..lineTo(cx - 2.4 * u, cy + 4 * u),
          stroke,
        );
      case KaoriIconKind.play:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 3.2 * u, cy - 4.8 * u)
            ..lineTo(cx + 4.8 * u, cy)
            ..lineTo(cx - 3.2 * u, cy + 4.8 * u)
            ..close(),
          fill,
        );
      case KaoriIconKind.heart:
        canvas.drawPath(_heartPath(size), fill);
      case KaoriIconKind.star:
        canvas.drawPath(_starPath(size), fill);
      case KaoriIconKind.check:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 5 * u, cy + 0.4 * u)
            ..lineTo(cx - 1.6 * u, cy + 3.8 * u)
            ..lineTo(cx + 5.2 * u, cy - 4 * u),
          stroke,
        );
      case KaoriIconKind.checkCircle:
        canvas.drawCircle(Offset(cx, cy), 7.6 * u, stroke);
        canvas.drawPath(
          Path()
            ..moveTo(cx - 3.6 * u, cy + 0.2 * u)
            ..lineTo(cx - 1.2 * u, cy + 2.8 * u)
            ..lineTo(cx + 3.8 * u, cy - 3 * u),
          stroke,
        );
      case KaoriIconKind.grid:
        for (final (dx, dy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)]) {
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset(cx + dx * 3.4 * u, cy + dy * 3.4 * u),
              width: 4.6 * u,
              height: 4.6 * u,
            ),
            stroke,
          );
        }
      case KaoriIconKind.compactGrid:
        for (var ix = -1; ix <= 1; ix++) {
          for (var iy = -1; iy <= 1; iy++) {
            canvas.drawRect(
              Rect.fromCenter(
                center: Offset(cx + ix * 4.6 * u, cy + iy * 4.6 * u),
                width: 3.2 * u,
                height: 3.2 * u,
              ),
              fill,
            );
          }
        }
      case KaoriIconKind.list:
        for (var i = -1; i <= 1; i++) {
          canvas.drawLine(
            Offset(cx - 6.4 * u, cy + i * 4.4 * u),
            Offset(cx + 6.4 * u, cy + i * 4.4 * u),
            stroke,
          );
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset(cx - 8.2 * u, cy + i * 4.4 * u),
              width: 2 * u,
              height: 2 * u,
            ),
            fill,
          );
        }
      case KaoriIconKind.sortDown:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 5 * u, cy - 3 * u)
            ..lineTo(cx, cy + 4 * u)
            ..lineTo(cx + 5 * u, cy - 3 * u),
          stroke,
        );
      case KaoriIconKind.sortUp:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 5 * u, cy + 3 * u)
            ..lineTo(cx, cy - 4 * u)
            ..lineTo(cx + 5 * u, cy + 3 * u),
          stroke,
        );
      case KaoriIconKind.close:
        canvas.drawLine(
          Offset(cx - 4.6 * u, cy - 4.6 * u),
          Offset(cx + 4.6 * u, cy + 4.6 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx + 4.6 * u, cy - 4.6 * u),
          Offset(cx - 4.6 * u, cy + 4.6 * u),
          stroke,
        );
      case KaoriIconKind.refresh:
        final rect = Rect.fromCircle(center: Offset(cx, cy), radius: 6.4 * u);
        canvas.drawArc(rect, -0.4, math.pi * 1.45, false, stroke);
        canvas.drawPath(
          Path()
            ..moveTo(cx + 5.6 * u, cy - 7.6 * u)
            ..lineTo(cx + 6.8 * u, cy - 3.2 * u)
            ..lineTo(cx + 2.6 * u, cy - 4.4 * u)
            ..close(),
          fill,
        );
      case KaoriIconKind.chevronRight:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 2.4 * u, cy - 4.4 * u)
            ..lineTo(cx + 2.6 * u, cy)
            ..lineTo(cx - 2.4 * u, cy + 4.4 * u),
          stroke,
        );
      case KaoriIconKind.chevronLeft:
        canvas.drawPath(
          Path()
            ..moveTo(cx + 2.4 * u, cy - 4.4 * u)
            ..lineTo(cx - 2.6 * u, cy)
            ..lineTo(cx + 2.4 * u, cy + 4.4 * u),
          stroke,
        );
      case KaoriIconKind.download:
        canvas.drawPath(
          Path()
            ..moveTo(cx, cy - 6 * u)
            ..lineTo(cx, cy + 3 * u),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 3.4 * u, cy + 0.6 * u)
            ..lineTo(cx, cy + 4.4 * u)
            ..lineTo(cx + 3.4 * u, cy + 0.6 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 5.4 * u, cy + 6.6 * u),
          Offset(cx + 5.4 * u, cy + 6.6 * u),
          stroke,
        );
      case KaoriIconKind.calendar:
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy + 0.6 * u),
            width: 14.4 * u,
            height: 12.4 * u,
          ),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 7.2 * u, cy - 2.4 * u),
          Offset(cx + 7.2 * u, cy - 2.4 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 3.6 * u, cy - 7.4 * u),
          Offset(cx - 3.6 * u, cy - 4.6 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx + 3.6 * u, cy - 7.4 * u),
          Offset(cx + 3.6 * u, cy - 4.6 * u),
          stroke,
        );
        for (final dx in [-2.6, 0.0, 2.6]) {
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset(cx + dx * u, cy + 1.4 * u),
              width: 1.5 * u,
              height: 1.5 * u,
            ),
            fill,
          );
        }
      case KaoriIconKind.layers:
        canvas.drawPath(
          Path()
            ..moveTo(cx, cy - 7 * u)
            ..lineTo(cx + 7.4 * u, cy - 3 * u)
            ..lineTo(cx, cy + 1 * u)
            ..lineTo(cx - 7.4 * u, cy - 3 * u)
            ..close(),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 7.4 * u, cy + 0.6 * u)
            ..lineTo(cx, cy + 4.4 * u)
            ..lineTo(cx + 7.4 * u, cy + 0.6 * u),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 7.4 * u, cy + 3.8 * u)
            ..lineTo(cx, cy + 7.4 * u)
            ..lineTo(cx + 7.4 * u, cy + 3.8 * u),
          stroke,
        );
      case KaoriIconKind.image:
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy),
            width: 15 * u,
            height: 11.4 * u,
          ),
          stroke,
        );
        canvas.drawCircle(Offset(cx - 3.6 * u, cy - 2.6 * u), 1.5 * u, fill);
        canvas.drawPath(
          Path()
            ..moveTo(cx - 7 * u, cy + 5.4 * u)
            ..lineTo(cx - 2.6 * u, cy + 0.8 * u)
            ..lineTo(cx + 1.2 * u, cy + 3.6 * u)
            ..lineTo(cx + 3.6 * u, cy + 1.8 * u)
            ..lineTo(cx + 7 * u, cy + 5.4 * u),
          stroke,
        );
      case KaoriIconKind.error:
        canvas.drawCircle(Offset(cx, cy), 7.6 * u, stroke);
        canvas.drawLine(
          Offset(cx, cy - 3.6 * u),
          Offset(cx, cy + 1.2 * u),
          stroke,
        );
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy + 3.6 * u),
            width: 1.7 * u,
            height: 1.7 * u,
          ),
          fill,
        );
      case KaoriIconKind.eye:
        final eye = Path()
          ..moveTo(cx - 8 * u, cy)
          ..quadraticBezierTo(cx, cy - 6.4 * u, cx + 8 * u, cy)
          ..quadraticBezierTo(cx, cy + 6.4 * u, cx - 8 * u, cy);
        canvas.drawPath(eye, stroke);
        canvas.drawCircle(Offset(cx, cy), 2.5 * u, fill);
      case KaoriIconKind.plus:
        canvas.drawLine(Offset(cx - 5 * u, cy), Offset(cx + 5 * u, cy), stroke);
        canvas.drawLine(Offset(cx, cy - 5 * u), Offset(cx, cy + 5 * u), stroke);
      case KaoriIconKind.info:
        canvas.drawCircle(Offset(cx, cy), 7.6 * u, stroke);
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy - 3.4 * u),
            width: 1.7 * u,
            height: 1.7 * u,
          ),
          fill,
        );
        canvas.drawLine(
          Offset(cx, cy - 1 * u),
          Offset(cx, cy + 3.8 * u),
          stroke,
        );
      case KaoriIconKind.google:
        _paintGoogle(canvas, size, u);
      case KaoriIconKind.bookmark:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 4.4 * u, cy - 7.4 * u)
            ..lineTo(cx + 4.4 * u, cy - 7.4 * u)
            ..lineTo(cx + 4.4 * u, cy + 7.4 * u)
            ..lineTo(cx, cy + 3.4 * u)
            ..lineTo(cx - 4.4 * u, cy + 7.4 * u)
            ..close(),
          stroke,
        );
      case KaoriIconKind.historyClock:
        canvas.drawArc(
          Rect.fromCircle(center: Offset(cx, cy), radius: 6.6 * u),
          0.7,
          math.pi * 1.55,
          false,
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 6.8 * u, cy - 4.6 * u)
            ..lineTo(cx - 3.2 * u, cy - 6.2 * u)
            ..lineTo(cx - 3.4 * u, cy - 2.2 * u)
            ..close(),
          fill,
        );
        canvas.drawLine(Offset(cx, cy), Offset(cx, cy - 3.8 * u), stroke);
        canvas.drawLine(
          Offset(cx, cy),
          Offset(cx + 3.2 * u, cy + 1.6 * u),
          stroke,
        );
      case KaoriIconKind.people:
        canvas.drawCircle(Offset(cx - 2.6 * u, cy - 3.4 * u), 2.5 * u, fill);
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(cx - 2.6 * u, cy + 5.4 * u),
            width: 9 * u,
            height: 7 * u,
          ),
          math.pi,
          math.pi,
          false,
          stroke,
        );
        canvas.drawCircle(Offset(cx + 4.6 * u, cy - 3.8 * u), 2 * u, fill);
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(cx + 4.6 * u, cy + 4.8 * u),
            width: 7 * u,
            height: 5.6 * u,
          ),
          math.pi,
          math.pi,
          false,
          stroke,
        );
      case KaoriIconKind.chart:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 7 * u, cy - 7 * u)
            ..lineTo(cx - 7 * u, cy + 7 * u)
            ..lineTo(cx + 7.4 * u, cy + 7 * u),
          stroke,
        );
        for (final (dx, h) in [(-3.4, 3.6), (0.0, 5.8), (3.4, 8.2)]) {
          canvas.drawRect(
            Rect.fromLTWH(
              cx + (dx - 1.1) * u,
              cy + (7 - h) * u,
              2.2 * u,
              h * u,
            ),
            fill,
          );
        }
      case KaoriIconKind.server:
        for (final dy in [-3.4, 1.6]) {
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset(cx, cy + dy * u),
              width: 13 * u,
              height: 4.2 * u,
            ),
            stroke,
          );
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset(cx - 4.4 * u, cy + dy * u),
              width: 1.6 * u,
              height: 1.6 * u,
            ),
            fill,
          );
        }
      case KaoriIconKind.globe:
        canvas.drawCircle(Offset(cx, cy), 7.4 * u, stroke);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(cx, cy),
            width: 7.4 * u,
            height: 14.8 * u,
          ),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 7.4 * u, cy),
          Offset(cx + 7.4 * u, cy),
          stroke,
        );
      case KaoriIconKind.expand:
        for (final (sx, sy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)]) {
          canvas.drawPath(
            Path()
              ..moveTo(cx + sx * 7 * u, cy + sy * 3.4 * u)
              ..lineTo(cx + sx * 7 * u, cy + sy * 7 * u)
              ..lineTo(cx + sx * 3.4 * u, cy + sy * 7 * u),
            stroke,
          );
        }
      case KaoriIconKind.sparkle:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 1 * u, cy - 8 * u)
            ..lineTo(cx + 1.2 * u, cy - 2.2 * u)
            ..lineTo(cx + 7 * u, cy)
            ..lineTo(cx + 1.2 * u, cy + 2.2 * u)
            ..lineTo(cx - 1 * u, cy + 8 * u)
            ..lineTo(cx - 3.2 * u, cy + 2.2 * u)
            ..lineTo(cx - 8 * u, cy)
            ..lineTo(cx - 3.2 * u, cy - 2.2 * u)
            ..close(),
          fill,
        );
      case KaoriIconKind.bell:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 4 * u, cy + 4.6 * u)
            ..cubicTo(
              cx - 4 * u,
              cy - 1 * u,
              cx - 4.4 * u,
              cy - 4.6 * u,
              cx,
              cy - 6.4 * u,
            )
            ..cubicTo(
              cx + 4.4 * u,
              cy - 4.6 * u,
              cx + 4 * u,
              cy - 1 * u,
              cx + 4 * u,
              cy + 4.6 * u,
            )
            ..lineTo(cx + 6.4 * u, cy + 6.4 * u)
            ..lineTo(cx - 6.4 * u, cy + 6.4 * u)
            ..close(),
          stroke,
        );
        canvas.drawCircle(Offset(cx, cy + 8 * u), 1.3 * u, fill);
      case KaoriIconKind.screenPlay:
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy),
            width: 15.4 * u,
            height: 10.6 * u,
          ),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 2.4 * u, cy - 3.2 * u)
            ..lineTo(cx + 3.2 * u, cy)
            ..lineTo(cx - 2.4 * u, cy + 3.2 * u)
            ..close(),
          fill,
        );
      case KaoriIconKind.palette:
        canvas.drawCircle(Offset(cx, cy), 7 * u, stroke);
        for (final (dx, dy) in [
          (-3.4, -3),
          (0.2, -4.2),
          (3.6, -2.4),
          (-3.8, 1.4),
        ]) {
          canvas.drawCircle(Offset(cx + dx * u, cy + dy * u), 1.25 * u, fill);
        }
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(cx + 2.4 * u, cy + 3.6 * u),
            width: 4.6 * u,
            height: 3.4 * u,
          ),
          0.2,
          2.4,
          false,
          stroke,
        );
      case KaoriIconKind.user:
        canvas.drawCircle(Offset(cx, cy - 3.2 * u), 3.1 * u, fill);
        canvas.drawArc(
          Rect.fromCenter(
            center: Offset(cx, cy + 6.4 * u),
            width: 11 * u,
            height: 7 * u,
          ),
          math.pi,
          math.pi,
          false,
          stroke,
        );
      case KaoriIconKind.trash:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 5.4 * u, cy - 4.4 * u)
            ..lineTo(cx + 5.4 * u, cy - 4.4 * u)
            ..lineTo(cx + 4.4 * u, cy + 7.4 * u)
            ..lineTo(cx - 4.4 * u, cy + 7.4 * u)
            ..close(),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 7 * u, cy - 6.6 * u),
          Offset(cx + 7 * u, cy - 6.6 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 1.8 * u, cy - 6.6 * u),
          Offset(cx - 1.8 * u, cy - 8.4 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx + 1.8 * u, cy - 6.6 * u),
          Offset(cx + 1.8 * u, cy - 8.4 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 1.8 * u, cy - 1.8 * u),
          Offset(cx - 1.8 * u, cy + 4.4 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx + 1.8 * u, cy - 1.8 * u),
          Offset(cx + 1.8 * u, cy + 4.4 * u),
          stroke,
        );
      case KaoriIconKind.login:
        canvas.drawPath(
          Path()
            ..moveTo(cx - 6.4 * u, cy - 7.4 * u)
            ..lineTo(cx - 6.4 * u, cy + 7.4 * u)
            ..lineTo(cx + 2.6 * u, cy + 7.4 * u),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 1 * u, cy)
            ..lineTo(cx + 6.6 * u, cy),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx + 3.4 * u, cy - 3.2 * u)
            ..lineTo(cx + 6.6 * u, cy)
            ..lineTo(cx + 3.4 * u, cy + 3.2 * u),
          stroke,
        );
      case KaoriIconKind.minus:
        canvas.drawLine(Offset(cx - 6 * u, cy), Offset(cx + 6 * u, cy), stroke);
      case KaoriIconKind.square:
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(cx, cy),
            width: 11 * u,
            height: 11 * u,
          ),
          stroke,
        );
      case KaoriIconKind.upload:
        canvas.drawPath(
          Path()
            ..moveTo(cx, cy + 6 * u)
            ..lineTo(cx, cy - 3 * u),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(cx - 3.4 * u, cy - 0.6 * u)
            ..lineTo(cx, cy - 4.4 * u)
            ..lineTo(cx + 3.4 * u, cy - 0.6 * u),
          stroke,
        );
        canvas.drawLine(
          Offset(cx - 5.4 * u, cy + 6.6 * u),
          Offset(cx + 5.4 * u, cy + 6.6 * u),
          stroke,
        );
      case KaoriIconKind.radio:
        // Broadcast dot with two signal arcs opening to the right.
        final dot = Offset(cx - 3.2 * u, cy + 3.2 * u);
        canvas.drawCircle(dot, 1.7 * u, fill);
        for (final r in [4.2 * u, 7.4 * u]) {
          canvas.drawArc(
            Rect.fromCircle(center: dot, radius: r),
            -math.pi / 4,
            math.pi / 2,
            false,
            stroke,
          );
        }
      case KaoriIconKind.brightness:
        canvas.drawCircle(Offset(cx, cy), 3.4 * u, fill);
        for (var i = 0; i < 8; i++) {
          final a = i * math.pi / 4;
          canvas.drawLine(
            Offset(cx + 5.2 * u * math.cos(a), cy + 5.2 * u * math.sin(a)),
            Offset(cx + 7.6 * u * math.cos(a), cy + 7.6 * u * math.sin(a)),
            stroke,
          );
        }
    }
  }

  Path _heartPath(Size s) {
    final cx = s.width / 2, cy = s.height / 2;
    final u = s.width / 24;
    return Path()
      ..moveTo(cx, cy + 7.6 * u)
      ..cubicTo(
        cx - 9.4 * u,
        cy + 1.4 * u,
        cx - 7.4 * u,
        cy - 6.8 * u,
        cx - 3.4 * u,
        cy - 6.8 * u,
      )
      ..cubicTo(cx - 1.2 * u, cy - 6.8 * u, cx, cy - 5 * u, cx, cy - 3.4 * u)
      ..cubicTo(
        cx,
        cy - 5 * u,
        cx + 1.2 * u,
        cy - 6.8 * u,
        cx + 3.4 * u,
        cy - 6.8 * u,
      )
      ..cubicTo(
        cx + 7.4 * u,
        cy - 6.8 * u,
        cx + 9.4 * u,
        cy + 1.4 * u,
        cx,
        cy + 7.6 * u,
      )
      ..close();
  }

  Path _starPath(Size s) {
    final cx = s.width / 2, cy = s.height / 2;
    final u = s.width / 24;
    final path = Path();
    for (var i = 0; i < 10; i++) {
      final r = (i.isEven ? 8.6 : 3.8) * u;
      final a = -math.pi / 2 + i * math.pi / 5;
      final p = Offset(cx + r * math.cos(a), cy + r * math.sin(a));
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }

  /// Four-color "G" built from arcs (the recognizable Google mark, drawn
  /// from scratch instead of using a font glyph).
  void _paintGoogle(Canvas canvas, Size size, double u) {
    final cx = size.width / 2, cy = size.height / 2;
    final r = 7.2 * u;
    final rect = Rect.fromCircle(center: Offset(cx, cy), radius: r);
    const arcs = <(Color, double, double)>[
      (Color(0xFFEA4335), -0.35, 1.25),
      (Color(0xFFFBBC05), 0.95, 1.25),
      (Color(0xFF34A853), 2.2, 1.25),
      (Color(0xFF4285F4), 3.45, 1.55),
    ];
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6 * u
      ..strokeCap = StrokeCap.butt;
    for (final (c, start, sweep) in arcs) {
      paint.color = c;
      canvas.drawArc(rect, start, sweep, false, paint);
    }
    final bar = Paint()..color = const Color(0xFF4285F4);
    canvas.drawRect(
      Rect.fromLTWH(cx - 0.4 * u, cy - 1.3 * u, r + 0.4 * u, 2.6 * u),
      bar,
    );
  }

  @override
  bool shouldRepaint(covariant _KaoriIconPainter old) =>
      old.kind != kind || old.color != color;
}
