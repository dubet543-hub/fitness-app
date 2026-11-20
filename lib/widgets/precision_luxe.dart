// SolidCore Precision Luxe — shared analytics components (Step 7, Phase B).
//
// Small, presentation-only pieces used by the redesigned analytics screens
// (Performance Dashboard, and later Workload/Recovery Analytics). Nothing
// here computes or alters any metric — every value a caller passes in comes
// from the existing AthleteMetrics/HomeMetrics data layer. Flat colours only:
// no gradients, glassmorphism, glows or shadows, matching the Home screen's
// design system.
import 'dart:math' show max;
import 'package:flutter/material.dart';
import '../core/theme.dart';

/// Small filled triangle that encodes trend direction by shape, not just
/// colour, so it still reads for colour-blind users. Same visual contract as
/// the one on the Home screen, kept as an independent copy here so Phase C+
/// can use it without touching the already-approved Home screen file.
class TrendArrow extends StatelessWidget {
  final bool up;
  final double size;
  const TrendArrow({super.key, required this.up, this.size = 10});

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size(size, size), painter: _TrendArrowPainter(up: up));
}

class _TrendArrowPainter extends CustomPainter {
  final bool up;
  const _TrendArrowPainter({required this.up});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = kTextSecondary;
    final path = Path();
    if (up) {
      path
        ..moveTo(size.width / 2, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height);
    } else {
      path
        ..moveTo(size.width / 2, size.height)
        ..lineTo(size.width, 0)
        ..lineTo(0, 0);
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TrendArrowPainter old) => old.up != up;
}

/// A single headline-row stat: small label, big value + unit, optional trend
/// arrow. Used beside a screen's primary KPI for secondary metrics.
class StatTile extends StatelessWidget {
  final String label, value, unit;
  final bool? trendUp; // null = no prior value to compare against
  const StatTile({super.key, required this.label, required this.value, this.unit = '', this.trendUp});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary, letterSpacing: 0.4)),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kTextPrimary, letterSpacing: -0.5)),
                  if (unit.isNotEmpty) TextSpan(text: unit, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kTextSecondary)),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (trendUp != null) ...[
              const SizedBox(width: 6),
              Padding(padding: const EdgeInsets.only(bottom: 3), child: TrendArrow(up: trendUp!)),
            ],
          ],
        ),
      ],
    );
  }
}

/// Compact historical-trend line — solid stroke, point markers, no area
/// fill, no gradient. Reads [values] oldest → newest; [labels] (same length,
/// may be empty) draws a sparse date axis beneath it.
class MiniTrendChart extends StatelessWidget {
  final List<double> values;
  final List<String> labels;
  final Color color;
  final double height;
  const MiniTrendChart({
    super.key,
    required this.values,
    required this.color,
    this.labels = const [],
    this.height = 64,
  });

  @override
  Widget build(BuildContext context) {
    if (values.length < 2) {
      return SizedBox(
        height: height,
        child: const Center(
          child: Text('Not enough history yet', style: TextStyle(fontSize: 12, color: kTextSecondary)),
        ),
      );
    }
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: _MiniTrendPainter(values: values, labels: labels, color: color)),
    );
  }
}

class _MiniTrendPainter extends CustomPainter {
  final List<double> values;
  final List<String> labels;
  final Color color;
  const _MiniTrendPainter({required this.values, required this.labels, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    final hasLabels = labels.length == n;
    final dateLabelH = hasLabels ? 14.0 : 0.0;
    final plotTop = 4.0, plotBottom = size.height - dateLabelH - 2;
    final plotH = plotBottom - plotTop;

    double vMin = values.reduce((a, b) => a < b ? a : b);
    double vMax = values.reduce((a, b) => a > b ? a : b);
    if (vMax - vMin < 1e-6) {
      vMin -= 1;
      vMax += 1;
    }
    final pad = (vMax - vMin) * 0.12;
    vMin -= pad;
    vMax += pad;

    double xAt(int i) => size.width * i / (n - 1);
    double yFor(double v) => plotBottom - ((v - vMin) / (vMax - vMin)) * plotH;

    final linePaint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(xAt(0), yFor(values[0]));
    for (int i = 1; i < n; i++) {
      path.lineTo(xAt(i), yFor(values[i]));
    }
    canvas.drawPath(path, linePaint);

    for (int i = 0; i < n; i++) {
      final isLast = i == n - 1;
      final c = Offset(xAt(i), yFor(values[i]));
      canvas.drawCircle(c, isLast ? 3.5 : 2.5, Paint()..color = kCard);
      canvas.drawCircle(c, isLast ? 3.5 : 2.5, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 1.4);
    }

    if (hasLabels) {
      final step = n > 6 ? (n / 4).ceil() : max(1, n - 1);
      for (int i = 0; i < n; i += step) {
        _paintLabel(canvas, labels[i], xAt(i), size.height - dateLabelH + 2);
      }
      if ((n - 1) % step != 0) {
        _paintLabel(canvas, labels[n - 1], xAt(n - 1), size.height - dateLabelH + 2);
      }
    }
  }

  void _paintLabel(Canvas canvas, String s, double cx, double y) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: const TextStyle(fontSize: 10.5, color: kTextSecondary)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset((cx - tp.width / 2).clamp(0.0, double.infinity), y));
  }

  @override
  bool shouldRepaint(covariant _MiniTrendPainter old) =>
      old.values != values || old.labels != labels || old.color != color;
}
