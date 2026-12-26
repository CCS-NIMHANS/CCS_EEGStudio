import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../topostats/mpl_colormaps.dart';
import '../../topostats/topo_interp.dart';
import '../../topostats/topo_paint.dart';
import 'group_plots.dart';
import 'group_study.dart';

/// Electrodes with a known place on the head, in order.
List<int> placed(List<String> labels) => [
      for (var i = 0; i < labels.length; i++)
        if (isStandard1020Channel(labels[i], contextLabels: labels)) i,
    ];

double mapLimit(Iterable<List<double>> maps) =>
    maps.expand((m) => m).where((v) => v.isFinite).fold(0.1, (m, v) => math.max(m, v.abs()));

/// Scalp map: red positive, blue negative. Ringed electrodes are significant.
class ScalpMap extends StatelessWidget {
  const ScalpMap({
    super.key,
    required this.title,
    required this.labels,
    required this.values,
    required this.limit,
    this.significant,
    this.size = 150,
    this.onTap,
    this.chosen = false,
    this.small = false,
  });
  final String title;
  final List<String> labels;
  final List<double> values;
  final double limit, size;
  final List<bool>? significant;
  final VoidCallback? onTap;
  final bool chosen, small;

  @override
  Widget build(BuildContext context) {
    final at = placed(labels);
    final body = SizedBox(
      width: size,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(title,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: small ? 11.5 : 13, fontWeight: small ? null : FontWeight.w600, color: Colors.black)),
        SizedBox(
          width: size,
          height: size,
          child: at.length < 4
              ? const Center(
                  child: Text('Electrode places are not known', textAlign: TextAlign.center, style: TextStyle(color: Colors.black54)))
              : RepaintBoundary(
                  child: CustomPaint(
                    painter: _ScalpPainter(
                      [for (final i in at) labels[i]],
                      [for (final i in at) values[i]],
                      limit,
                      significant == null ? null : [for (final i in at) significant![i]],
                      small,
                    ),
                  ),
                ),
        ),
      ]),
    );
    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(color: chosen ? const Color(0xFFFDE9C4) : null, borderRadius: BorderRadius.circular(6)),
        child: body,
      ),
    );
  }
}

class _ScalpPainter extends CustomPainter {
  _ScalpPainter(this.labels, this.values, this.limit, this.significant, this.small);
  final List<String> labels;
  final List<double> values;
  final double limit;
  final List<bool>? significant;
  final bool small;
  @override
  void paint(Canvas canvas, Size size) => paintTopomap(
        canvas,
        Offset.zero & size,
        TopoInterpolator.forChannels(labels, res: small ? 32 : 64),
        values,
        vmin: -limit,
        vmax: limit,
        highlight: significant,
        sensors: !small,
        contours: !small,
      );
  @override
  bool shouldRepaint(_ScalpPainter old) =>
      old.limit != limit || !_same(old.values, values) || !_same(old.significant, significant) || !_same(old.labels, labels);
  static bool _same(List? a, List? b) {
    if (a?.length != b?.length) return false;
    for (var i = 0; i < (a?.length ?? 0); i++) {
      if (a![i] != b![i]) return false;
    }
    return true;
  }
}

/// Head with every electrode as a button. Channels without a known place are listed below.
class ElectrodePicker extends StatelessWidget {
  const ElectrodePicker({super.key, required this.labels, required this.chosen, required this.onToggle, this.size = 390});
  final List<String> labels;
  final Set<String> chosen;
  final ValueChanged<String> onToggle;
  final double size;

  @override
  Widget build(BuildContext context) {
    final at = placed(labels), scheme = Theme.of(context).colorScheme;
    final on = chosen.map((c) => c.toLowerCase()).toSet();
    final names = [for (final i in at) labels[i]];
    final pos = names.isEmpty ? const <Pt>[] : topoPositions(names);
    final reach = pos.fold(kPickerHead, (m, p) => math.max(m, math.sqrt(p.x * p.x + p.y * p.y)));
    final d = (names.length > 100 ? 17.0 : names.length > 40 ? 31.0 : 36.0) * size / 390;
    final r = size / 2 - d / 2 - 4;
    final spots = _apart([for (final p in pos) Offset(p.x / reach * r, -p.y / reach * r)], d + 1, r);
    Widget button(String l) {
      final sel = on.contains(l.toLowerCase());
      return Tooltip(
        message: l,
        child: InkWell(
          key: ValueKey('electrode-$l'),
          customBorder: const CircleBorder(),
          onTap: () => onToggle(l),
          child: Container(
            width: d,
            height: d,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: sel ? scheme.primary : Colors.white,
              border: Border.all(color: sel ? scheme.primary : const Color(0xFF94A3B8)),
            ),
            child: d < 20
                ? null
                : Text(l,
                    style: TextStyle(fontSize: d * (l.length > 3 ? .27 : .35), color: sel ? scheme.onPrimary : const Color(0xFF334155))),
          ),
        ),
      );
    }

