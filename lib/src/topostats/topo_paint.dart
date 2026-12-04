import 'dart:ui' as ui;

import '../ui_settings.dart';
// lib/src/topostats/topo_paint.dart
//
// Stand-alone MNE-style topomap painter (same interpolation, head outline
// and colormaps as the TopoStats figure) for reports and thumbnails.

import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'mpl_colormaps.dart';
import 'topo_interp.dart';

/// Paints one topomap of [values] (ordered like [interp.channels]) into
/// [box] (px). Colour limits [vmin]..[vmax] map onto [cmap].
void paintTopomap(
  Canvas canvas,
  Rect box,
  TopoInterpolator interp,
  List<double> values, {
  required double vmin,
  required double vmax,
  String cmap = 'RdBu_r',
  bool sensors = true,
  List<bool>? highlight,
  double outlineWidth = 1.0,
  bool fittedHead = true,
  bool contours = true,
}) {
  final lut = kMplColormaps[cmap] ?? kMplColormaps['viridis']!;
  final radius = interp.outlines.clipRadius;
  final lim = fittedHead
      ? (
          x0: -radius * 1.18,
          x1: radius * 1.18,
          y0: -radius * 1.08,
          y1: radius * 1.22,
        )
      : interp.outlines.axesLimits;
  final aspect = (lim.y1 - lim.y0) / (lim.x1 - lim.x0);
  Rect ax;
  if (box.width * aspect <= box.height) {
    final h = box.width * aspect;
    ax = Rect.fromLTWH(box.left, box.center.dy - h / 2, box.width, h);
  } else {
    final w = box.height / aspect;
    ax = Rect.fromLTWH(box.center.dx - w / 2, box.top, w, box.height);
  }
  final k = ax.width / (lim.x1 - lim.x0);
  final cr = interp.outlines.clipRadius;

  // Fill NaNs with the mean so the interpolation stays defined.
  final finite = values.where((v) => v.isFinite).toList();
  final fill = finite.isEmpty
      ? 0.0
      : finite.reduce((a, b) => a + b) / finite.length;
  final v = [for (final x in values) x.isFinite ? x : fill];
  final z = interp.grid(v);

  canvas.save();
  canvas.translate(ax.left - lim.x0 * k, ax.top + lim.y1 * k);
  canvas.scale(k, -k);
  paintScalpField(
    canvas,
    cr,
    z,
    interp.res,
    lut,
    vmin,
    vmax,
    pixel: 1 / k,
    contours: contours,
  );
  paintScalpOutline(canvas, cr, outlineWidth / k);
  if (sensors) {
    for (var i = 0; i < interp.pos.length; i++) {
      final p = interp.pos[i];
      paintScalpSensor(
        canvas,
        Offset(p.x, p.y),
        cr,
        1 / k,
        highlighted: highlight != null && i < highlight.length && highlight[i],
      );
    }
  }
  canvas.restore();
}

const scalpBands = 12;
const _ink = Color(0xFF0F172A);

Color scalpBandColor(List<int> lut, int band) =>
    Color(lut[((band + .5) * lut.length / scalpBands).floor()]);

