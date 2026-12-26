import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../plot_style.dart';

/// Group identity colours; conditions within a group differ by line style.
const kGroupColors = [
  Color(0xFF2563EB), Color(0xFFC2410C), Color(0xFF15803D),
  Color(0xFF7E22CE), Color(0xFF0E7490), Color(0xFFBE185D),
];
Color groupColor(int i) => kGroupColors[i % kGroupColors.length];

class ErpTrace {
  const ErpTrace(this.label, this.values, this.color, {this.sem, this.dashed = false, this.width = 1.8});
  final String label;
  final List<double> values;
  final List<double>? sem;
  final Color color;
  final bool dashed;
  final double width;
}

double niceStep(double span, int ticks) {
  final raw = span / ticks;
  final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  for (final m in [1, 2, 5, 10]) {
    if (m * mag >= raw) return m * mag;
  }
  return raw;
}

/// Shared symmetric-enough voltage range for traces that are compared by eye.
(double, double) voltageRange(Iterable<ErpTrace> traces) {
  var lo = -0.5, hi = 0.5;
  for (final t in traces) {
    for (var i = 0; i < t.values.length; i++) {
      final e = t.sem?[i] ?? 0;
      lo = math.min(lo, t.values[i] - e);
      hi = math.max(hi, t.values[i] + e);
    }
  }
  final pad = (hi - lo) * 0.06;
  return (lo - pad, hi + pad);
}

/// ERP waveform plot. Positive voltage is always up.
class ErpWavePlot extends StatelessWidget {
  const ErpWavePlot({
    super.key,
    required this.timesMs,
    required this.traces,
    this.window,
    this.range,
    this.compact = false,
    this.title,
    this.onWindow,
  });

  /// Lets the window be dragged. Called while dragging, and once with `done` at the end.
  final void Function(double from, double to, bool done)? onWindow;
  final List<double> timesMs;
  final List<ErpTrace> traces;
  final (double, double)? window;
  final (double, double)? range;
  final bool compact;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final plot = CustomPaint(
      painter: ErpWavePainter(timesMs, traces, window, range ?? voltageRange(traces), compact),
      child: const SizedBox.expand(),
    );
    if (compact) return plot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null)
          Text(title!, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Colors.black)),
        Wrap(
          spacing: 14,
          children: [
            for (final t in traces)
              if (t.label.isNotEmpty)
              Row(mainAxisSize: MainAxisSize.min, children: [
                CustomPaint(size: const Size(20, 10), painter: _LegendLine(t.color, t.dashed)),
                const SizedBox(width: 5),
                Text(t.label, style: const TextStyle(fontSize: 12, color: Color(0xFF334155))),
              ]),
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: onWindow == null || window == null || timesMs.length < 3
              ? plot
              : _WindowDrag(timesMs: timesMs, window: window!, onWindow: onWindow!, child: plot),
        ),
      ],
    );
  }
}

/// Drag an edge to move it, the middle to move the window, or elsewhere to draw a new one.
class _WindowDrag extends StatefulWidget {
  const _WindowDrag({required this.timesMs, required this.window, required this.onWindow, required this.child});
  final List<double> timesMs;
  final (double, double) window;
  final void Function(double, double, bool) onWindow;
  final Widget child;
  @override
  State<_WindowDrag> createState() => _WindowDragState();
}

class _WindowDragState extends State<_WindowDrag> {
  /// -1 left edge, 1 right edge, 0 whole window, 2 new window.
  int mode = 2;
  double grabbed = 0;
  (double, double) from = (0, 0);
  (double, double)? last;
  bool nearEdge = false;

  double _time(double x, double width) {
    // Same margins as the painter.
    final box = ErpWavePainter(const [], const [], null, (0, 1), false).plotArea(Size(width, 100));
    final t = widget.timesMs;
    return (t.first + (x - box.left) / box.width * (t.last - t.first)).clamp(t.first, t.last);
  }