    final loose = [for (var i = 0; i < labels.length; i++) if (!at.contains(i)) labels[i]];
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (names.isNotEmpty)
        SizedBox(
          width: size,
          height: size + 12,
          child: Stack(children: [
            Positioned.fill(child: CustomPaint(painter: _HeadPainter(size, r * kPickerHead / reach))),
            for (var i = 0; i < names.length; i++)
              Positioned(
                left: size / 2 + spots[i].dx - d / 2,
                top: 12 + size / 2 + spots[i].dy - d / 2,
                child: button(names[i]),
              ),
          ]),
        ),
      if (loose.isNotEmpty) Wrap(spacing: 4, runSpacing: 4, children: [for (final l in loose) button(l)]),
    ]);
  }
}

/// Nudges buttons that overlap until each can be read and clicked. Neighbours stay neighbours.
List<Offset> _apart(List<Offset> at, double gap, double limit) {
  final p = [...at];
  for (var round = 0; round < 200; round++) {
    var moved = false;
    for (var i = 0; i < p.length; i++) {
      for (var j = 0; j < i; j++) {
        final v = p[i] - p[j], l = v.distance;
        if (l >= gap - .2) continue;
        final push = (l < 1e-6 ? const Offset(1, 0) : v / l) * ((gap - l) / 2);
        p[i] += push;
        p[j] -= push;
        moved = true;
      }
    }
    for (var i = 0; i < p.length; i++) {
      if (p[i].distance > limit) p[i] = p[i] / p[i].distance * limit;
    }
    if (!moved) break;
  }
  return p;
}

/// Head circle in the units of the electrode positions.
const kPickerHead = 0.095;

class _HeadPainter extends CustomPainter {
  _HeadPainter(this.size, this.radius);
  final double size, radius;
  @override
  void paint(Canvas canvas, Size s) {
    final pen = Paint()
      ..color = const Color(0xFF94A3B8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final c = Offset(size / 2, 12 + size / 2);
    canvas.drawCircle(c, radius, pen);
    canvas.drawPath(
        Path()
          ..moveTo(c.dx - radius * .1, c.dy - radius)
          ..lineTo(c.dx, c.dy - radius * 1.1)
          ..lineTo(c.dx + radius * .1, c.dy - radius),
        pen);
  }

  @override
  bool shouldRepaint(_HeadPainter old) => old.size != size || old.radius != radius;
}

/// ERP image: one line per trial in recorded order, first trial on top. Colour is voltage.
/// Rejected trials carry an orange mark on the left.
class ErpTrialImage extends StatefulWidget {
  const ErpTrialImage({
    super.key,
    required this.title,
    required this.timesMs,
    required this.trials,
    required this.limit,
    this.smooth = 1,
    this.window,
  });
  final String title;
  final List<double> timesMs;
  final List<(ErpTrial, Float32List)> trials;
  final double limit;
  final int smooth;
  final (double, double)? window;
  @override
  State<ErpTrialImage> createState() => _ErpTrialImageState();
}

class _ErpTrialImageState extends State<ErpTrialImage> {
  ui.Image? image;
  int request = 0;

  @override
  void initState() {
    super.initState();
    _draw();
  }

  @override
  void didUpdateWidget(ErpTrialImage old) {
    super.didUpdateWidget(old);
    if (old.trials != widget.trials || old.limit != widget.limit || old.smooth != widget.smooth) _draw();
  }

  @override
  void dispose() {
    request = -1;
    image?.dispose();
    super.dispose();
  }

