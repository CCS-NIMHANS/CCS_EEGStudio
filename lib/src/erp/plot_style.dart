import 'package:flutter/painting.dart';

/// Presentation only; never changes EEG values, tests or correction families.
class ErpPlotStyle {
  static const conditionA = Color(0xFF2563EB);
  static const conditionB = Color(0xFFDC2626);
  static const conditionColors = [
    conditionA,
    conditionB,
    Color(0xFF16A34A),
    Color(0xFF9333EA),
    Color(0xFFEA580C),
    Color(0xFF0891B2),
  ];
  static const differenceColor = Color(0xFF475569);
  static const windowColor = Color(0xFFF59E0B);
  static const background = Color(0xFFFFFFFF);
  static const axisColor = Color(0xFF334155);
  static const fontFamily = 'DejaVuSans';
  static const timeLabel = 'Time (ms)';
  static const amplitudeLabel = 'Amplitude (µV)';
  static const topoColormap = 'RdBu_r';
  static const negativeUp = false;
  static const lineWidth = 1.8;
  static const differenceWidth = 1.3;
  static Map<String, dynamic> get json => {
    'font_family': 'DejaVu Sans',
    'time_label': timeLabel,
    'amplitude_label': amplitudeLabel,
    'topo_colormap': topoColormap,
    'negative_up': negativeUp,
    'condition_colors': conditionColors
        .map((c) => '#${c.toARGB32().toRadixString(16).substring(2)}')
        .toList(),
    'difference_color': '#475569',
    'window_color': '#F59E0B',
  };
}