  void _move(double t) {
    final lo = widget.timesMs.first, hi = widget.timesMs.last;
    final least = 2 * (widget.timesMs[1] - lo);
    var (a, b) = from;
    switch (mode) {
      case -1:
        a = math.min(t, b - least);
      case 1:
        b = math.max(t, a + least);
      case 0:
        final d = (t - grabbed).clamp(lo - a, hi - b);
        a += d;
        b += d;
      default:
        a = math.min(grabbed, t);
        b = math.max(math.max(grabbed, t), a + least);
    }
    if (b > hi) (a, b) = (math.min(a, hi - least), hi);
    if (a < lo) (a, b) = (lo, math.max(b, lo + least));
    last = (a.ceilToDouble(), b.floorToDouble());
    widget.onWindow(last!.$1, last!.$2, false);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth;
        // Ten pixels on either side of an edge count as the edge.
        final reach = (_time(110, w) - _time(100, w)).abs();
        bool edge(double t, double e) => (t - e).abs() <= reach;
        return MouseRegion(
          cursor: nearEdge ? SystemMouseCursors.resizeLeftRight : SystemMouseCursors.precise,
          onHover: (e) {
            final t = _time(e.localPosition.dx, w);
            final near = edge(t, widget.window.$1) || edge(t, widget.window.$2);
            if (near != nearEdge) setState(() => nearEdge = near);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragDown: (d) {
              final t = _time(d.localPosition.dx, w);
              final (a, b) = from = widget.window;
              grabbed = t;
              last = null;
              mode = edge(t, b) && (t >= (a + b) / 2)
                  ? 1
                  : edge(t, a)
                      ? -1
                      : t > a && t < b
                          ? 0
                          : 2;
            },
            onHorizontalDragUpdate: (d) => _move(_time(d.localPosition.dx, w)),
            // The widget may not have been rebuilt since the last move.
            onHorizontalDragEnd: (_) {
              if (last case final l?) widget.onWindow(l.$1, l.$2, true);
            },
            child: widget.child,
          ),
        );
      });
}

class _LegendLine extends CustomPainter {
  _LegendLine(this.color, this.dashed);
  final Color color;
  final bool dashed;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 2;
    final y = size.height / 2;
    if (dashed) {
      for (var x = 0.0; x < size.width; x += 7) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 4, size.width), y), p);
      }
    } else {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_LegendLine old) => old.color != color || old.dashed != dashed;
}

class ErpWavePainter extends CustomPainter {
  ErpWavePainter(this.times, this.traces, this.window, this.range, this.compact);
  final List<double> times;
  final List<ErpTrace> traces;
  final (double, double)? window;
  final (double, double) range;
  final bool compact;

  Rect plotArea(Size s) => compact
      ? Rect.fromLTRB(2, 2, s.width - 2, s.height - 2)
      : Rect.fromLTRB(38, 6, s.width - 8, s.height - 34);

  /// Canvas y for a voltage: larger voltage, smaller y.
  double yOf(double v, Rect box) =>
      box.top + (range.$2 - v) / (range.$2 - range.$1) * box.height;