  void _draw() {
    final mine = ++request;
    final h = widget.trials.length, w = widget.timesMs.length;
    if (h == 0 || w == 0) {
      image?.dispose();
      image = null;
      return;
    }
    final lut = kMplColormaps['RdBu_r']!;
    final pixels = Uint32List(w * h);
    final reach = widget.smooth ~/ 2;
    for (var t = 0; t < h; t++) {
      // Smoothing never mixes rejected trials into kept ones.
      final near = [
        for (var k = math.max(0, t - reach); k <= math.min(h - 1, t + reach); k++)
          if (widget.trials[k].$1.kept == widget.trials[t].$1.kept) widget.trials[k].$2,
      ];
      for (var i = 0; i < w; i++) {
        var v = 0.0;
        for (final r in near) {
          v += r[i];
        }
        final x = ((v / near.length / widget.limit + 1) / 2).clamp(0.0, 1.0);
        final c = lut[(x * (lut.length - 1)).round()];
        // ARGB to the byte order of rgba8888.
        pixels[t * w + i] = 0xFF000000 | (c & 0xFF) << 16 | (c & 0xFF00) | (c >> 16 & 0xFF);
      }
    }
    ui.decodeImageFromPixels(pixels.buffer.asUint8List(), w, h, ui.PixelFormat.rgba8888, (made) {
      if (!mounted || mine != request) {
        made.dispose();
        return;
      }
      setState(() {
        image?.dispose();
        image = made;
      });
    });
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: Colors.black)),
        const SizedBox(height: 4),
        Expanded(
          child: widget.trials.isEmpty
              ? const Center(child: Text('No trials', style: TextStyle(color: Colors.black54)))
              : CustomPaint(
                  painter: _ImagePainter(image, widget.timesMs, [for (final t in widget.trials) t.$1.kept], widget.window),
                  child: const SizedBox.expand(),
                ),
        ),
      ]);
}

class _ImagePainter extends CustomPainter {
  _ImagePainter(this.image, this.times, this.kept, this.window);
  final ui.Image? image;
  final List<double> times;
  final List<bool> kept;
  final (double, double)? window;
  @override
  void paint(Canvas canvas, Size size) {
    final box = Rect.fromLTRB(44, 2, size.width - 6, size.height - 20);
    if (box.width < 20 || box.height < 20) return;
    final row = box.height / kept.length;
    if (image != null) {
      canvas.drawImageRect(image!, Rect.fromLTWH(0, 0, image!.width.toDouble(), image!.height.toDouble()), box,
          Paint()..filterQuality = FilterQuality.none);
    }
    final mark = Paint()..color = const Color(0xFFEA580C);
    for (var t = 0; t < kept.length; t++) {
      if (!kept[t]) canvas.drawRect(Rect.fromLTWH(box.left - 9, box.top + t * row, 7, math.max(1, row - .5)), mark);
    }
    double x(double t) => box.left + (t - times.first) / (times.last - times.first) * box.width;
    final line = Paint()
      ..color = Colors.black
      ..strokeWidth = 1;
    if (times.first < 0 && times.last > 0) canvas.drawLine(Offset(x(0), box.top), Offset(x(0), box.bottom), line);
    if (window != null) {
      final edge = Paint()
        ..color = const Color(0xFFB45309)
        ..strokeWidth = 1.5;
      for (final t in [window!.$1, window!.$2]) {
        final at = x(t.clamp(times.first, times.last));
        for (var y = box.top; y < box.bottom; y += 8) {
          canvas.drawLine(Offset(at, y), Offset(at, math.min(y + 4, box.bottom)), edge);
        }
      }
    }
    canvas.drawRect(box, line..style = PaintingStyle.stroke);
    final help = ErpWavePainter(times, const [], null, (0, 1), false);
    help.label(canvas, '1', Offset(box.left - 13, box.top + 6), right: true);
    help.label(canvas, '${kept.length}', Offset(box.left - 13, box.bottom - 6), right: true);
    final step = niceStep(times.last - times.first, 5);
    for (var t = (times.first / step).ceil() * step; t <= times.last; t += step) {
      help.label(canvas, ErpWavePainter.number(t, step), Offset(x(t), box.bottom + 10), centre: true);
    }
  }

  @override
  bool shouldRepaint(_ImagePainter old) =>
      old.image != image || old.window != window || old.kept.length != kept.length;
}
