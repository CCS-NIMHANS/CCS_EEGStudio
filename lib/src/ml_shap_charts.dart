// lib/src/ml_shap_charts.dart
//
// 100% native Flutter CustomPainter charts + high-DPI PNG exporter (zero Matplotlib)
// for Post-Feature-Extraction ML, Out-of-Sample TreeSHAP, Crossnobis MDS,
// Concentric-Ring Polar Impact Profiles, and Interactive All-Features Explorer.

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'ml_shap_engine.dart';
import 'theme.dart';

const Map<String, Color> _kRegionColors = {
  'Frontal': Color(0xFF0284C7),
  'Central': Color(0xFF16A34A),
  'Parietal': Color(0xFFD97706),
  'Occipital': Color(0xFF9333EA),
  'Global': Color(0xFF6366F1),
  'Other': Color(0xFF64748B),
};

const List<String> kFamilyOrder = [
  'Oscillatory_PSD',
  'Oscillatory_FOOOF',
  'Oscillatory_IRASA',
  'Aperiodic',
  'Complexity',
  'Timescale',
  'Connectivity',
  'Other',
];

const Map<String, Color> kFamilyColors = {
  'Oscillatory_PSD': Color(0xFF4E79A7),
  'Oscillatory_FOOOF': Color(0xFF76B7B2),
  'Oscillatory_IRASA': Color(0xFF59A14F),
  'Aperiodic': Color(0xFFEDC948),
  'Complexity': Color(0xFFE15759),
  'Timescale': Color(0xFFF28E2B),
  'Connectivity': Color(0xFFB07AA1),
  'IRASA': Color(0xFF59A14F),
  'DFA/FEI': Color(0xFFF28E2B),
  'Spectral': Color(0xFF4E79A7),
  'Other': Color(0xFF94A3B8),
};

const List<Color> _kStatePalette = [
  Color(0xFF4C72B0),
  Color(0xFF2CA02C),
  Color(0xFFD95F02),
  Color(0xFF9333EA),
  Color(0xFFDC2626),
  Color(0xFF0D9488),
  Color(0xFFDB2777),
  Color(0xFF4F46E5),
];

const List<Color> kSubjectPalette = [
  Color(0xFF1F77B4),
  Color(0xFFFF7F0E),
  Color(0xFF2CA02C),
  Color(0xFFD62728),
  Color(0xFF9467BD),
  Color(0xFF8C564B),
  Color(0xFFE377C2),
  Color(0xFF17BECF),
];

Color smartStateColor(String state, int idx) {
  final l = state.trim().toLowerCase();
  final isEc = l.endsWith('_ec') || l.endsWith(' ec') || l.contains('eyesclosed');
  if (l.contains('rest')) {
    return isEc ? const Color(0xFF8AB0E6) : const Color(0xFF4C72B0);
  }
  if (l.contains('med')) {
    return isEc ? const Color(0xFF98DF8A) : const Color(0xFF2CA02C);
  }
  if (l.contains('read') || l.contains('chant')) {
    return isEc ? const Color(0xFFFCAE6B) : const Color(0xFFD95F02);
  }
  return _kStatePalette[idx % _kStatePalette.length];
}

Color familyColor(String family) => kFamilyColors[family] ?? const Color(0xFF94A3B8);

String shortRegionTag(String region) {
  final t = region.trim();
  if (t.length <= 4) return t;
  return t.substring(0, 4);
}

MlFeatureSignature flipSignature(MlFeatureSignature s) => MlFeatureSignature(
  feature: s.feature,
  region: s.region,
  family: s.family,
  hedgesG: -s.hedgesG,
  signedShap: -s.signedShap,
  absShap: s.absShap,
  pValue: s.pValue,
  qValue: s.qValue,
);

List<MlFeatureSignature> deriveFallbackPairwise(
  MlSubjectResult sub,
  String stateA,
  String stateB,
) {
  final aList = sub.topSignaturesByState[stateA] ?? const [];
  final bList = sub.topSignaturesByState[stateB] ?? const [];
  final byFeatB = <String, MlFeatureSignature>{
    for (final s in bList) '${s.region}|${s.feature}': s,
  };
  final out = <MlFeatureSignature>[];
  for (final sa in aList) {
    final sb = byFeatB['${sa.region}|${sa.feature}'];
    final diffShap = sa.signedShap - (sb?.signedShap ?? 0.0);
    final diffG = sa.hedgesG - (sb?.hedgesG ?? 0.0);
    out.add(MlFeatureSignature(
      feature: sa.feature,
      region: sa.region,
      family: sa.family,
      hedgesG: diffG,
      signedShap: diffShap,
      absShap: 0.5 * (sa.absShap + (sb?.absShap ?? 0.0)),
      pValue: math.min(sa.pValue, sb?.pValue ?? 1.0),
      qValue: math.min(sa.qValue, sb?.qValue ?? 1.0),
    ));
  }
  out.sort((u, v) => v.signedShap.abs().compareTo(u.signedShap.abs()));
  return out;
}

List<MlFeatureSignature> getPairwiseSignatures(
  MlSubjectResult sub,
  String stateA,
  String stateB,
) {
  final fwd = sub.pairwiseMarkers['${stateA}__vs__$stateB'];
  if (fwd != null) return fwd;
  final rev = sub.pairwiseMarkers['${stateB}__vs__$stateA'];
  if (rev != null) return [for (final s in rev) flipSignature(s)];
  return deriveFallbackPairwise(sub, stateA, stateB);
}

void _drawText(
  Canvas canvas,
  String text,
  Offset pos, {
  double size = 11,
  Color color = const Color(0xFF1E293B),
  FontWeight weight = FontWeight.normal,
  TextAlign align = TextAlign.left,
  double? maxWidth,
  int maxLines = 1,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: color, fontSize: size, fontWeight: weight, height: 1.18),
    ),
    textDirection: TextDirection.ltr,
    textAlign: align,
    maxLines: maxLines,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth ?? 1200);
  double dx = pos.dx;
  if (align == TextAlign.center) {
    dx -= tp.width * 0.5;
  } else if (align == TextAlign.right) {
    dx -= tp.width;
  }
  tp.paint(canvas, Offset(dx, pos.dy));
}