  void label(Canvas c, String s, Offset at, {bool right = false, bool centre = false}) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: const TextStyle(fontSize: 11, color: Color(0xFF475569), fontFamily: ErpPlotStyle.fontFamily),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(c, at - Offset(right ? p.width : (centre ? p.width / 2 : 0), p.height / 2));
  }

  static String number(double v, double step) {
    final x = v.abs() < step * 1e-6 ? 0.0 : v;
    return x.toStringAsFixed(step < 1 ? 1 : 0).replaceAll('-', '−');
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (times.length < 2 || size.width < 20 || size.height < 20) return;
    final box = plotArea(size);
    double x(double t) => box.left + (t - times.first) / (times.last - times.first) * box.width;
    double y(double v) => yOf(v.clamp(range.$1, range.$2), box);
    if (window != null) {
      canvas.drawRect(
        Rect.fromLTRB(x(window!.$1.clamp(times.first, times.last)), box.top,
            x(window!.$2.clamp(times.first, times.last)), box.bottom),
        Paint()..color = const Color(0xFFFDE9C4),
      );
    }
    final zero = Paint()
      ..color = compact ? const Color(0xFF94A3B8) : const Color(0xFF475569)
      ..strokeWidth = 1;
    if (!compact) {
      final grid = Paint()
        ..color = const Color(0xFFE2E8F0)
        ..strokeWidth = 1;
      final s = niceStep(range.$2 - range.$1, 6);
      for (var v = (range.$1 / s).ceil() * s; v <= range.$2; v += s) {
        canvas.drawLine(Offset(box.left, y(v)), Offset(box.right, y(v)), grid);
        label(canvas, number(v, s), Offset(box.left - 5, y(v)), right: true);
      }
      final q = niceStep(times.last - times.first, 6);
      for (var t = (times.first / q).ceil() * q; t <= times.last; t += q) {
        label(canvas, number(t, q), Offset(x(t), box.bottom + 9), centre: true);
      }
      label(canvas, 'Time (ms), amplitude in µV, positive up',
          Offset(box.center.dx, box.bottom + 25), centre: true);
    }
    canvas.drawLine(Offset(box.left, y(0)), Offset(box.right, y(0)), zero);
    if (times.first < 0 && times.last > 0) {
      canvas.drawLine(Offset(x(0), box.top), Offset(x(0), box.bottom), zero);
    }
    for (final t in traces) {
      final n = math.min(times.length, t.values.length);
      if (t.sem != null) {
        final band = Path();
        for (var i = 0; i < n; i++) {
          final o = Offset(x(times[i]), y(t.values[i] + t.sem![i]));
          i == 0 ? band.moveTo(o.dx, o.dy) : band.lineTo(o.dx, o.dy);
        }
        for (var i = n - 1; i >= 0; i--) {
          band.lineTo(x(times[i]), y(t.values[i] - t.sem![i]));
        }
        canvas.drawPath(band..close(), Paint()..color = t.color.withValues(alpha: .15));
      }
      final line = Path();
      for (var i = 0; i < n; i++) {
        final o = Offset(x(times[i]), y(t.values[i]));
        i == 0 ? line.moveTo(o.dx, o.dy) : line.lineTo(o.dx, o.dy);
      }
      final pen = Paint()
        ..color = t.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 1.3 : t.width
        ..strokeJoin = StrokeJoin.round;
      if (!t.dashed) {
        canvas.drawPath(line, pen);
      } else {
        for (final m in line.computeMetrics()) {
          for (var d = 0.0; d < m.length; d += 8) {
            canvas.drawPath(m.extractPath(d, d + 5), pen);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(ErpWavePainter old) => true;
}

/// Individual values per group with the group mean.
class GroupDotPlot extends StatelessWidget {
  const GroupDotPlot({super.key, required this.groups});
  final List<(String, List<(String, double)>)> groups;
  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _DotPainter(groups), child: const SizedBox.expand());
}

class _DotPainter extends CustomPainter {
  _DotPainter(this.groups);
  final List<(String, List<(String, double)>)> groups;
  @override
  void paint(Canvas canvas, Size size) {
    final all = [for (final g in groups) ...g.$2.map((p) => p.$2), 0.0];
    var lo = all.reduce(math.min), hi = all.reduce(math.max);
    final pad = math.max((hi - lo) * .08, .1);
    lo -= pad;
    hi += pad;
    final helper = ErpWavePainter(const [0, 1], const [], null, (lo, hi), false);
    final box = helper.plotArea(size);
    double y(double v) => helper.yOf(v, box);
    final s = niceStep(hi - lo, 6);
    for (var v = (lo / s).ceil() * s; v <= hi; v += s) {
      canvas.drawLine(Offset(box.left, y(v)), Offset(box.right, y(v)),
          Paint()..color = v.abs() < s * 1e-6 ? const Color(0xFF475569) : const Color(0xFFE2E8F0));
      helper.label(canvas, ErpWavePainter.number(v, s), Offset(box.left - 5, y(v)), right: true);
    }
    for (var g = 0; g < groups.length; g++) {
      final cx = box.left + box.width * (g + .5) / groups.length;
      final values = groups[g].$2;
      for (var i = 0; i < values.length; i++) {
        canvas.drawCircle(Offset(cx + ((i * 7) % 9 - 4) * math.min(5, 14 / groups.length), y(values[i].$2)), 4,
            Paint()..color = groupColor(g).withValues(alpha: .65));
      }
      if (values.isNotEmpty) {
        final m = values.map((v) => v.$2).reduce((a, b) => a + b) / values.length;
        canvas.drawLine(Offset(cx - 60 / math.max(2, groups.length), y(m)), Offset(cx + 60 / math.max(2, groups.length), y(m)),
            Paint()
              ..color = Colors.black
              ..strokeWidth = 2);
      }
      helper.label(canvas, '${groups[g].$1} (n = ${values.length})', Offset(cx, box.bottom + (groups.length > 2 && g.isOdd ? 23 : 10)), centre: true);
    }
  }

  @override
  bool shouldRepaint(_DotPainter old) => true;
}

/// Mean and standard error of each group at each session or level.
class LevelPlot extends StatelessWidget {
  const LevelPlot({super.key, required this.levels, required this.groups});
  final List<String> levels;

  /// Group name and (mean, standard error) per level; null where the group has no data.
  final List<(String, List<(double, double)?>)> groups;
  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _LevelPainter(levels, groups), child: const SizedBox.expand());
}

class _LevelPainter extends CustomPainter {
  _LevelPainter(this.levels, this.groups);
  final List<String> levels;
  final List<(String, List<(double, double)?>)> groups;
  @override
  void paint(Canvas canvas, Size size) {
    var lo = 0.0, hi = 0.0;
    for (final v in groups.expand((g) => g.$2).nonNulls) {
      lo = math.min(lo, v.$1 - v.$2);
      hi = math.max(hi, v.$1 + v.$2);
    }
    final pad = math.max((hi - lo) * .08, .1);
    lo -= pad;
    hi += pad;
    final helper = ErpWavePainter(const [0, 1], const [], null, (lo, hi), false);
    final box = helper.plotArea(size);
    double y(double v) => helper.yOf(v, box);
    final s = niceStep(hi - lo, 6);
    for (var v = (lo / s).ceil() * s; v <= hi; v += s) {
      canvas.drawLine(Offset(box.left, y(v)), Offset(box.right, y(v)),
          Paint()..color = v.abs() < s * 1e-6 ? const Color(0xFF475569) : const Color(0xFFE2E8F0));
      helper.label(canvas, ErpWavePainter.number(v, s), Offset(box.left - 5, y(v)), right: true);
    }
    double x(int level, int g) =>
        box.left + box.width * (level + .5) / levels.length + (g - (groups.length - 1) / 2) * 9;
    for (var i = 0; i < levels.length; i++) {
      helper.label(canvas, levels[i], Offset(box.left + box.width * (i + .5) / levels.length, box.bottom + 11), centre: true);
    }
    for (var g = 0; g < groups.length; g++) {
      final pen = Paint()
        ..color = groupColor(g)
        ..strokeWidth = 2;
      Offset? last;
      for (var i = 0; i < levels.length; i++) {
        final v = groups[g].$2[i];
        if (v == null) {
          last = null;
          continue;
        }
        final at = Offset(x(i, g), y(v.$1));
        if (last != null) canvas.drawLine(last, at, pen);
        canvas.drawLine(Offset(at.dx, y(v.$1 - v.$2)), Offset(at.dx, y(v.$1 + v.$2)), pen);
        canvas.drawCircle(at, 4, pen);
        last = at;
      }
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) => true;
}
