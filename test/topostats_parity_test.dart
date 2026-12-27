// test/topostats_parity_test.dart
//
// Deterministic synthetic tests for the Plots & Report / TopoStats pipeline
// (filename inference, Clough-Tocher interpolation, contour levels, e-TFCE +
// BH-FDR statistics, and high-DPI figure rendering).
// Uses fixed-seed synthetic data only — no participant recordings required.

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ccs_eeg_app/src/topostats/topo_interp.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_figure.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> _writeSyntheticSessions(Directory dir, TopoStatsSettings settings) {
  final rng = math.Random(42);
  double gauss() {
    final u1 = math.max(rng.nextDouble(), 1e-12);
    final u2 = rng.nextDouble();
    return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
  }

  final chs = settings.channels;
  final header = [
    'Epoch',
    'Chan',
    'File',
    settings.feature,
  ].join(',');

  // Two 4-minute sessions at 2 s epochs -> 120 epochs each
  final specs = [
    ('1_${settings.recId}_Base.features.csv', 0.0),
    ('2_${settings.recId}_Task.features.csv', 4.0),
  ];
  final paths = <String>[];
  for (final (name, shift) in specs) {
    final buf = StringBuffer()..writeln(header);
    for (var ep = 1; ep <= 120; ep++) {
      for (final ch in chs) {
        final isFrontal = ch.startsWith('F');
        final val = 1.0 + (isFrontal ? shift : shift * 0.1) + 0.3 * gauss();
        buf.writeln('$ep,$ch,$name,${val.toStringAsFixed(6)}');
      }
    }
    final f = File('${dir.path}/$name')..writeAsStringSync(buf.toString());
    paths.add(f.path);
  }
  return paths;
}

void main() {
  const settings = TopoStatsSettings(
    recId: 'Synth01',
    feature: 'Gamma1_Irasa',
    baselineSession: 'Base',
    baselineTmin: 0.0,
    baselineDurationMin: 2.0,
    nPermutations: 100,
  );

  test('rec_ID inference and session names', () {
    final names = [
      '1_Study01_EO_EC.features.csv',
      '2_Study01_Task.features.csv',
    ];
    expect(inferRecId(names), 'Study01');
    expect(cleanSegmentName(names[1], 'Study01'), 'Task');
  });

  test('Clough-Tocher topomap grid interpolates smoothly with monotonic contours', () {
    final interp = TopoInterpolator.forChannels(settings.channels);
    final values = List<double>.generate(
      settings.channels.length,
      (i) => math.sin(i * 0.3) + 0.5 * math.cos(i * 0.2),
    );
    final z = interp.grid(values);
    final finite = z.where((v) => v.isFinite).toList();
    expect(finite, isNotEmpty);
    expect(z.any((v) => v.isNaN), isTrue); // corners outside convex hull
    final levels = contourLevels(z, 3);
    expect(levels.length, greaterThanOrEqualTo(2));
    for (var i = 1; i < levels.length; i++) {
      expect(levels[i], greaterThan(levels[i - 1]));
    }
  });

  test('e-TFCE + BH-FDR detects synthetic frontal elevation', () {
    final dir = Directory.systemTemp.createTempSync('ccs_topostats_synth_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final files = _writeSyntheticSessions(dir, settings);
    final r = computeTopoStats(files: files, settings: settings);
    expect(r.sessions.map((s) => s.name).toList(), ['Base', 'Task']);
    final task = r.sessions[1];
    expect(task.windows, isNotEmpty);
    var sigCount = 0;
    for (final w in task.windows) {
      if (w.isBaseline) continue;
      for (var c = 0; c < settings.channels.length; c++) {
        expect(w.tObs![c].isFinite, isTrue);
        expect(w.pValues![c].isFinite, isTrue);
        expect(w.qValues![c].isFinite, isTrue);
        if (w.significant![c]) sigCount++;
      }
    }
    expect(sigCount, greaterThan(0));
    expect(r.vmax, greaterThan(1.0));
  });

  testWidgets('renders the synthetic TopoFigure to PNG', (tester) async {
    await tester.runAsync(() async {
      final font = FontLoader('DejaVuSans')
        ..addFont(
          Future.value(
            ByteData.sublistView(
              File('assets/fonts/DejaVuSans.ttf').readAsBytesSync(),
            ),
          ),
        );
      await font.load();
      final dir = Directory.systemTemp.createTempSync('ccs_topofig_synth_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final files = _writeSyntheticSessions(dir, settings);
      final r = computeTopoStats(files: files, settings: settings);
      final fig = TopoFigure(r);
      final png = await fig.toPng(dpi: 100);
      expect(png.length, greaterThan(1000));
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, (fig.widthIn * 100).round());
      expect(frame.image.height, (fig.heightIn * 100).round());
    });
  });
}