void _drawPillLabel(
  Canvas canvas,
  String text,
  Offset center, {
  double size = 8.5,
  Color textColor = const Color(0xFF0F172A),
  FontWeight weight = FontWeight.w600,
  Color fillColor = Colors.white,
  Color? borderColor,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: textColor, fontSize: size, fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final r = Rect.fromCenter(
    center: center,
    width: tp.width + 8,
    height: tp.height + 3,
  );
  final rr = RRect.fromRectAndRadius(r, const Radius.circular(3));
  canvas.drawRRect(rr, Paint()..color = fillColor);
  if (borderColor != null) {
    canvas.drawRRect(
      rr,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6,
    );
  }
  tp.paint(canvas, Offset(r.left + 4, r.top + 1.5));
}

void _drawArrowLine(
  Canvas canvas,
  Offset p0,
  Offset p1, {
  Color color = const Color(0xFF1E293B),
  double strokeWidth = 2.0,
  double shrink = 8.5,
}) {
  final delta = p1 - p0;
  final dist = delta.distance;
  if (dist <= shrink * 2 + 2) return;
  final dir = delta / dist;
  final a = p0 + dir * shrink;
  final b = p1 - dir * shrink;
  canvas.drawLine(
    a,
    b,
    Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round,
  );
  const headLen = 8.5;
  const halfAngle = 0.44;
  final ang = math.atan2(dir.dy, dir.dx);
  final pLeft = Offset(
    b.dx - headLen * math.cos(ang - halfAngle),
    b.dy - headLen * math.sin(ang - halfAngle),
  );
  final pRight = Offset(
    b.dx - headLen * math.cos(ang + halfAngle),
    b.dy - headLen * math.sin(ang + halfAngle),
  );
  final path = Path()
    ..moveTo(b.dx, b.dy)
    ..lineTo(pLeft.dx, pLeft.dy)
    ..lineTo(pRight.dx, pRight.dy)
    ..close();
  canvas.drawPath(path, Paint()..color = color);
}

void _drawDashedLine(
  Canvas canvas,
  Offset p0,
  Offset p1, {
  Color color = const Color(0xFF64748B),
  double strokeWidth = 1.2,
  double dash = 5.0,
  double gap = 4.0,
}) {
  final delta = p1 - p0;
  final dist = delta.distance;
  if (dist <= 1e-3) return;
  final dir = delta / dist;
  final paint = Paint()
    ..color = color
    ..strokeWidth = strokeWidth;
  var d = 0.0;
  while (d < dist) {
    final dEnd = math.min(d + dash, dist);
    canvas.drawLine(p0 + dir * d, p0 + dir * dEnd, paint);
    d += dash + gap;
  }
}

Color _heatmapColor(double t) {
  final c = t.clamp(0.0, 1.0);
  if (c < 0.5) {
    return Color.lerp(const Color(0xFFF8FAFC), const Color(0xFFF59E0B), c * 2)!;
  }
  return Color.lerp(const Color(0xFFF59E0B), const Color(0xFF991B1B), (c - 0.5) * 2)!;
}

void _drawFamilyLegend(Canvas canvas, double width, double yTop, List<String> presentFamilies) {
  final fams = [
    for (final f in kFamilyOrder)
      if (presentFamilies.isEmpty || presentFamilies.contains(f)) f,
  ];
  if (fams.isEmpty) return;

  final itemWidths = <double>[];
  var totalW = 0.0;
  for (final f in fams) {
    final tp = TextPainter(
      text: TextSpan(text: f, style: const TextStyle(fontSize: 9.5, color: Color(0xFF1E293B))),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = 16 + tp.width + 12;
    itemWidths.add(w);
    totalW += w;
  }
  final boxW = math.min(width - 32, totalW + 16);
  final boxRect = Rect.fromCenter(center: Offset(width * 0.5, yTop + 13), width: boxW, height: 24);
  canvas.drawRRect(RRect.fromRectAndRadius(boxRect, const Radius.circular(4)), Paint()..color = const Color(0xFFF8FAFC));
  canvas.drawRRect(
    RRect.fromRectAndRadius(boxRect, const Radius.circular(4)),
    Paint()
      ..color = const Color(0xFFCBD5E1)
      ..style = PaintingStyle.stroke,
  );

  var x = boxRect.left + 10;
  for (var i = 0; i < fams.length; i++) {
    if (x + itemWidths[i] > boxRect.right - 4) break;
    final fam = fams[i];
    canvas.drawRect(Rect.fromLTWH(x, yTop + 7, 11, 11), Paint()..color = familyColor(fam));
    canvas.drawRect(
      Rect.fromLTWH(x, yTop + 7, 11, 11),
      Paint()
        ..color = const Color(0xFF334155)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5,
    );
    _drawText(canvas, fam, Offset(x + 15, yTop + 6.5), size: 9.5);
    x += itemWidths[i];
  }
}

void _drawSignedShapSubplot(
  Canvas canvas,
  Rect bounds, {
  required String title,
  required String xLabel,
  required List<MlFeatureSignature> sigs,
  required bool showHedgesG,
}) {
  _drawText(
    canvas,
    title,
    Offset(bounds.left + 175 + (bounds.width - 190) * 0.5, bounds.top),
    size: 11,
    weight: FontWeight.bold,
    align: TextAlign.center,
    maxWidth: bounds.width - 16,
  );

  final labelWidth = showHedgesG ? 215.0 : 180.0;
  final plotRect = Rect.fromLTRB(
    bounds.left + labelWidth,
    bounds.top + 22,
    bounds.right - 14,
    bounds.bottom - 34,
  );
  canvas.drawRect(plotRect, Paint()..color = const Color(0xFFFAFAFC));
  canvas.drawRect(
    plotRect,
    Paint()
      ..color = const Color(0xFF475569)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8,
  );

  if (sigs.isEmpty) {
    _drawText(
      canvas,
      'No matching features',
      plotRect.center - const Offset(0, 6),
      size: 10,
      color: const Color(0xFF64748B),
      align: TextAlign.center,
    );
    return;
  }

  var minVal = 0.0;
  var maxVal = 0.0;
  for (final s in sigs) {
    minVal = math.min(minVal, s.signedShap);
    maxVal = math.max(maxVal, s.signedShap);
  }
  final spanRaw = math.max(1e-6, maxVal - minVal);
  minVal = minVal < 0 ? minVal - spanRaw * 0.08 : 0.0;
  maxVal = maxVal > 0 ? maxVal + spanRaw * 0.08 : 0.0;
  if ((maxVal - minVal) < 1e-6) {
    minVal = -0.01;
    maxVal = 0.01;
  }
  double xOf(double v) => plotRect.left + ((v - minVal) / (maxVal - minVal)) * plotRect.width;

  // Grid & x-ticks
  const nTicks = 5;
  for (var t = 0; t <= nTicks; t++) {
    final v = minVal + (t / nTicks) * (maxVal - minVal);
    final x = xOf(v);
    canvas.drawLine(
      Offset(x, plotRect.top),
      Offset(x, plotRect.bottom),
      Paint()..color = const Color(0xFFE2E8F0),
    );
    canvas.drawLine(
      Offset(x, plotRect.bottom),
      Offset(x, plotRect.bottom + 4),
      Paint()..color = const Color(0xFF475569),
    );
    _drawText(
      canvas,
      v.abs() < 1e-4 ? '0' : v.toStringAsFixed(3),
      Offset(x, plotRect.bottom + 6),
      size: 8.5,
      color: const Color(0xFF334155),
      align: TextAlign.center,
    );
  }

  // Zero line
  final zeroX = xOf(0.0);
  canvas.drawLine(
    Offset(zeroX, plotRect.top),
    Offset(zeroX, plotRect.bottom),
    Paint()
      ..color = const Color(0xFF0F172A)
      ..strokeWidth = 1.0,
  );

  final rowH = plotRect.height / sigs.length;
  final bh = math.min(18.0, rowH * 0.72);
  for (var i = 0; i < sigs.length; i++) {
    final s = sigs[i];
    final cy = plotRect.top + (i + 0.5) * rowH;
    final xEnd = xOf(s.signedShap);
    final barRect = Rect.fromLTRB(
      math.min(zeroX, xEnd),
      cy - bh * 0.5,
      math.max(zeroX, xEnd),
      cy + bh * 0.5,
    );
    final col = familyColor(s.family);
    canvas.drawRect(barRect, Paint()..color = col);
    canvas.drawRect(
      barRect,
      Paint()
        ..color = const Color(0xFF334155)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6,
    );

    final gTag = showHedgesG
        ? ' (g=${s.hedgesG >= 0 ? '+' : ''}${s.hedgesG.toStringAsFixed(1)})'
        : '';
    final lbl = '[${shortRegionTag(s.region)}] ${s.feature}$gTag';
    _drawText(
      canvas,
      lbl,
      Offset(plotRect.left - 6, cy - 5.5),
      size: math.min(9.5, math.max(7.5, rowH * 0.42)),
      color: const Color(0xFF0F172A),
      align: TextAlign.right,
      maxWidth: labelWidth - 10,
    );
  }

  _drawText(
    canvas,
    xLabel,
    Offset(plotRect.center.dx, plotRect.bottom + 18),
    size: 9,
    color: const Color(0xFF334155),
    align: TextAlign.center,
  );
}

/// Snapshot 4 — Multi-panel State-Defining Features grid colored by feature family.
class MlStateShapGridPainter extends CustomPainter {
  MlStateShapGridPainter({
    required this.title,
    required this.states,
    required this.signaturesByState,
    required this.presentFamilies,
  });

  final String title;
  final List<String> states;
  final Map<String, List<MlFeatureSignature>> signaturesByState;
  final List<String> presentFamilies;

  static double computeHeight(int maxRowsPerPanel, int nPanels, int cols) {
    final rows = math.max(1, (nPanels / cols.clamp(1, 3)).ceil());
    final panelH = math.max(240.0, maxRowsPerPanel * 22.0 + 78.0);
    return 44.0 + rows * panelH + 46.0;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    _drawText(
      canvas,
      title,
      Offset(size.width * 0.5, 10),
      size: 13.5,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );

    if (states.isEmpty) {
      _drawText(canvas, 'No states available.', Offset(size.width * 0.5, size.height * 0.5), align: TextAlign.center);
      return;
    }

    final cols = states.length == 1 ? 1 : (states.length <= 4 ? 2 : 3);
    final rows = (states.length / cols).ceil();
    final contentRect = Rect.fromLTRB(12, 38, size.width - 12, size.height - 42);
    const gapX = 14.0;
    const gapY = 14.0;
    final cellW = (contentRect.width - gapX * (cols - 1)) / cols;
    final cellH = (contentRect.height - gapY * (rows - 1)) / rows;

    for (var i = 0; i < states.length; i++) {
      final st = states[i];
      final r = i ~/ cols;
      final c = i % cols;
      final panelRect = Rect.fromLTWH(
        contentRect.left + c * (cellW + gapX),
        contentRect.top + r * (cellH + gapY),
        cellW,
        cellH,
      );
      _drawSignedShapSubplot(
        canvas,
        panelRect,
        title: '$st vs Other States',
        xLabel: 'Signed Mean |SHAP| (RF OOF)',
        sigs: signaturesByState[st] ?? const [],
        showHedgesG: false,
      );
    }

    _drawFamilyLegend(canvas, size.width, size.height - 34, presentFamilies);
  }

  @override
  bool shouldRepaint(MlStateShapGridPainter old) => true;
}

/// Snapshot 5 — Multi-panel Key State Transition Markers grid (+ Hedges' g).
class MlPairwiseTransitionsPainter extends CustomPainter {
  MlPairwiseTransitionsPainter({
    required this.title,
    required this.panels,
    required this.presentFamilies,
  });

  final String title;
  final List<({String stateA, String stateB, List<MlFeatureSignature> sigs})> panels;
  final List<String> presentFamilies;

  static double computeHeight(int maxRowsPerPanel, int nPanels, int cols) {
    final rows = math.max(1, (nPanels / cols.clamp(1, 2)).ceil());
    final panelH = math.max(255.0, maxRowsPerPanel * 22.0 + 78.0);
    return 44.0 + rows * panelH + 46.0;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    _drawText(
      canvas,
      title,
      Offset(size.width * 0.5, 10),
      size: 13.5,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );

    if (panels.isEmpty) {
      _drawText(canvas, 'Select one or more state pairs to inspect transition markers.', Offset(size.width * 0.5, size.height * 0.5), align: TextAlign.center);
      return;
    }

    final cols = panels.length == 1 ? 1 : 2;
    final rows = (panels.length / cols).ceil();
    final contentRect = Rect.fromLTRB(12, 38, size.width - 12, size.height - 42);
    const gapX = 16.0;
    const gapY = 14.0;
    final cellW = (contentRect.width - gapX * (cols - 1)) / cols;
    final cellH = (contentRect.height - gapY * (rows - 1)) / rows;

    for (var i = 0; i < panels.length; i++) {
      final p = panels[i];
      final r = i ~/ cols;
      final c = i % cols;
      final panelRect = Rect.fromLTWH(
        contentRect.left + c * (cellW + gapX),
        contentRect.top + r * (cellH + gapY),
        cellW,
        cellH,
      );
      _drawSignedShapSubplot(
        canvas,
        panelRect,
        title: '${p.stateA} vs ${p.stateB} (+ = Higher in ${p.stateA})',
        xLabel: 'Signed Mean |SHAP| (Binary Block-CV RF)',
        sigs: p.sigs,
        showHedgesG: true,
      );
    }

    _drawFamilyLegend(canvas, size.width, size.height - 34, presentFamilies);
  }

  @override
  bool shouldRepaint(MlPairwiseTransitionsPainter old) => true;
}

typedef MdsSubjectPanelData = ({
  String title,
  List<String> states,
  List<List<double>> rdm,
  List<List<double>> mds,
  double r2,
  double stress1,
});

/// Snapshot 2 — Common-Scale 2D Metric MDS of Exact Crossnobis D Matrices (single & multi-subject).
class MlCommonScaleMdsPainter extends CustomPainter {
  MlCommonScaleMdsPainter({
    required this.panels,
    required this.allStates,
    this.headerTitle = 'Common-Scale 2D Metric MDS of Exact Crossnobis D Matrices',
    this.headerSubtitle = '(Physical distance between nodes = noise-normalized Crossnobis D; dashed = task/pair shifts, arrows = EO→EC shifts)',
  });

  final List<MdsSubjectPanelData> panels;
  final List<String> allStates;
  final String headerTitle;
  final String headerSubtitle;

  static double computeHeight(int nPanels, int cols) {
    final rows = math.max(1, (nPanels / cols.clamp(1, 3)).ceil());
    return 62.0 + rows * 340.0 + 44.0;
  }

  double _niceLimit() {
    var maxAbs = 0.0;
    for (final p in panels) {
      for (final pt in p.mds) {
        if (pt.isNotEmpty) maxAbs = math.max(maxAbs, pt[0].abs());
        if (pt.length > 1) maxAbs = math.max(maxAbs, pt[1].abs());
      }
    }
    if (maxAbs < 1e-6) return 5.0;
    if (maxAbs <= 4.0) return (maxAbs * 1.25).ceilToDouble().clamp(2.0, 6.0);
    return (maxAbs * 1.18).ceilToDouble();
  }

  double _niceStep(double lim) {
    final raw = lim / 2.5;
    if (raw >= 8) return 10.0;
    if (raw >= 4) return 5.0;
    if (raw >= 1.8) return 2.0;
    if (raw >= 0.8) return 1.0;
    return 0.5;
  }

  (String base, bool isEc, bool isEo)? _parseEoEc(String st) {
    final trimmed = st.trim();
    final lower = trimmed.toLowerCase();
    for (final sep in ['_', ' ', '-']) {
      if (lower.endsWith('${sep}ec')) {
        return (trimmed.substring(0, trimmed.length - 3), true, false);
      }
      if (lower.endsWith('${sep}eo')) {
        return (trimmed.substring(0, trimmed.length - 3), false, true);
      }
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    _drawText(
      canvas,
      headerTitle,
      Offset(size.width * 0.5, 8),
      size: 13.5,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );
    _drawText(
      canvas,
      headerSubtitle,
      Offset(size.width * 0.5, 26),
      size: 10.5,
      color: const Color(0xFF475569),
      align: TextAlign.center,
    );

    if (panels.isEmpty) return;

    final cols = panels.length == 1 ? 1 : (panels.length <= 4 ? 2 : 3);
    final rows = (panels.length / cols).ceil();
    final gridRect = Rect.fromLTRB(16, 52, size.width - 16, size.height - 40);
    const gapX = 18.0;
    const gapY = 18.0;
    final cellW = (gridRect.width - gapX * (cols - 1)) / cols;
    final cellH = (gridRect.height - gapY * (rows - 1)) / rows;
    final lim = _niceLimit();
    final tickStep = _niceStep(lim);

    for (var idx = 0; idx < panels.length; idx++) {
      final pan = panels[idx];
      final r = idx ~/ cols;
      final c = idx % cols;
      final cell = Rect.fromLTWH(
        gridRect.left + c * (cellW + gapX),
        gridRect.top + r * (cellH + gapY),
        cellW,
        cellH,
      );

      _drawText(
        canvas,
        pan.title,
        Offset(cell.center.dx, cell.top),
        size: 10.5,
        weight: FontWeight.bold,
        align: TextAlign.center,
      );
      _drawText(
        canvas,
        '2D Crossnobis-MDS: R² = ${pan.r2.toStringAsFixed(3)}, Stress-1 = ${pan.stress1.toStringAsFixed(3)}',
        Offset(cell.center.dx, cell.top + 14),
        size: 9.5,
        color: const Color(0xFF334155),
        align: TextAlign.center,
      );

      final availSq = math.max(90.0, math.min(cell.width - 62, cell.height - 68));
      final plotRect = Rect.fromCenter(
        center: Offset(cell.center.dx + 14, cell.top + 32 + availSq * 0.5),
        width: availSq,
        height: availSq,
      );

      canvas.drawRect(plotRect, Paint()..color = const Color(0xFFFCFCFE));
      canvas.drawRect(
        plotRect,
        Paint()
          ..color = const Color(0xFF334155)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9,
      );

      Offset mapPt(double x, double y) => Offset(
        plotRect.center.dx + (x / lim) * (plotRect.width * 0.5),
        plotRect.center.dy - (y / lim) * (plotRect.height * 0.5),
      );

      // Zero crosshairs
      canvas.drawLine(
        Offset(plotRect.left, plotRect.center.dy),
        Offset(plotRect.right, plotRect.center.dy),
        Paint()..color = const Color(0xFFE2E8F0),
      );
      canvas.drawLine(
        Offset(plotRect.center.dx, plotRect.top),
        Offset(plotRect.center.dx, plotRect.bottom),
        Paint()..color = const Color(0xFFE2E8F0),
      );

      // Ticks
      for (double v = -((lim / tickStep).floor()) * tickStep; v <= lim + 1e-6; v += tickStep) {
        final px = plotRect.center.dx + (v / lim) * (plotRect.width * 0.5);
        final py = plotRect.center.dy - (v / lim) * (plotRect.height * 0.5);
        final label = v.abs() < 1e-6 ? '0' : (v % 1 == 0 ? v.round().toString() : v.toStringAsFixed(1));
        if (px >= plotRect.left && px <= plotRect.right) {
          canvas.drawLine(Offset(px, plotRect.bottom), Offset(px, plotRect.bottom + 3.5), Paint()..color = const Color(0xFF475569));
          _drawText(canvas, label, Offset(px, plotRect.bottom + 5), size: 8, align: TextAlign.center, color: const Color(0xFF475569));
        }
        if (py >= plotRect.top && py <= plotRect.bottom) {
          canvas.drawLine(Offset(plotRect.left - 3.5, py), Offset(plotRect.left, py), Paint()..color = const Color(0xFF475569));
          _drawText(canvas, label, Offset(plotRect.left - 6, py - 5), size: 8, align: TextAlign.right, color: const Color(0xFF475569));
        }
      }

      _drawText(canvas, 'MDS Dim 1 (Crossnobis D units)', Offset(plotRect.center.dx, plotRect.bottom + 17), size: 8.5, color: const Color(0xFF334155), align: TextAlign.center);

      final k = math.min(pan.states.length, pan.mds.length);
      final pts = <Offset>[
        for (var i = 0; i < k; i++)
          mapPt(pan.mds[i].isNotEmpty ? pan.mds[i][0] : 0.0, pan.mds[i].length > 1 ? pan.mds[i][1] : 0.0),
      ];

      // Determine EO/EC pairs + dashed edges
      final eoEcEdges = <(int, int)>[];
      final parsed = [for (final s in pan.states.take(k)) _parseEoEc(s)];
      for (var i = 0; i < k; i++) {
        final pi = parsed[i];
        if (pi == null || !pi.$3) continue; // EO
        for (var j = 0; j < k; j++) {
          final pj = parsed[j];
          if (pj != null && pj.$2 && pj.$1.toLowerCase() == pi.$1.toLowerCase()) {
            eoEcEdges.add((i, j));
          }
        }
      }

      final eoEcSet = <String>{
        for (final e in eoEcEdges) ...['${e.$1}-${e.$2}', '${e.$2}-${e.$1}'],
      };

      // Dashed edges: matched-eye if EO/EC exist, else all pairs (if k<=5) or sequential/top pairs
      final dashedEdges = <(int, int)>[];
      if (eoEcEdges.isNotEmpty) {
        for (var i = 0; i < k; i++) {
          for (var j = i + 1; j < k; j++) {
            final pi = parsed[i];
            final pj = parsed[j];
            if (pi != null && pj != null && ((pi.$3 && pj.$3) || (pi.$2 && pj.$2)) && !eoEcSet.contains('$i-$j')) {
              dashedEdges.add((i, j));
            }
          }
        }
      } else if (k <= 5) {
        for (var i = 0; i < k; i++) {
          for (var j = i + 1; j < k; j++) {
            dashedEdges.add((i, j));
          }
        }
      } else {
        for (var i = 0; i < k - 1; i++) {
          dashedEdges.add((i, i + 1));
        }
      }

      for (final e in dashedEdges) {
        _drawDashedLine(canvas, pts[e.$1], pts[e.$2], color: const Color(0xFF94A3B8), strokeWidth: 1.1);
        final mid = Offset((pts[e.$1].dx + pts[e.$2].dx) * 0.5, (pts[e.$1].dy + pts[e.$2].dy) * 0.5);
        final dVal = e.$1 < pan.rdm.length && e.$2 < pan.rdm[e.$1].length ? pan.rdm[e.$1][e.$2] : 0.0;
        _drawPillLabel(
          canvas,
          dVal.toStringAsFixed(1),
          mid,
          size: 7.5,
          textColor: const Color(0xFF475569),
          fillColor: Colors.white.withValues(alpha: 0.85),
        );
      }

      for (final e in eoEcEdges) {
        _drawArrowLine(canvas, pts[e.$1], pts[e.$2], color: const Color(0xFF1E293B), strokeWidth: 1.8);
        final mid = Offset((pts[e.$1].dx + pts[e.$2].dx) * 0.5, (pts[e.$1].dy + pts[e.$2].dy) * 0.5);
        final dVal = e.$1 < pan.rdm.length && e.$2 < pan.rdm[e.$1].length ? pan.rdm[e.$1][e.$2] : 0.0;
        _drawPillLabel(
          canvas,
          dVal.toStringAsFixed(1),
          mid,
          size: 8.0,
          textColor: const Color(0xFF0F172A),
          weight: FontWeight.bold,
          fillColor: const Color(0xFFFFF8DC).withValues(alpha: 0.92),
          borderColor: const Color(0xFFCBD5E1),
        );
      }

      // Nodes & labels
      for (var i = 0; i < k; i++) {
        final st = pan.states[i];
        final stGlobalIdx = allStates.indexOf(st);
        final col = smartStateColor(st, stGlobalIdx >= 0 ? stGlobalIdx : i);
        canvas.drawCircle(pts[i], 7.0, Paint()..color = col);
        canvas.drawCircle(
          pts[i],
          7.0,
          Paint()
            ..color = const Color(0xFF0F172A)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
        final xCoord = pan.mds[i].isNotEmpty ? pan.mds[i][0] : 0.0;
        final isRight = xCoord >= 0;
        final isEc = _parseEoEc(st)?.$2 ?? false;
        final dx = isRight ? 9.0 : -9.0;
        final dy = isEc ? 5.0 : -15.0;
        _drawText(
          canvas,
          st,
          pts[i] + Offset(dx, dy),
          size: 8.5,
          weight: FontWeight.bold,
          align: isRight ? TextAlign.left : TextAlign.right,
          color: const Color(0xFF0F172A),
        );
      }

      // Scale bar on first panel
      if (idx == 0) {
        final scaleUnits = lim >= 15 ? 10.0 : (lim >= 6 ? 5.0 : 2.0);
        final barPx = (scaleUnits / lim) * (plotRect.width * 0.5);
        final bx0 = plotRect.left + 10;
        final by = plotRect.bottom - 12;
        canvas.drawLine(
          Offset(bx0, by),
          Offset(bx0 + barPx, by),
          Paint()
            ..color = const Color(0xFF0F172A)
            ..strokeWidth = 2.6,
        );
        _drawText(
          canvas,
          '${scaleUnits.round()} Crossnobis D',
          Offset(bx0 + barPx * 0.5, by - 14),
          size: 8,
          weight: FontWeight.bold,
          align: TextAlign.center,
        );
      }
    }

    // Bottom state legend
    if (allStates.isNotEmpty) {
      final yLeg = size.height - 28;
      final approxW = math.min(size.width - 32, allStates.length * 105.0 + 24);
      final legRect = Rect.fromCenter(center: Offset(size.width * 0.5, yLeg + 11), width: approxW, height: 22);
      canvas.drawRRect(RRect.fromRectAndRadius(legRect, const Radius.circular(4)), Paint()..color = const Color(0xFFF8FAFC));
      canvas.drawRRect(
        RRect.fromRectAndRadius(legRect, const Radius.circular(4)),
        Paint()
          ..color = const Color(0xFFCBD5E1)
          ..style = PaintingStyle.stroke,
      );
      var x = legRect.left + 12;
      final stepW = (legRect.width - 16) / allStates.length;
      for (var i = 0; i < allStates.length; i++) {
        final col = smartStateColor(allStates[i], i);
        canvas.drawCircle(Offset(x + 5, yLeg + 11), 5, Paint()..color = col);
        canvas.drawCircle(
          Offset(x + 5, yLeg + 11),
          5,
          Paint()
            ..color = const Color(0xFF0F172A)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
        _drawText(canvas, allStates[i], Offset(x + 14, yLeg + 5), size: 9, maxWidth: stepW - 18);
        x += stepW;
      }
    }
  }

  @override
  bool shouldRepaint(MlCommonScaleMdsPainter old) => true;
}

/// Snapshot 3 — Concentric-Ring Polar / Radial Impact Profiles (Single & Multi-Subject).
class MlPolarImpactPainter extends CustomPainter {
  MlPolarImpactPainter({
    required this.subjects,
    required this.spokes,
    this.showValues = true,
  });

  final List<MlSubjectResult> subjects;
  final List<({String stateA, String stateB, String label})> spokes;
  final bool showValues;

  static double computeHeight(int nSubjects) {
    if (nSubjects <= 1) return 540.0;
    final cols = nSubjects <= 2 ? 1 : (nSubjects <= 4 ? 2 : 3);
    final rows = math.max(1, (nSubjects / cols).ceil());
    return math.max(540.0, 74.0 + rows * 260.0);
  }

  double _crossnobisFor(MlSubjectResult sub, String a, String b) {
    final ia = sub.states.indexOf(a);
    final ib = sub.states.indexOf(b);
    if (ia >= 0 && ib >= 0 && ia < sub.rdmMatrix.length && ib < sub.rdmMatrix[ia].length) {
      return math.max(0.0, sub.rdmMatrix[ia][ib]);
    }
    return 0.0;
  }

  double _computeNiceRmax() {
    var mx = 0.0;
    for (final s in subjects) {
      for (final sp in spokes) {
        mx = math.max(mx, _crossnobisFor(s, sp.stateA, sp.stateB));
      }
    }
    if (mx <= 1e-6) return 10.0;
    if (mx <= 4.0) return (mx * 1.25).ceilToDouble().clamp(2.0, 5.0);
    if (mx <= 12.0) return ((mx * 1.15) / 2.0).ceil() * 2.0;
    return ((mx * 1.12) / 10.0).ceil() * 10.0;
  }

  void _paintRadar(
    Canvas canvas,
    Rect area, {
    required String title,
    required List<MlSubjectResult> plotSubjects,
    required double rmax,
    required bool isLarge,
  }) {
    _drawText(
      canvas,
      title,
      Offset(area.center.dx, area.top),
      size: isLarge ? 11.5 : 10,
      weight: FontWeight.bold,
      align: TextAlign.center,
      maxLines: 2,
      maxWidth: area.width - 8,
    );

    final topOffset = isLarge ? 36.0 : 22.0;
    final radius = math.max(40.0, math.min(area.width, area.height - topOffset) * 0.34);
    final center = Offset(area.center.dx, area.top + topOffset + (area.height - topOffset) * 0.5);

    // 4 Concentric rings
    for (var ring = 1; ring <= 4; ring++) {
      final rr = radius * (ring / 4.0);
      canvas.drawCircle(
        center,
        rr,
        Paint()
          ..color = ring == 4 ? const Color(0xFF1E293B) : const Color(0xFFCBD5E1)
          ..style = PaintingStyle.stroke
          ..strokeWidth = ring == 4 ? 1.2 : 0.8,
      );
      final ringVal = rmax * (ring / 4.0);
      final ringTxt = ring == 4 && isLarge
          ? 'D=${ringVal % 1 == 0 ? ringVal.round() : ringVal.toStringAsFixed(1)}'
          : (ringVal % 1 == 0 ? ringVal.round().toString() : ringVal.toStringAsFixed(1));
      _drawText(
        canvas,
        ringTxt,
        center + Offset(3, -rr - 2),
        size: isLarge ? 8 : 7,
        color: const Color(0xFF64748B),
      );
    }

    final nSpokes = spokes.length;
    if (nSpokes < 2) return;

    // Spokes & labels
    for (var si = 0; si < nSpokes; si++) {
      final theta = -math.pi / 2 + (2 * math.pi * si) / nSpokes;
      final cosT = math.cos(theta);
      final sinT = math.sin(theta);
      final outer = Offset(center.dx + radius * cosT, center.dy + radius * sinT);
      canvas.drawLine(center, outer, Paint()..color = const Color(0xFFE2E8F0));

      final lblDist = radius + (isLarge ? 16 : 11);
      final lx = center.dx + lblDist * cosT;
      final ly = center.dy + lblDist * sinT;
      final align = cosT.abs() < 0.25 ? TextAlign.center : (cosT > 0 ? TextAlign.left : TextAlign.right);
      _drawText(
        canvas,
        spokes[si].label,
        Offset(lx, ly - 8),
        size: isLarge ? 8.5 : 7.0,
        weight: isLarge ? FontWeight.w600 : FontWeight.normal,
        align: align,
        color: const Color(0xFF1E293B),
        maxLines: 2,
        maxWidth: isLarge ? 95 : 70,
      );
    }

    // Subject polygons
    for (var sIdx = 0; sIdx < plotSubjects.length; sIdx++) {
      final sub = plotSubjects[sIdx];
      final globalIdx = subjects.indexOf(sub);
      final col = kSubjectPalette[(globalIdx >= 0 ? globalIdx : sIdx) % kSubjectPalette.length];
      final poly = Path();
      final pts = <Offset>[];
      final vals = <double>[];
      for (var si = 0; si < nSpokes; si++) {
        final v = _crossnobisFor(sub, spokes[si].stateA, spokes[si].stateB).clamp(0.0, rmax);
        vals.add(v);
        final theta = -math.pi / 2 + (2 * math.pi * si) / nSpokes;
        final rPx = (v / rmax) * radius;
        final pt = Offset(center.dx + rPx * math.cos(theta), center.dy + rPx * math.sin(theta));
        pts.add(pt);
        if (si == 0) {
          poly.moveTo(pt.dx, pt.dy);
        } else {
          poly.lineTo(pt.dx, pt.dy);
        }
      }
      poly.close();
      canvas.drawPath(
        poly,
        Paint()..color = col.withValues(alpha: plotSubjects.length > 1 ? 0.08 : 0.22),
      );
      canvas.drawPath(
        poly,
        Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = isLarge ? 2.2 : 1.8,
      );
      for (var si = 0; si < pts.length; si++) {
        canvas.drawCircle(pts[si], isLarge ? 3.8 : 3.0, Paint()..color = col);
        if (showValues && plotSubjects.length == 1) {
          _drawPillLabel(
            canvas,
            vals[si].toStringAsFixed(1),
            pts[si] + const Offset(0, -12),
            size: 7.5,
            textColor: col,
            fillColor: Colors.white.withValues(alpha: 0.85),
          );
        }
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    _drawText(
      canvas,
      'Concentric-Ring Polar / Radial Impact Profiles Across Pairwise Contrasts',
      Offset(size.width * 0.5, 8),
      size: 13.5,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );

    if (subjects.isEmpty || spokes.length < 3) {
      _drawText(
        canvas,
        spokes.length < 3
            ? 'At least 3 state pairs (≥ 3 states) are required for radial polar impact profiles.'
            : 'No subject results available.',
        Offset(size.width * 0.5, size.height * 0.5),
        size: 11,
        color: const Color(0xFF475569),
        align: TextAlign.center,
      );
      return;
    }

    final rmax = _computeNiceRmax();
    _drawText(
      canvas,
      '(100% exact Crossnobis D on every spoke — zero projection loss; shared concentric scale D = 0 to ${rmax % 1 == 0 ? rmax.round() : rmax.toStringAsFixed(1)})',
      Offset(size.width * 0.5, 26),
      size: 10.5,
      color: const Color(0xFF475569),
      align: TextAlign.center,
    );

    if (subjects.length == 1) {
      _paintRadar(
        canvas,
        Rect.fromLTRB(24, 52, size.width - 24, size.height - 16),
        title: '${subjects.first.subId} (Radius = Exact Crossnobis D)',
        plotSubjects: subjects,
        rmax: rmax,
        isLarge: true,
      );
      return;
    }

    // Multi-subject layout (Snapshot 3): Left large overlay + Right small-multiples grid
    final overlayW = size.width * 0.39;
    final leftArea = Rect.fromLTRB(14, 56, overlayW - 8, size.height - 46);
    _paintRadar(
      canvas,
      leftArea,
      title: 'A. All ${subjects.length} Subjects Overlaid\n(Radius = Exact Crossnobis D)',
      plotSubjects: subjects,
      rmax: rmax,
      isLarge: true,
    );

    // Subject legend below left overlay
    final legY = size.height - 34;
    var lx = 20.0;
    for (var i = 0; i < subjects.length; i++) {
      final col = kSubjectPalette[i % kSubjectPalette.length];
      canvas.drawLine(Offset(lx, legY + 6), Offset(lx + 14, legY + 6), Paint()..color = col..strokeWidth = 2.2);
      canvas.drawCircle(Offset(lx + 7, legY + 6), 3, Paint()..color = col);
      _drawText(canvas, subjects[i].subId, Offset(lx + 18, legY), size: 8.5, maxWidth: 90);
      lx += 98;
      if (lx > overlayW - 40) break;
    }

    final rightGrid = Rect.fromLTRB(overlayW + 8, 56, size.width - 14, size.height - 14);
    final cols = subjects.length <= 2 ? 1 : (subjects.length <= 4 ? 2 : 3);
    final rows = (subjects.length / cols).ceil();
    final cellW = rightGrid.width / cols;
    final cellH = rightGrid.height / rows;
    for (var i = 0; i < subjects.length; i++) {
      final r = i ~/ cols;
      final c = i % cols;
      final cell = Rect.fromLTWH(rightGrid.left + c * cellW, rightGrid.top + r * cellH, cellW, cellH);
      _paintRadar(
        canvas,
        cell,
        title: subjects[i].subId,
        plotSubjects: [subjects[i]],
        rmax: rmax,
        isLarge: false,
      );
    }
  }

  @override
  bool shouldRepaint(MlPolarImpactPainter old) => true;
}

class MlModelConsensusPainter extends CustomPainter {
  MlModelConsensusPainter(this.sub);
  final MlSubjectResult sub;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final padL = 54.0, padT = 38.0, padB = 46.0, padR = 24.0;
    final splitX = size.width * 0.50;

    _drawText(
      canvas,
      '${sub.subId} — Temporal Block CV Model Consensus & Confusion Matrix (${sub.nEpochs} epochs × ${sub.nFeatures} features)',
      Offset(size.width * 0.5, 10),
      size: 13,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );

    final barRect = Rect.fromLTRB(padL, padT + 14, splitX - 24, size.height - padB);
    canvas.drawRect(barRect, Paint()..color = const Color(0xFFF8FAFC));
    canvas.drawRect(
      barRect,
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke,
    );
    _drawText(
      canvas,
      'Model Consensus (BalAcc vs Macro AUC)',
      Offset(barRect.center.dx, padT - 4),
      size: 11,
      weight: FontWeight.w600,
      align: TextAlign.center,
    );

    for (var tick = 0; tick <= 5; tick++) {
      final frac = tick / 5.0;
      final y = barRect.bottom - frac * barRect.height;
      canvas.drawLine(Offset(barRect.left, y), Offset(barRect.right, y), Paint()..color = const Color(0xFFE2E8F0));
      _drawText(
        canvas,
        frac.toStringAsFixed(1),
        Offset(barRect.left - 6, y - 6),
        size: 9,
        align: TextAlign.right,
        color: const Color(0xFF475569),
      );
    }

    if (sub.models.isNotEmpty) {
      final chance = sub.models.first.chanceLevel.clamp(0.0, 1.0);
      final chanceY = barRect.bottom - chance * barRect.height;
      for (double x = barRect.left; x < barRect.right; x += 8) {
        canvas.drawLine(
          Offset(x, chanceY),
          Offset(math.min(x + 4, barRect.right), chanceY),
          Paint()
            ..color = const Color(0xFFDC2626)
            ..strokeWidth = 1.3,
        );
      }
      _drawText(
        canvas,
        'Chance ${(chance * 100).round()}%',
        Offset(barRect.right - 4, chanceY - 13),
        size: 9,
        color: const Color(0xFFDC2626),
        align: TextAlign.right,
      );

      final mCount = sub.models.length;
      final groupW = barRect.width / mCount;
      final barW = math.min(26.0, groupW * 0.28);
      for (var i = 0; i < mCount; i++) {
        final m = sub.models[i];
        final cx = barRect.left + (i + 0.5) * groupW;
        final hAcc = m.balancedAccuracy.clamp(0.0, 1.0) * barRect.height;
        final hAuc = m.macroOvrAuc.clamp(0.0, 1.0) * barRect.height;

        final r1 = Rect.fromLTRB(cx - barW - 2, barRect.bottom - hAcc, cx - 2, barRect.bottom);
        final r2 = Rect.fromLTRB(cx + 2, barRect.bottom - hAuc, cx + barW + 2, barRect.bottom);
        canvas.drawRect(r1, Paint()..color = const Color(0xFF2563EB));
        canvas.drawRect(r2, Paint()..color = const Color(0xFF0D9488));

        _drawText(canvas, m.balancedAccuracy.toStringAsFixed(2), Offset(r1.center.dx, r1.top - 12), size: 8.5, align: TextAlign.center);
        _drawText(canvas, m.macroOvrAuc.toStringAsFixed(2), Offset(r2.center.dx, r2.top - 12), size: 8.5, align: TextAlign.center);
        _drawText(canvas, m.model, Offset(cx, barRect.bottom + 6), size: 9.5, weight: FontWeight.w600, align: TextAlign.center);
        if (m.blockPermP != null) {
          _drawText(
            canvas,
            'p=${m.blockPermP!.toStringAsFixed(3)}',
            Offset(cx, barRect.bottom + 18),
            size: 8.5,
            color: m.blockPermP! <= 0.05 ? const Color(0xFF15803D) : const Color(0xFF64748B),
            align: TextAlign.center,
          );
        }
      }
    }

    canvas.drawRect(Rect.fromLTWH(barRect.left + 8, barRect.top + 8, 10, 10), Paint()..color = const Color(0xFF2563EB));
    _drawText(canvas, 'BalAcc', Offset(barRect.left + 22, barRect.top + 7), size: 9.5);
    canvas.drawRect(Rect.fromLTWH(barRect.left + 72, barRect.top + 8, 10, 10), Paint()..color = const Color(0xFF0D9488));
    _drawText(canvas, 'Macro AUC', Offset(barRect.left + 86, barRect.top + 7), size: 9.5);

    final cmModel = sub.models.firstOrNull;
    final cmRect = Rect.fromLTRB(splitX + 46, padT + 14, size.width - padR, size.height - padB);
    _drawText(
      canvas,
      'Out-of-Sample Confusion Matrix (${cmModel?.model ?? "RF"})',
      Offset(cmRect.center.dx, padT - 4),
      size: 11,
      weight: FontWeight.w600,
      align: TextAlign.center,
    );
    if (cmModel != null && cmModel.confusionMatrix.isNotEmpty && sub.states.isNotEmpty) {
      final k = sub.states.length;
      final cellW = cmRect.width / k;
      final cellH = cmRect.height / k;
      for (var r = 0; r < k && r < cmModel.confusionMatrix.length; r++) {
        final rowSum = cmModel.confusionMatrix[r].fold<int>(0, (a, b) => a + b);
        for (var c = 0; c < k && c < cmModel.confusionMatrix[r].length; c++) {
          final cnt = cmModel.confusionMatrix[r][c];
          final frac = rowSum > 0 ? cnt / rowSum : 0.0;
          final cell = Rect.fromLTWH(cmRect.left + c * cellW, cmRect.top + r * cellH, cellW, cellH);
          canvas.drawRect(cell, Paint()..color = Color.lerp(Colors.white, const Color(0xFF1D4ED8), frac)!);
          canvas.drawRect(
            cell,
            Paint()
              ..color = const Color(0xFFCBD5E1)
              ..style = PaintingStyle.stroke,
          );
          _drawText(
            canvas,
            '${(frac * 100).round()}% ($cnt)',
            Offset(cell.center.dx, cell.center.dy - 6),
            size: 9.5,
            color: frac > 0.52 ? Colors.white : const Color(0xFF0F172A),
            weight: FontWeight.w600,
            align: TextAlign.center,
            maxWidth: cellW - 4,
          );
        }
        _drawText(canvas, sub.states[r], Offset(cmRect.left - 6, cmRect.top + (r + 0.5) * cellH - 6), size: 9, align: TextAlign.right, maxWidth: 64);
      }
      for (var c = 0; c < k; c++) {
        _drawText(canvas, sub.states[c], Offset(cmRect.left + (c + 0.5) * cellW, cmRect.bottom + 6), size: 9, align: TextAlign.center, maxWidth: cellW - 4);
      }
      _drawText(canvas, 'Predicted State', Offset(cmRect.center.dx, cmRect.bottom + 24), size: 9.5, color: const Color(0xFF475569), align: TextAlign.center);
    }
  }

  @override
  bool shouldRepaint(MlModelConsensusPainter old) => old.sub != sub;
}

class MlCrossnobisRdmPainter extends CustomPainter {
  MlCrossnobisRdmPainter(this.title, this.states, this.rdm, this.mds);
  final String title;
  final List<String> states;
  final List<List<double>> rdm;
  final List<List<double>> mds;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    _drawText(
      canvas,
      '$title — Crossnobis Dissimilarity RDM & 2D Classical MDS State Space',
      Offset(size.width * 0.5, 10),
      size: 13,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );

    final k = states.length;
    if (k < 2) return;

    final rdmRect = Rect.fromLTRB(86, 46, size.width * 0.48 - 18, size.height - 46);
    _drawText(canvas, 'Crossnobis Distance (d)', Offset(rdmRect.center.dx, 28), size: 11, weight: FontWeight.w600, align: TextAlign.center);

    var maxD = 1e-6;
    for (final row in rdm) {
      for (final v in row) {
        if (v > maxD) maxD = v;
      }
    }

    final cellW = rdmRect.width / k;
    final cellH = rdmRect.height / k;
    for (var r = 0; r < k && r < rdm.length; r++) {
      for (var c = 0; c < k && c < rdm[r].length; c++) {
        final v = rdm[r][c];
        final cell = Rect.fromLTWH(rdmRect.left + c * cellW, rdmRect.top + r * cellH, cellW, cellH);
        canvas.drawRect(cell, Paint()..color = _heatmapColor(v / maxD));
        canvas.drawRect(
          cell,
          Paint()
            ..color = const Color(0xFFCBD5E1)
            ..style = PaintingStyle.stroke,
        );
        _drawText(
          canvas,
          v.toStringAsFixed(2),
          Offset(cell.center.dx, cell.center.dy - 6),
          size: 9.5,
          color: (v / maxD) > 0.6 ? Colors.white : const Color(0xFF0F172A),
          weight: FontWeight.w600,
          align: TextAlign.center,
        );
      }
      _drawText(canvas, states[r], Offset(rdmRect.left - 6, rdmRect.top + (r + 0.5) * cellH - 6), size: 9, align: TextAlign.right, maxWidth: 78);
      _drawText(canvas, states[r], Offset(rdmRect.left + (r + 0.5) * cellW, rdmRect.bottom + 6), size: 9, align: TextAlign.center, maxWidth: cellW - 4);
    }

    final mdsRect = Rect.fromLTRB(size.width * 0.54, 46, size.width - 28, size.height - 46);
    canvas.drawRect(mdsRect, Paint()..color = const Color(0xFFF8FAFC));
    canvas.drawRect(
      mdsRect,
      Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke,
    );
    _drawText(canvas, '2D Classical MDS Embedding', Offset(mdsRect.center.dx, 28), size: 11, weight: FontWeight.w600, align: TextAlign.center);

    if (mds.length == k) {
      var minX = -1e-3, maxX = 1e-3, minY = -1e-3, maxY = 1e-3;
      for (final p in mds) {
        minX = math.min(minX, p[0]);
        maxX = math.max(maxX, p[0]);
        minY = math.min(minY, p[1]);
        maxY = math.max(maxY, p[1]);
      }
      final spanX = math.max(1e-3, (maxX - minX) * 1.35);
      final spanY = math.max(1e-3, (maxY - minY) * 1.35);
      final midX = 0.5 * (minX + maxX);
      final midY = 0.5 * (minY + maxY);

      Offset mapPt(List<double> p) => Offset(
        mdsRect.center.dx + ((p[0] - midX) / spanX) * mdsRect.width,
        mdsRect.center.dy - ((p[1] - midY) / spanY) * mdsRect.height,
      );

      canvas.drawLine(Offset(mdsRect.left, mdsRect.center.dy), Offset(mdsRect.right, mdsRect.center.dy), Paint()..color = const Color(0xFFE2E8F0));
      canvas.drawLine(Offset(mdsRect.center.dx, mdsRect.top), Offset(mdsRect.center.dx, mdsRect.bottom), Paint()..color = const Color(0xFFE2E8F0));

      for (var i = 0; i < k; i++) {
        final pt = mapPt(mds[i]);
        final col = smartStateColor(states[i], i);
        if (i > 0) {
          canvas.drawLine(mapPt(mds[i - 1]), pt, Paint()..color = const Color(0xFF94A3B8)..strokeWidth = 1.2);
        }
        canvas.drawCircle(pt, 7, Paint()..color = col);
        canvas.drawCircle(
          pt,
          7,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
        _drawText(canvas, states[i], Offset(pt.dx + 10, pt.dy - 6), size: 10, weight: FontWeight.bold, color: col);
      }
      _drawText(canvas, 'MDS Dim 1', Offset(mdsRect.center.dx, mdsRect.bottom + 8), size: 9.5, color: const Color(0xFF475569), align: TextAlign.center);
    }
  }

  @override
  bool shouldRepaint(MlCrossnobisRdmPainter old) => old.rdm != rdm || old.states != states;
}

class MlRegionFamilyPainter extends CustomPainter {
  MlRegionFamilyPainter(this.sub);
  final MlSubjectResult sub;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    _drawText(
      canvas,
      '${sub.subId} — Mean |TreeSHAP| Importance (Brain Region × Feature Family)',
      Offset(size.width * 0.5, 10),
      size: 13,
      weight: FontWeight.bold,
      align: TextAlign.center,
    );

    final rows = sub.regionLabels;
    final cols = sub.familyLabels;
    if (rows.isEmpty || cols.isEmpty) return;

    final rect = Rect.fromLTRB(96, 44, size.width - 36, size.height - 44);
    var maxV = 1e-9;
    for (final row in sub.regionFamilyShap) {
      for (final v in row) {
        if (v > maxV) maxV = v;
      }
    }

    final cellW = rect.width / cols.length;
    final cellH = rect.height / rows.length;
    for (var r = 0; r < rows.length; r++) {
      for (var c = 0; c < cols.length; c++) {
        final v = sub.regionFamilyShap[r][c];
        final cell = Rect.fromLTWH(rect.left + c * cellW, rect.top + r * cellH, cellW, cellH);
        canvas.drawRect(cell, Paint()..color = _heatmapColor(v / maxV));
        canvas.drawRect(
          cell,
          Paint()
            ..color = const Color(0xFFCBD5E1)
            ..style = PaintingStyle.stroke,
        );
        _drawText(
          canvas,
          v.toStringAsFixed(4),
          Offset(cell.center.dx, cell.center.dy - 6),
          size: 9.5,
          color: (v / maxV) > 0.6 ? Colors.white : const Color(0xFF0F172A),
          weight: FontWeight.w600,
          align: TextAlign.center,
        );
      }
      _drawText(canvas, rows[r], Offset(rect.left - 8, rect.top + (r + 0.5) * cellH - 6), size: 10, align: TextAlign.right);
    }
    for (var c = 0; c < cols.length; c++) {
      _drawText(canvas, cols[c], Offset(rect.left + (c + 0.5) * cellW, rect.bottom + 8), size: 9.5, align: TextAlign.center, maxWidth: cellW - 4);
    }
  }

  @override
  bool shouldRepaint(MlRegionFamilyPainter old) => old.sub != sub;
}

List<({String stateA, String stateB, String label})> _defaultPolarSpokes(
  List<MlSubjectResult> subjects,
  List<String> allStates,
) {
  final pairSet = <String, ({String stateA, String stateB, double maxD})>{};
  for (final s in subjects) {
    for (final p in s.pairwise) {
      final k = '${p.stateA}__vs__${p.stateB}';
      final cur = pairSet[k];
      final d = p.crossnobisD.abs();
      if (cur == null || d > cur.maxD) {
        pairSet[k] = (stateA: p.stateA, stateB: p.stateB, maxD: d);
      }
    }
  }
  if (pairSet.isEmpty && allStates.length >= 2) {
    for (var i = 0; i < allStates.length; i++) {
      for (var j = i + 1; j < allStates.length; j++) {
        pairSet['${allStates[i]}__vs__${allStates[j]}'] = (stateA: allStates[i], stateB: allStates[j], maxD: 0.0);
      }
    }
  }
  final ordered = pairSet.values.toList();
  return [
    for (final e in ordered.take(12))
      (stateA: e.stateA, stateB: e.stateB, label: '${e.stateA}\nvs ${e.stateB}'),
  ];
}

Future<List<String>> exportMlChartsToPng(MlShapResult res, String outputDir) async {
  Directory(outputDir).createSync(recursive: true);
  final outPaths = <String>[];

  Future<void> savePainter(CustomPainter painter, Size logicalSize, String filename) async {
    const scale = 2.0;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(
      rec,
      Rect.fromLTWH(0, 0, logicalSize.width * scale, logicalSize.height * scale),
    );
    canvas.scale(scale, scale);
    painter.paint(canvas, logicalSize);
    final pic = rec.endRecording();
    final img = await pic.toImage((logicalSize.width * scale).round(), (logicalSize.height * scale).round());
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    if (bd != null) {
      final path = '$outputDir${Platform.pathSeparator}$filename';
      await File(path).writeAsBytes(bd.buffer.asUint8List());
      outPaths.add(path);
    }
    img.dispose();
    pic.dispose();
  }

  for (final sub in res.subjects) {
    final safeSub = sub.subId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    await savePainter(MlModelConsensusPainter(sub), const Size(980, 480), '${safeSub}_01_model_consensus.png');

    final stateMap = <String, List<MlFeatureSignature>>{
      for (final st in sub.states) st: (sub.topSignaturesByState[st] ?? const []).take(12).toList(),
    };
    final stCols = sub.states.length == 1 ? 1 : (sub.states.length <= 4 ? 2 : 3);
    final stH = MlStateShapGridPainter.computeHeight(12, sub.states.length, stCols);
    await savePainter(
      MlStateShapGridPainter(
        title: '${sub.subId} — Top 12 State-Defining Features (Out-of-Sample RF TreeSHAP)',
        states: sub.states,
        signaturesByState: stateMap,
        presentFamilies: sub.familyLabels,
      ),
      Size(stCols * 420.0, stH),
      '${safeSub}_02_state_defining_shap_grid.png',
    );

    if (sub.pairwise.isNotEmpty) {
      final sortedPairs = [...sub.pairwise]..sort((a, b) => b.crossnobisD.compareTo(a.crossnobisD));
      final topPanels = <({String stateA, String stateB, List<MlFeatureSignature> sigs})>[
        for (final p in sortedPairs.take(4))
          (
            stateA: p.stateA,
            stateB: p.stateB,
            sigs: getPairwiseSignatures(sub, p.stateA, p.stateB).take(12).toList(),
          ),
      ];
      final prH = MlPairwiseTransitionsPainter.computeHeight(12, topPanels.length, topPanels.length == 1 ? 1 : 2);
      await savePainter(
        MlPairwiseTransitionsPainter(
          title: '${sub.subId} — Key State Transition Markers',
          panels: topPanels,
          presentFamilies: sub.familyLabels,
        ),
        const Size(1180, 740).width > 0 ? Size(1180, prH) : const Size(1180, 700),
        '${safeSub}_03_key_transition_markers.png',
      );
    }

    await savePainter(
      MlCrossnobisRdmPainter(sub.subId, sub.states, sub.rdmMatrix, sub.mdsCoords),
      const Size(980, 480),
      '${safeSub}_04_crossnobis_rdm.png',
    );
    await savePainter(MlRegionFamilyPainter(sub), const Size(820, 440), '${safeSub}_05_region_family.png');
  }

  // Cross-subject or single-subject Common-Scale 2D MDS & Polar Impact PNGs
  final mdsPanels = <MdsSubjectPanelData>[
    for (final s in res.subjects)
      (
        title: s.subId,
        states: s.states,
        rdm: s.rdmMatrix,
        mds: s.mdsCoords,
        r2: s.mdsR2,
        stress1: s.mdsStress1,
      ),
    if (res.subjects.length >= 2)
      (
        title: 'Group Average',
        states: res.states,
        rdm: res.groupRdm,
        mds: res.groupMdsCoords,
        r2: res.groupMdsR2,
        stress1: res.groupMdsStress1,
      ),
  ];
  final mdsCols = mdsPanels.length == 1 ? 1 : (mdsPanels.length <= 4 ? 2 : 3);
  await savePainter(
    MlCommonScaleMdsPainter(panels: mdsPanels, allStates: res.states),
    Size(mdsCols * 380.0, MlCommonScaleMdsPainter.computeHeight(mdsPanels.length, mdsCols)),
    'CommonScale_2D_Crossnobis_MDS.png',
  );

  final spokes = _defaultPolarSpokes(res.subjects, res.states);
  if (spokes.length >= 3) {
    await savePainter(
      MlPolarImpactPainter(subjects: res.subjects, spokes: spokes),
      Size(res.subjects.length == 1 ? 760.0 : 1280.0, MlPolarImpactPainter.computeHeight(res.subjects.length)),
      'Concentric_Polar_Impact_Profiles.png',
    );
  }

  return outPaths;
}

class MlShapResultsViewer extends StatefulWidget {
  const MlShapResultsViewer({super.key, required this.result, this.compact = false});

  final MlShapResult result;
  final bool compact;

  @override
  State<MlShapResultsViewer> createState() => _MlShapResultsViewerState();
}

enum _TableSortField { absShap, signedShap, absHedgesG, pValue, name }

class _MlShapResultsViewerState extends State<MlShapResultsViewer> {
  // 0=StateSHAP, 1=KeyTransitions, 2=2D MDS, 3=PolarImpact, 4=AllFeaturesTable, 5=RDM, 6=Consensus, 7=RegionFamily
  int _chartIdx = 0;
  int _subIdx = 0;
  double _zoom = 1.0;

  // Shared filters across State SHAP, Key Transitions, and All-Features Explorer
  int _topN = 12; // 12, 20, 30, 50, 0 (All)
  String _windowFilter = 'All';
  String _familyFilter = 'All';
  String _regionFilter = 'All';
  String _searchText = '';
  final TextEditingController _searchCtrl = TextEditingController();

  // State Features controls
  String _selectedStateFilter = '__ALL__';

  // Key Transitions controls
  String _pairPreset = 'top4'; // top4 | top6 | all | custom
  final Set<String> _selectedPairKeys = <String>{};
  final Set<String> _flippedPairKeys = <String>{};

  // MDS / Polar controls
  bool _includeGroupMeanMds = true;
  bool _polarShowValues = true;
  int _polarMaxSpokes = 10;

  // All-Features Explorer controls
  String _tableScope = 'state'; // state | pairwise
  String? _tableTargetState;
  String? _tablePairKey;
  bool _tableFlipPair = false;
  bool _tableFdrOnly = false;
  _TableSortField _tableSort = _TableSortField.absShap;

  bool _exportingPng = false;
  String? _exportMsg;
  final ScrollController _plotVScroll = ScrollController();
  final ScrollController _plotHScroll = ScrollController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    _plotVScroll.dispose();
    _plotHScroll.dispose();
    super.dispose();
  }

  List<String> _allPairKeys(MlSubjectResult sub) {
    final sorted = [...sub.pairwise]..sort((a, b) => b.crossnobisD.compareTo(a.crossnobisD));
    return [for (final p in sorted) '${p.stateA}__vs__${p.stateB}'];
  }

  static final RegExp _winTagRe = RegExp(r'\[([^\]]+)\]\s*$');

  String _windowTagOf(String feat) => _winTagRe.firstMatch(feat)?.group(1) ?? '';

  List<String> _windowChoices(MlSubjectResult sub) {
    final found = <String>{};
    for (final list in sub.topSignaturesByState.values) {
      for (final s in list) {
        final w = _windowTagOf(s.feature);
        if (w.isNotEmpty) found.add(w);
      }
    }
    final sorted = found.toList()
      ..sort((a, b) {
        final na = double.tryParse(a.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0.0;
        final nb = double.tryParse(b.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0.0;
        return na.compareTo(nb);
      });
    return ['All', ...sorted];
  }

  List<MlFeatureSignature> _filterAndSlice(
    List<MlFeatureSignature> input, {
    required bool applyTopN,
  }) {
    final q = _searchText.trim().toLowerCase();
    final filtered = <MlFeatureSignature>[
      for (final s in input)
        if ((_windowFilter == 'All' || _windowTagOf(s.feature) == _windowFilter) &&
            (_familyFilter == 'All' || s.family == _familyFilter) &&
            (_regionFilter == 'All' || s.region == _regionFilter) &&
            (q.isEmpty ||
                s.feature.toLowerCase().contains(q) ||
                s.region.toLowerCase().contains(q) ||
                s.family.toLowerCase().contains(q)))
          s,
    ];
    if (applyTopN && _topN > 0 && filtered.length > _topN) {
      return filtered.sublist(0, _topN);
    }
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final res = widget.result;
    if (res.subjects.isEmpty) {
      return const Center(child: Text('No subject results available.'));
    }

    final safeSubIdx = _chartIdx == 5 && res.subjects.length >= 2
        ? _subIdx.clamp(0, res.subjects.length)
        : _subIdx.clamp(0, res.subjects.length - 1);
    final sub = res.subjects[safeSubIdx.clamp(0, res.subjects.length - 1)];

    final topNChoices = <int>[12, 20, 30, 50, 0];
    final winChoices = _windowChoices(sub);
    final famChoices = <String>[
      'All',
      for (final f in kFamilyOrder)
        if (sub.familyLabels.contains(f)) f,
      for (final f in sub.familyLabels)
        if (!kFamilyOrder.contains(f)) f,
    ];
    final regChoices = <String>[
      'All',
      ...sub.regionLabels,
    ];
    if (_windowFilter != 'All' && !winChoices.contains(_windowFilter)) {
      _windowFilter = 'All';
    }
    if (_familyFilter != 'All' && !famChoices.contains(_familyFilter)) {
      _familyFilter = 'All';
    }
    if (_regionFilter != 'All' && !regChoices.contains(_regionFilter)) {
      _regionFilter = 'All';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1: Chart tabs + Subject selector + Zoom + Export
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final tab in const [
                (0, 'State Features (SHAP)'),
                (1, 'Key Transitions'),
                (2, '2D Metric MDS'),
                (3, 'Polar Impact'),
                (4, 'All Features (${0})'),
                (5, 'Crossnobis RDM & MDS'),
                (6, 'Consensus & Confusion'),
                (7, 'Region × Family'),
              ]) ...[
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    tab.$1 == 4 ? 'All Features (${sub.nFeatures})' : tab.$2,
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: _chartIdx == tab.$1,
                  onSelected: (_) => setState(() => _chartIdx = tab.$1),
                ),
                const SizedBox(width: 5),
              ],
              if (res.subjects.length > 1 && _chartIdx != 2 && _chartIdx != 3) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 155,
                  child: DropdownButtonFormField<int>(
                    key: ValueKey('res_sub_${safeSubIdx}_${res.subjects.length}_${_chartIdx == 5}'),
                    initialValue: safeSubIdx,
                    isDense: true,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Subject',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                    items: [
                      for (var i = 0; i < res.subjects.length; i++)
                        DropdownMenuItem(
                          value: i,
                          child: Text(res.subjects[i].subId, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
                        ),
                      if (_chartIdx == 5)
                        DropdownMenuItem(
                          value: res.subjects.length,
                          child: const Text('Group Average', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11)),
                        ),
                    ],
                    onChanged: (v) => setState(() => _subIdx = v ?? 0),
                  ),
                ),
              ],
              if (_chartIdx != 4) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 96,
                  child: DropdownButtonFormField<double>(
                    key: ValueKey('res_zoom_$_zoom'),
                    initialValue: _zoom,
                    isDense: true,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Zoom',
                      border: OutlineInputBorder(),
                      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                    items: const [
                      DropdownMenuItem(value: 1.0, child: Text('Fit W', style: TextStyle(fontSize: 11))),
                      DropdownMenuItem(value: 1.25, child: Text('125%', style: TextStyle(fontSize: 11))),
                      DropdownMenuItem(value: 1.5, child: Text('150%', style: TextStyle(fontSize: 11))),
                      DropdownMenuItem(value: 2.0, child: Text('200%', style: TextStyle(fontSize: 11))),
                    ],
                    onChanged: (v) => setState(() => _zoom = v ?? 1.0),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _exportingPng
                    ? null
                    : () async {
                        setState(() => _exportingPng = true);
                        try {
                          final pngs = await exportMlChartsToPng(res, res.outputDir);
                          if (!mounted) return;
                          setState(() {
                            _exportingPng = false;
                            _exportMsg = 'Saved ${pngs.length} PNGs → ${res.outputDir}';
                          });
                        } catch (e) {
                          if (!mounted) return;
                          setState(() {
                            _exportingPng = false;
                            _exportMsg = 'PNG export error: $e';
                          });
                        }
                      },
                icon: _exportingPng
                    ? const SizedBox(width: 13, height: 13, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.image_outlined, size: 14),
                label: Text(_exportingPng ? 'Exporting…' : 'Export PNGs', style: const TextStyle(fontSize: 11)),
              ),
              if (_exportMsg != null) ...[
                const SizedBox(width: 8),
                Text(_exportMsg!, style: TextStyle(fontSize: 10, color: CcsTheme.resolve(CcsTheme.accentGreen))),
              ],
            ],
          ),
        ),
        const SizedBox(height: 5),

        // Row 2: Compact Model Summary Strip (replaces 260px side column so plots get full width)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: CcsTheme.resolve(CcsTheme.surface, background: true),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: CcsTheme.resolve(CcsTheme.border, border: true)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Text(
                  '${sub.subId} • ${sub.nEpochs} epochs • ${sub.nFeatures} features • ${res.elapsedS.toStringAsFixed(1)}s',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: CcsTheme.resolve(CcsTheme.text)),
                ),
                const SizedBox(width: 10),
                for (final m in sub.models) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: CcsTheme.resolve(CcsTheme.accentPurple.withValues(alpha: 0.14)),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: CcsTheme.resolve(CcsTheme.accentPurple.withValues(alpha: 0.35))),
                    ),
                    child: Text(
                      '${m.model}: BalAcc ${(m.balancedAccuracy * 100).toStringAsFixed(1)}% · AUC ${m.macroOvrAuc.toStringAsFixed(2)}'
                      '${m.blockPermP != null ? ' · p=${m.blockPermP!.toStringAsFixed(3)}' : ''}',
                      style: TextStyle(fontSize: 10, color: CcsTheme.resolve(CcsTheme.text)),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
        ),

        // Row 3: Contextual Filter Bar
        if (_chartIdx == 0 || _chartIdx == 1 || _chartIdx == 2 || _chartIdx == 3) ...[
          const SizedBox(height: 5),
          _buildContextFilterBar(
            sub,
            res,
            topNChoices: topNChoices,
            winChoices: winChoices,
            famChoices: famChoices,
            regChoices: regChoices,
          ),
        ],

        const SizedBox(height: 6),

        // Main Body: Either All-Features Table or Generous Scrollable Chart Canvas
        Expanded(
          child: _chartIdx == 4
              ? _buildAllFeaturesExplorer(sub, winChoices, famChoices, regChoices)
              : _buildScrollableChart(sub, res),
        ),
      ],
    );
  }

  Widget _buildContextFilterBar(
    MlSubjectResult sub,
    MlShapResult res, {
    required List<int> topNChoices,
    required List<String> winChoices,
    required List<String> famChoices,
    required List<String> regChoices,
  }) {
    if (_chartIdx == 2) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (res.subjects.length >= 2)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: _includeGroupMeanMds,
                    visualDensity: VisualDensity.compact,
                    onChanged: (v) => setState(() => _includeGroupMeanMds = v ?? true),
                  ),
                  const Text('Include Group Average panel', style: TextStyle(fontSize: 11)),
                  const SizedBox(width: 12),
                ],
              ),
            Text(
              'Common-scale 2D Crossnobis MDS across ${res.subjects.length} subject(s) — shared units allow direct amplitude comparison.',
              style: TextStyle(fontSize: 10.5, color: CcsTheme.resolve(CcsTheme.textMuted)),
            ),
          ],
        ),
      );
    }

    if (_chartIdx == 3) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            SizedBox(
              width: 135,
              child: DropdownButtonFormField<int>(
                key: ValueKey('pol_spokes_$_polarMaxSpokes'),
                initialValue: _polarMaxSpokes,
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Spokes', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                items: const [
                  DropdownMenuItem(value: 6, child: Text('Top 6 pairs', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 10, child: Text('Top 10 pairs', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 15, child: Text('All (up to 15)', style: TextStyle(fontSize: 11))),
                ],
                onChanged: (v) => setState(() => _polarMaxSpokes = v ?? 10),
              ),
            ),
            const SizedBox(width: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: _polarShowValues,
                  visualDensity: VisualDensity.compact,
                  onChanged: (v) => setState(() => _polarShowValues = v ?? true),
                ),
                const Text('Show exact Crossnobis D values (single subject)', style: TextStyle(fontSize: 11)),
              ],
            ),
          ],
        ),
      );
    }

    final allPairKeys = _allPairKeys(sub);
    if (_selectedPairKeys.isEmpty && allPairKeys.isNotEmpty) {
      _selectedPairKeys.addAll(allPairKeys.take(4));
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          SizedBox(
            width: 118,
            child: DropdownButtonFormField<int>(
              key: ValueKey('f_topn_${_topN}_${sub.nFeatures}'),
              initialValue: topNChoices.contains(_topN) ? _topN : 12,
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Show Features', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
              items: [
                for (final n in topNChoices)
                  DropdownMenuItem(
                    value: n,
                    child: Text(n == 0 ? 'All (${sub.nFeatures})' : 'Top $n', style: const TextStyle(fontSize: 11)),
                  ),
              ],
              onChanged: (v) => setState(() => _topN = v ?? 12),
            ),
          ),
          if (winChoices.length > 2) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 112,
              child: DropdownButtonFormField<String>(
                key: ValueKey('f_win_${_windowFilter}_${winChoices.length}'),
                initialValue: _windowFilter,
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Window', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                items: [
                  for (final w in winChoices)
                    DropdownMenuItem(value: w, child: Text(w == 'All' ? 'All windows' : w, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
                ],
                onChanged: (v) => setState(() => _windowFilter = v ?? 'All'),
              ),
            ),
          ],
          const SizedBox(width: 6),
          SizedBox(
            width: 145,
            child: DropdownButtonFormField<String>(
              key: ValueKey('f_fam_$_familyFilter'),
              initialValue: _familyFilter,
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Family', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
              items: [
                for (final f in famChoices)
                  DropdownMenuItem(value: f, child: Text(f, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
              ],
              onChanged: (v) => setState(() => _familyFilter = v ?? 'All'),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 120,
            child: DropdownButtonFormField<String>(
              key: ValueKey('f_reg_$_regionFilter'),
              initialValue: _regionFilter,
              isDense: true,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Region', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
              items: [
                for (final r in regChoices)
                  DropdownMenuItem(value: r, child: Text(r, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
              ],
              onChanged: (v) => setState(() => _regionFilter = v ?? 'All'),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 155,
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _searchText = v),
              style: const TextStyle(fontSize: 11),
              decoration: InputDecoration(
                labelText: 'Search feature…',
                isDense: true,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                suffixIcon: _searchText.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 13),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _searchText = '');
                        },
                      )
                    : null,
              ),
            ),
          ),
          if (_chartIdx == 0 && sub.states.isNotEmpty) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 145,
              child: DropdownButtonFormField<String>(
                key: ValueKey('f_state_${_selectedStateFilter}_${sub.subId}'),
                initialValue: (_selectedStateFilter == '__ALL__' || sub.states.contains(_selectedStateFilter))
                    ? _selectedStateFilter
                    : '__ALL__',
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'States shown', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                items: [
                  DropdownMenuItem(value: '__ALL__', child: Text('All States (${sub.states.length})', style: const TextStyle(fontSize: 11))),
                  for (final st in sub.states)
                    DropdownMenuItem(value: st, child: Text(st, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
                ],
                onChanged: (v) => setState(() => _selectedStateFilter = v ?? '__ALL__'),
              ),
            ),
          ],
          if (_chartIdx == 1 && allPairKeys.isNotEmpty) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 120,
              child: DropdownButtonFormField<String>(
                key: ValueKey('f_pr_preset_$_pairPreset'),
                initialValue: _pairPreset,
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Contrasts', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                items: [
                  const DropdownMenuItem(value: 'top4', child: Text('Top 4 pairs', style: TextStyle(fontSize: 11))),
                  const DropdownMenuItem(value: 'top6', child: Text('Top 6 pairs', style: TextStyle(fontSize: 11))),
                  DropdownMenuItem(value: 'all', child: Text('All (${allPairKeys.length})', style: const TextStyle(fontSize: 11))),
                  const DropdownMenuItem(value: 'custom', child: Text('Custom picks', style: TextStyle(fontSize: 11))),
                ],
                onChanged: (v) {
                  setState(() {
                    _pairPreset = v ?? 'top4';
                    if (_pairPreset == 'top4') {
                      _selectedPairKeys
                        ..clear()
                        ..addAll(allPairKeys.take(4));
                    } else if (_pairPreset == 'top6') {
                      _selectedPairKeys
                        ..clear()
                        ..addAll(allPairKeys.take(6));
                    } else if (_pairPreset == 'all') {
                      _selectedPairKeys
                        ..clear()
                        ..addAll(allPairKeys);
                    }
                  });
                },
              ),
            ),
            const SizedBox(width: 6),
            for (final k in allPairKeys) ...[
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  _flippedPairKeys.contains(k)
                      ? k.split('__vs__').reversed.join(' vs ')
                      : k.replaceAll('__vs__', ' vs '),
                  style: const TextStyle(fontSize: 10),
                ),
                selected: _selectedPairKeys.contains(k),
                onSelected: (sel) {
                  setState(() {
                    _pairPreset = 'custom';
                    if (sel) {
                      _selectedPairKeys.add(k);
                    } else {
                      _selectedPairKeys.remove(k);
                    }
                  });
                },
              ),
              IconButton(
                tooltip: 'Flip contrast direction (A ↔ B)',
                iconSize: 14,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                icon: const Icon(Icons.swap_horiz),
                onPressed: () {
                  setState(() {
                    if (_flippedPairKeys.contains(k)) {
                      _flippedPairKeys.remove(k);
                    } else {
                      _flippedPairKeys.add(k);
                    }
                  });
                },
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildScrollableChart(MlSubjectResult sub, MlShapResult res) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availW = math.max(360.0, constraints.maxWidth - 20.0);
        late CustomPainter painter;
        late Size logicalSize;

        switch (_chartIdx) {
          case 0:
            final statesToShow = _selectedStateFilter == '__ALL__' || !sub.states.contains(_selectedStateFilter)
                ? sub.states
                : [_selectedStateFilter];
            final filteredMap = <String, List<MlFeatureSignature>>{};
            var maxRows = 12;
            for (final st in statesToShow) {
              final list = _filterAndSlice(sub.topSignaturesByState[st] ?? const [], applyTopN: true);
              filteredMap[st] = list;
              maxRows = math.max(maxRows, list.length);
            }
            final cols = statesToShow.length == 1 ? 1 : (statesToShow.length <= 4 ? 2 : 3);
            final minW = cols * 420.0;
            final w = math.max(availW, minW) * _zoom;
            final h = MlStateShapGridPainter.computeHeight(maxRows, statesToShow.length, cols);
            painter = MlStateShapGridPainter(
              title: '${sub.subId} — ${_topN == 0 ? "All Filtered" : "Top $_topN"} State-Defining Features (Out-of-Sample RF TreeSHAP)',
              states: statesToShow,
              signaturesByState: filteredMap,
              presentFamilies: sub.familyLabels,
            );
            logicalSize = Size(w, h);
          case 1:
            final allPairKeys = _allPairKeys(sub);
            final activeKeys = _pairPreset == 'all'
                ? allPairKeys
                : (_pairPreset == 'top4'
                    ? allPairKeys.take(4).toList()
                    : (_pairPreset == 'top6'
                        ? allPairKeys.take(6).toList()
                        : [
                            for (final k in allPairKeys)
                              if (_selectedPairKeys.contains(k)) k,
                          ]));
            final panels = <({String stateA, String stateB, List<MlFeatureSignature> sigs})>[];
            var maxRows = 12;
            for (final key in activeKeys) {
              final parts = key.split('__vs__');
              if (parts.length != 2) continue;
              final flipped = _flippedPairKeys.contains(key);
              final sA = flipped ? parts[1] : parts[0];
              final sB = flipped ? parts[0] : parts[1];
              final list = _filterAndSlice(getPairwiseSignatures(sub, sA, sB), applyTopN: true);
              maxRows = math.max(maxRows, list.length);
              panels.add((stateA: sA, stateB: sB, sigs: list));
            }
            final cols = panels.length <= 1 ? 1 : 2;
            final w = math.max(availW, cols * 500.0) * _zoom;
            final h = MlPairwiseTransitionsPainter.computeHeight(maxRows, panels.length, cols);
            painter = MlPairwiseTransitionsPainter(
              title: '${sub.subId} — Key State Transition Markers (${_topN == 0 ? "All" : "Top $_topN"})',
              panels: panels,
              presentFamilies: sub.familyLabels,
            );
            logicalSize = Size(w, h);
          case 2:
            final mdsPanels = <MdsSubjectPanelData>[
              for (final s in res.subjects)
                (
                  title: s.subId,
                  states: s.states,
                  rdm: s.rdmMatrix,
                  mds: s.mdsCoords,
                  r2: s.mdsR2,
                  stress1: s.mdsStress1,
                ),
              if (res.subjects.length >= 2 && _includeGroupMeanMds)
                (
                  title: 'Group Average',
                  states: res.states,
                  rdm: res.groupRdm,
                  mds: res.groupMdsCoords,
                  r2: res.groupMdsR2,
                  stress1: res.groupMdsStress1,
                ),
            ];
            final cols = mdsPanels.length == 1 ? 1 : (mdsPanels.length <= 4 ? 2 : 3);
            final w = math.max(availW, cols == 1 ? 640.0 : cols * 360.0) * _zoom;
            final h = MlCommonScaleMdsPainter.computeHeight(mdsPanels.length, cols);
            painter = MlCommonScaleMdsPainter(panels: mdsPanels, allStates: res.states);
            logicalSize = Size(w, h);
          case 3:
            final rawSpokes = _defaultPolarSpokes(res.subjects, res.states);
            final spokes = rawSpokes.take(_polarMaxSpokes).toList();
            final w = math.max(availW, res.subjects.length == 1 ? 680.0 : 1120.0) * _zoom;
            final h = MlPolarImpactPainter.computeHeight(res.subjects.length);
            painter = MlPolarImpactPainter(
              subjects: res.subjects,
              spokes: spokes,
              showValues: _polarShowValues,
            );
            logicalSize = Size(w, h);
          case 5:
            final useGroup = res.subjects.length >= 2 && _subIdx >= res.subjects.length;
            painter = useGroup
                ? MlCrossnobisRdmPainter('Group Average', res.states, res.groupRdm, res.groupMdsCoords)
                : MlCrossnobisRdmPainter(sub.subId, sub.states, sub.rdmMatrix, sub.mdsCoords);
            logicalSize = Size(math.max(availW, 920.0) * _zoom, 480.0 * _zoom);
          case 6:
            painter = MlModelConsensusPainter(sub);
            logicalSize = Size(math.max(availW, 940.0) * _zoom, 480.0 * _zoom);
          default:
            painter = MlRegionFamilyPainter(sub);
            logicalSize = Size(math.max(availW, 780.0) * _zoom, 420.0 * _zoom);
        }

        return Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.grey.shade300),
          ),
          child: Scrollbar(
            controller: _plotVScroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _plotVScroll,
              scrollDirection: Axis.vertical,
              child: SingleChildScrollView(
                controller: _plotHScroll,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: logicalSize.width,
                  height: logicalSize.height,
                  child: CustomPaint(size: logicalSize, painter: painter),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildAllFeaturesExplorer(
    MlSubjectResult sub,
    List<String> winChoices,
    List<String> famChoices,
    List<String> regChoices,
  ) {
    final allPairs = _allPairKeys(sub);
    final activeState = (_tableTargetState != null && sub.states.contains(_tableTargetState))
        ? _tableTargetState!
        : (sub.states.isNotEmpty ? sub.states.first : '');
    final activePair = (_tablePairKey != null && allPairs.contains(_tablePairKey))
        ? _tablePairKey!
        : (allPairs.isNotEmpty ? allPairs.first : '');

    late List<MlFeatureSignature> baseList;
    if (_tableScope == 'pairwise' && activePair.contains('__vs__')) {
      final parts = activePair.split('__vs__');
      final sA = _tableFlipPair ? parts[1] : parts[0];
      final sB = _tableFlipPair ? parts[0] : parts[1];
      baseList = getPairwiseSignatures(sub, sA, sB);
    } else {
      baseList = sub.topSignaturesByState[activeState] ?? const [];
    }

    var rows = _filterAndSlice(baseList, applyTopN: false);
    if (_tableFdrOnly) {
      rows = [for (final s in rows) if (s.qValue <= 0.05) s];
    }
    rows.sort((a, b) {
      switch (_tableSort) {
        case _TableSortField.absShap:
          return b.absShap.compareTo(a.absShap);
        case _TableSortField.signedShap:
          return b.signedShap.compareTo(a.signedShap);
        case _TableSortField.absHedgesG:
          return b.hedgesG.abs().compareTo(a.hedgesG.abs());
        case _TableSortField.pValue:
          return a.pValue.compareTo(b.pValue);
        case _TableSortField.name:
          return a.feature.compareTo(b.feature);
      }
    });

    var maxAbsShap = 1e-6;
    for (final s in rows) {
      maxAbsShap = math.max(maxAbsShap, s.signedShap.abs());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'state', label: Text('State vs Rest', style: TextStyle(fontSize: 11))),
                  ButtonSegment(value: 'pairwise', label: Text('Pairwise Transition', style: TextStyle(fontSize: 11))),
                ],
                selected: {_tableScope},
                onSelectionChanged: (v) => setState(() => _tableScope = v.first),
              ),
              const SizedBox(width: 8),
              if (_tableScope == 'state' && sub.states.isNotEmpty)
                SizedBox(
                  width: 145,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('tbl_st_${activeState}_${sub.subId}'),
                    initialValue: activeState,
                    isDense: true,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Target State', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                    items: [
                      for (final st in sub.states)
                        DropdownMenuItem(value: st, child: Text(st, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
                    ],
                    onChanged: (v) => setState(() => _tableTargetState = v),
                  ),
                ),
              if (_tableScope == 'pairwise' && allPairs.isNotEmpty) ...[
                SizedBox(
                  width: 195,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('tbl_pr_${activePair}_$_tableFlipPair'),
                    initialValue: activePair,
                    isDense: true,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Contrast', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                    items: [
                      for (final k in allPairs)
                        DropdownMenuItem(
                          value: k,
                          child: Text(
                            _tableFlipPair ? k.split('__vs__').reversed.join(' vs ') : k.replaceAll('__vs__', ' vs '),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() => _tablePairKey = v),
                  ),
                ),
                IconButton(
                  tooltip: 'Flip contrast direction',
                  icon: const Icon(Icons.swap_horiz, size: 17),
                  onPressed: () => setState(() => _tableFlipPair = !_tableFlipPair),
                ),
              ],
              if (winChoices.length > 2) ...[
                const SizedBox(width: 6),
                SizedBox(
                  width: 112,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('tbl_win_${_windowFilter}_${winChoices.length}'),
                    initialValue: _windowFilter,
                    isDense: true,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Window', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                    items: [
                      for (final w in winChoices)
                        DropdownMenuItem(value: w, child: Text(w == 'All' ? 'All windows' : w, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))),
                    ],
                    onChanged: (v) => setState(() => _windowFilter = v ?? 'All'),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              SizedBox(
                width: 140,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('tbl_fam_$_familyFilter'),
                  initialValue: _familyFilter,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Family', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                  items: [for (final f in famChoices) DropdownMenuItem(value: f, child: Text(f, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)))],
                  onChanged: (v) => setState(() => _familyFilter = v ?? 'All'),
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 115,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('tbl_reg_$_regionFilter'),
                  initialValue: _regionFilter,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Region', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                  items: [for (final r in regChoices) DropdownMenuItem(value: r, child: Text(r, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)))],
                  onChanged: (v) => setState(() => _regionFilter = v ?? 'All'),
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 155,
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _searchText = v),
                  style: const TextStyle(fontSize: 11),
                  decoration: const InputDecoration(labelText: 'Search feature…', isDense: true, border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 7)),
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 125,
                child: DropdownButtonFormField<_TableSortField>(
                  key: ValueKey('tbl_sort_$_tableSort'),
                  initialValue: _tableSort,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Sort by', border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                  items: const [
                    DropdownMenuItem(value: _TableSortField.absShap, child: Text('|SHAP|', style: TextStyle(fontSize: 11))),
                    DropdownMenuItem(value: _TableSortField.signedShap, child: Text('Signed SHAP', style: TextStyle(fontSize: 11))),
                    DropdownMenuItem(value: _TableSortField.absHedgesG, child: Text("|Hedges' g|", style: TextStyle(fontSize: 11))),
                    DropdownMenuItem(value: _TableSortField.pValue, child: Text('p-value', style: TextStyle(fontSize: 11))),
                    DropdownMenuItem(value: _TableSortField.name, child: Text('Name (A-Z)', style: TextStyle(fontSize: 11))),
                  ],
                  onChanged: (v) => setState(() => _tableSort = v ?? _TableSortField.absShap),
                ),
              ),
              const SizedBox(width: 6),
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('FDR q ≤ 0.05', style: TextStyle(fontSize: 10.5)),
                selected: _tableFdrOnly,
                onSelected: (v) => setState(() => _tableFdrOnly = v),
              ),
              const SizedBox(width: 10),
              Text(
                'Showing ${rows.length} of ${baseList.length} features',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: CcsTheme.resolve(CcsTheme.accentCyan)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: CcsTheme.resolve(CcsTheme.panel, background: true),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: CcsTheme.resolve(CcsTheme.border, border: true)),
            ),
            child: Column(
              children: [
                // Header Row
                Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: CcsTheme.resolve(CcsTheme.panelAlt, background: true),
                    border: Border(bottom: BorderSide(color: CcsTheme.resolve(CcsTheme.border, border: true))),
                  ),
                  child: Row(
                    children: const [
                      SizedBox(width: 38, child: Text('#', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      Expanded(flex: 3, child: Text('Feature', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      SizedBox(width: 82, child: Text('Region', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      SizedBox(width: 124, child: Text('Family', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      SizedBox(width: 175, child: Text('Signed Mean |SHAP|', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      SizedBox(width: 72, child: Text('|SHAP|', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      SizedBox(width: 72, child: Text("Hedges' g", textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                      SizedBox(width: 68, child: Text('FDR q', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                    ],
                  ),
                ),
                Expanded(
                  child: rows.isEmpty
                      ? Center(
                          child: Text(
                            'No features match current filters.',
                            style: TextStyle(fontSize: 11, color: CcsTheme.resolve(CcsTheme.textMuted)),
                          ),
                        )
                      : ListView.separated(
                          itemCount: rows.length,
                          separatorBuilder: (_, _) => Divider(height: 1, color: CcsTheme.resolve(CcsTheme.border, border: true)),
                          itemBuilder: (context, idx) {
                            final s = rows[idx];
                            final fCol = familyColor(s.family);
                            final rCol = _kRegionColors[s.region] ?? const Color(0xFF64748B);
                            final normSigned = (s.signedShap / maxAbsShap).clamp(-1.0, 1.0);
                            return Container(
                              height: 30,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 38,
                                    child: Text('${idx + 1}', style: TextStyle(fontSize: 10.5, color: CcsTheme.resolve(CcsTheme.textMuted))),
                                  ),
                                  Expanded(
                                    flex: 3,
                                    child: Text(s.feature, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500)),
                                  ),
                                  SizedBox(
                                    width: 82,
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: rCol.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(s.region, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: rCol, fontWeight: FontWeight.w600)),
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 124,
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: fCol.withValues(alpha: 0.22),
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: fCol.withValues(alpha: 0.7)),
                                        ),
                                        child: Text(s.family, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w600)),
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 175,
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: CustomPaint(
                                            size: const Size(95, 14),
                                            painter: _MiniSignedBarPainter(normSigned, fCol),
                                          ),
                                        ),
                                        SizedBox(
                                          width: 66,
                                          child: Text(
                                            '${s.signedShap >= 0 ? '+' : ''}${s.signedShap.toStringAsFixed(4)}',
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(fontSize: 10, fontFamily: 'monospace'),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  SizedBox(
                                    width: 72,
                                    child: Text(s.absShap.toStringAsFixed(4), textAlign: TextAlign.right, style: const TextStyle(fontSize: 10, fontFamily: 'monospace')),
                                  ),
                                  SizedBox(
                                    width: 72,
                                    child: Text(
                                      '${s.hedgesG >= 0 ? '+' : ''}${s.hedgesG.toStringAsFixed(2)}',
                                      textAlign: TextAlign.right,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontFamily: 'monospace',
                                        color: s.hedgesG >= 0 ? const Color(0xFF16A34A) : const Color(0xFFDC2626),
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 68,
                                    child: Text(
                                      s.qValue <= 0.001 ? '<0.001*' : '${s.qValue.toStringAsFixed(3)}${s.qValue <= 0.05 ? '*' : ''}',
                                      textAlign: TextAlign.right,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontFamily: 'monospace',
                                        fontWeight: s.qValue <= 0.05 ? FontWeight.bold : FontWeight.normal,
                                        color: s.qValue <= 0.05 ? const Color(0xFF16A34A) : CcsTheme.resolve(CcsTheme.textMuted),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MiniSignedBarPainter extends CustomPainter {
  _MiniSignedBarPainter(this.normSigned, this.color);
  final double normSigned;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final midX = size.width * 0.5;
    canvas.drawLine(Offset(midX, 0), Offset(midX, size.height), Paint()..color = const Color(0xFF94A3B8));
    final w = normSigned * (size.width * 0.46);
    final rect = w >= 0
        ? Rect.fromLTWH(midX, 2, w, size.height - 4)
        : Rect.fromLTWH(midX + w, 2, -w, size.height - 4);
    canvas.drawRect(rect, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_MiniSignedBarPainter old) => old.normSigned != normSigned || old.color != color;
}
