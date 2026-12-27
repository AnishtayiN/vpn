import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/voidrau_theme.dart';

/// Rolling down/up history: two lines on a shared scale, so a glance says
/// whether the tunnel is idle, busy, or saturated.
///
/// Cyan is download, coral is upload — the same pairing the Speed page has
/// always used, now shared with the Connect page's hero card so the two
/// graphs can never drift apart in colour or scale.
class RateSparkline extends StatelessWidget {
  const RateSparkline({
    super.key,
    required this.down,
    required this.up,
    this.height = 46,
  });

  /// Download rates (bytes/s), oldest first.
  final List<double> down;

  /// Upload rates (bytes/s), oldest first.
  final List<double> up;

  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _SparkPainter(
          down,
          up,
          gridColor: VoidrauTheme.lineOf(context),
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  // Snapshot copies: callers may pass a shared mutable history list that
  // they keep appending to / trimming in place. Holding the caller's list
  // would make old and new painters see the same (already-mutated) values,
  // so shouldRepaint could never tell the graph had changed once the
  // history reached its cap and the length stopped growing.
  _SparkPainter(List<double> down, List<double> up,
      {required this.gridColor})
      : down = List.of(down),
        up = List.of(up);
  final List<double> down;
  final List<double> up;

  /// Theme-aware grid colour (the painter itself has no BuildContext).
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height - 0.5),
        Offset(size.width, size.height - 0.5), grid);
    var peak = 0.0;
    for (final v in [...down, ...up]) {
      peak = math.max(peak, v);
    }
    if (peak <= 0) return;
    _line(canvas, size, down, peak, VoidrauColors.cyan);
    _line(canvas, size, up, peak, VoidrauColors.coral);
  }

  void _line(Canvas canvas, Size size, List<double> values, double peak,
      Color color) {
    if (values.length < 2) return;
    final step = size.width / (values.length - 1);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final y = size.height - (values[i] / peak) * (size.height - 4) - 2;
      final x = i * step;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) {
    if (old.gridColor != gridColor) return true;
    // Full comparison, not just length + last value: at the history cap a
    // new sample shifts every point left while length (and possibly the
    // last value) stay the same, and the line must still move. Histories
    // are capped at ~60 points, so this is cheap.
    return !_sameValues(old.down, down) || !_sameValues(old.up, up);
  }

  static bool _sameValues(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