/// Draw linearly interpolated bands on a triangulated square sample grid.
void paintScalpField(
  Canvas canvas,
  double radius,
  List<double> grid,
  int res,
  List<int> lut,
  double min,
  double max, {
  required double pixel,
  bool contours = true,
}) {
  final disc = Rect.fromCircle(center: Offset.zero, radius: radius);
  canvas.save();
  canvas.clipPath(Path()..addOval(disc));
  if (max > min) {
    final step = 2 * radius / (res - 1);
    final points = List.generate(
      grid.length,
      (i) => Offset(-radius + i % res * step, -radius + (i ~/ res) * step),
    );
    if (UiSettings.instance.smoothScalpMaps) {
      final colors = [
        for (final value in grid)
          value.isFinite
              ? Color(
                  lut[((value - min) / (max - min) * (lut.length - 1))
                      .round()
                      .clamp(0, lut.length - 1)],
                )
              : const Color(0x00000000),
      ];
      final indices = <int>[];
      void addTriangle(int a, int b, int c) {
        if (grid[a].isFinite && grid[b].isFinite && grid[c].isFinite) {
          indices.addAll([a, b, c]);
        }
      }

      for (var y = 0; y < res - 1; y++) {
        for (var x = 0; x < res - 1; x++) {
          final a = y * res + x;
          addTriangle(a, a + 1, a + res + 1);
          addTriangle(a, a + res + 1, a + res);
        }
      }
      canvas.drawVertices(
        ui.Vertices(
          ui.VertexMode.triangles,
          points,
          colors: colors,
          indices: indices,
        ),
        BlendMode.dst,
        Paint(),
      );
      canvas.restore();
      return;
    }
    final bands = List.generate(scalpBands, (_) => Path());
    final dots = Path();
    void triangle(int a, int b, int c) {
      final ids = [a, b, c];
      final values = [grid[a], grid[b], grid[c]];
      if (!values.every((value) => value.isFinite)) return;
      int band(double value) => ((value - min) / (max - min) * scalpBands)
          .floor()
          .clamp(0, scalpBands - 1);
      final first = band(values.reduce(math.min));
      final last = band(values.reduce(math.max));
      // The lowest layer covers the triangle. Higher layers cover only
      // the portion above their threshold.
      bands[first].addPolygon([points[a], points[b], points[c]], true);
      for (var i = first + 1; i <= last; i++) {
        final threshold = min + (max - min) * i / scalpBands;
        final polygon = <Offset>[];
        final crossings = <Offset>[];
        for (var j = 0; j < 3; j++) {
          final next = (j + 1) % 3;
          final from = points[ids[j]];
          final to = points[ids[next]];
          final inside = values[j] >= threshold;
          if (inside) polygon.add(from);
          if (inside != (values[next] >= threshold)) {
            final point = Offset.lerp(
              from,
              to,
              (threshold - values[j]) / (values[next] - values[j]),
            )!;
            polygon.add(point);
            crossings.add(point);
          }
        }
        bands[i].addPolygon(polygon, true);
        if (contours && crossings.length == 2) {
          final mid = Offset.lerp(crossings.first, crossings.last, .5)!;
          dots.addOval(Rect.fromCircle(center: mid, radius: .3 * pixel));
        }
      }
    }

    for (var y = 0; y < res - 1; y++) {
      for (var x = 0; x < res - 1; x++) {
        final a = y * res + x;
        triangle(a, a + 1, a + res + 1);
        triangle(a, a + res + 1, a + res);
      }
    }
    for (var i = 0; i < scalpBands; i++) {
      canvas.drawPath(
        bands[i],
        Paint()
          ..isAntiAlias = false
          ..color = scalpBandColor(lut, i),
      );
    }
    if (contours)
      canvas.drawPath(dots, Paint()..color = const Color(0xBFFFFFFF));
  } else {
    canvas.drawRect(
      disc,
      Paint()..color = scalpBandColor(lut, scalpBands ~/ 2),
    );
  }
  canvas.restore();
}

void paintScalpOutline(Canvas canvas, double r, double width) {
  final pen = Paint()
    ..color = _ink
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeWidth = width;
  canvas.drawCircle(Offset.zero, r, pen);
  canvas.drawPath(
    Path()
      ..moveTo(-.085 * r, .996 * r)
      ..lineTo(0, 1.13 * r)
      ..lineTo(.085 * r, .996 * r),
    pen,
  );
  for (final side in [-1, 1]) {
    canvas.drawPath(
      Path()
        ..moveTo(side * .99 * r, .14 * r)
        ..quadraticBezierTo(side * 1.15 * r, 0, side * .99 * r, -.14 * r),
      pen,
    );
  }
}

void paintScalpSensor(
  Canvas canvas,
  Offset point,
  double radius,
  double pixel, {
  bool highlighted = false,
  double? highlightRadius,
  double? highlightWidth,
}) {
  if (point.distance > radius * 1.02) return;
  final size = radius * .028;
  canvas.drawCircle(point, size, Paint()..color = const Color(0xFFFFFFFF));
  final ring = Paint()
    ..color = _ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = .65 * pixel;
  canvas.drawCircle(point, size, ring);
  if (highlighted) {
    ring.strokeWidth = highlightWidth ?? 1.1 * pixel;
    canvas.drawCircle(
      point,
      highlightRadius ?? math.max(size * 1.8, 2.6 * pixel),
      ring,
    );
  }
}

/// Vertical colourbar with min / max labels drawn by [label].
void paintColorbar(Canvas canvas, Rect r, {String cmap = 'RdBu_r'}) {
  final lut = kMplColormaps[cmap] ?? kMplColormaps['viridis']!;
  final smooth = UiSettings.instance.smoothScalpMaps;
  final steps = smooth ? 128 : scalpBands;
  for (var i = 0; i < steps; i++) {
    final c = smooth
        ? Color(lut[(i * (lut.length - 1) / (steps - 1)).round()])
        : scalpBandColor(lut, i);
    final y1 = r.bottom - r.height * i / steps;
    final y0 = r.bottom - r.height * (i + 1) / steps;
    canvas.drawRect(Rect.fromLTRB(r.left, y0, r.right, y1), Paint()..color = c);
  }
  canvas.drawRect(
    r,
    Paint()
      ..color = const Color(0xFF333333)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(0.5, r.width / 12),
  );
}
