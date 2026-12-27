// test/erp_parity_test.dart
//
// Deterministic synthetic tests for the ERP module (RNG, Student-t,
// Savitzky-Golay filter, condition matching, stimulus epoch selection,
// ERP analysis, CSV export, scalp topography, and figures).
// Uses fixed-seed synthetic signals only — no participant recordings required.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:ccs_eeg_app/src/erp/ccseeg_reader.dart';
import 'package:ccs_eeg_app/src/erp/erp_engine.dart';
import 'package:ccs_eeg_app/src/erp/erp_figure.dart';
import 'package:ccs_eeg_app/src/erp/erp_view.dart' show exportErpOutputs;
import 'package:ccs_eeg_app/src/erp/np_random.dart';
import 'package:ccs_eeg_app/src/erp/sci_stats.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _loadFonts() async {
  final f = FontLoader('DejaVuSans')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File('assets/fonts/DejaVuSans.ttf').readAsBytesSync(),
        ),
      ),
    );
  await f.load();
  for (final p in [
    '/System/Library/Fonts/Supplemental/Courier New.ttf',
    '/Library/Fonts/Courier New.ttf',
  ]) {
    if (File(p).existsSync()) {
      final m = FontLoader(
        'Menlo',
      )..addFont(Future.value(ByteData.sublistView(File(p).readAsBytesSync())));
      await m.load();
      break;
    }
  }
}

CcsEegData _makeSyntheticErpFile({
  required String name,
  required int seed,
  required double effectUv,
}) {
  const sfreq = 250.0;
  const nSamples = 250; // -0.2 .. 0.796 s (1.0 s)
  const nStd = 24;
  const nDev = 12;
  const labels = ['Fp1', 'Fp2', 'F3', 'Fz', 'F4', 'C3', 'Cz', 'C4', 'P3', 'Pz', 'P4', 'O1', 'Oz', 'O2'];
  final rng = math.Random(seed);
  double gauss() {
    final u1 = math.max(rng.nextDouble(), 1e-12);
    final u2 = rng.nextDouble();
    return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
  }

  final channels = List.generate(labels.length, (_) => <double>[]);
  final epochLabels = <String>[];
  for (var tr = 0; tr < nStd + nDev; tr++) {
    final isDev = tr >= nStd;
    epochLabels.add(isDev ? 'Stimulus/S 52' : 'Stimulus/S 51');
    for (var ch = 0; ch < labels.length; ch++) {
      final isFrontal = labels[ch] == 'Fz' || labels[ch] == 'F3' || labels[ch] == 'F4';
      for (var i = 0; i < nSamples; i++) {
        final t = -0.2 + i / sfreq;
        var v = 0.5 * gauss();
        if (isDev && t >= 0.10 && t <= 0.25) {
          final env = math.sin(math.pi * (t - 0.10) / 0.15);
          v += (isFrontal ? effectUv : effectUv * 0.4) * env;
        }
        channels[ch].add(v);
      }
    }
  }
  final json = jsonEncode({
    'format': 'ccseeg-v1',
    'sample_rate': sfreq,
    'labels': labels,
    'channels': channels,
    'source_epoch_samples': nSamples,
    'epoch_labels': epochLabels,
    'epoch_tmin': -0.2,
    'epoch_tmax': -0.2 + (nSamples - 1) / sfreq,
  });
  return CcsEegData.parse(Uint8List.fromList(utf8.encode(json)), name);
}

void main() {
  group('numpy default_rng PCG64 properties', () {
    test('deterministic raw output and distinct streams per seed', () {
      final a = NpGenerator(42);
      final b = NpGenerator(42);
      final c = NpGenerator(7);
      final rawA = [for (var i = 0; i < 8; i++) a.nextUint64()];
      final rawB = [for (var i = 0; i < 8; i++) b.nextUint64()];
      final rawC = [for (var i = 0; i < 8; i++) c.nextUint64()];
      expect(rawA, rawB);
      expect(rawA, isNot(rawC));
    });

    test('permutation, integers, and choice satisfy invariants', () {
      final perm = NpGenerator(42).permutation(50);
      expect(perm.length, 50);
      expect(perm.toSet().length, 50);
      expect(perm, equals(NpGenerator(42).permutation(50)));
      expect(perm, isNot(equals(List.generate(50, (i) => i))));

      final ints = NpGenerator(42).integers(100, 30);
      expect(ints.length, 30);
      expect(ints.every((v) => v >= 0 && v < 100), isTrue);

      final pool = List<double>.generate(20, (i) => i * 1.5);
      final picked = NpGenerator(7).choice(pool, 10);
      expect(picked.length, 10);
      expect(picked.every(pool.contains), isTrue);
    });
  });

  group('scipy equivalents', () {
    test('Student t sf / ppf analytical values and round-trip', () {
      expect(tTwoSidedP(0.0, 10.0), closeTo(1.0, 1e-12));
      expect(tTwoSidedP(2.5, 10.0), closeTo(tTwoSidedP(-2.5, 10.0), 1e-12));
      // df = 1 is Cauchy: P(|T| >= 1) = 0.5
      expect(tTwoSidedP(1.0, 1.0), closeTo(0.5, 1e-12));
      for (final df in [1.0, 5.0, 15.0, 60.0, 200.0]) {
        final crit = tPpf(0.975, df);
        expect(crit, greaterThan(1.9));
        expect(tTwoSidedP(crit, df), closeTo(0.05, 1e-9));
      }
    });

    test('savgol_filter(31, 3, mode=interp) preserves cubic polynomials', () {
      final x = [
        for (var i = 0; i < 80; i++)
          () {
            final t = (i - 40) / 20.0;
            return 0.5 * t * t * t - 1.2 * t * t + 0.8 * t + 2.0;
          }(),
      ];
      final y = savgolFilter(x);
      expect(y.length, x.length);
      for (var i = 0; i < x.length; i++) {
        expect(y[i], closeTo(x[i], 1e-9), reason: 'sample $i');
      }
    });
  });

  test('condition markers match BrainVision labels', () {
    const a = ErpCondition(name: 'A', markers: ['S 51']);
    expect(a.matches('Stimulus/S 51'), isTrue);
    expect(a.matches('Stimulus/S  51'), isTrue);
    expect(a.matches('S51'), isTrue);
    expect(a.matches('Stimulus/S 52'), isFalse);
    expect(a.matches('Stimulus/S 5'), isFalse);
    const r = ErpCondition(name: 'B', pattern: r'\bS\s*52\b');
    expect(r.matches('Stimulus/S 52'), isTrue);
    expect(r.matches('Stimulus/S 51'), isFalse);
  });

  test('stimulus event selection with crop window and rejected intervals', () {
    final markers = [
      const EegMarker(type: 'Stimulus', description: 'S 51', startSeconds: 5),
      const EegMarker(type: 'Stimulus', description: 'S  8', startSeconds: 10),
      const EegMarker(type: 'Stimulus', description: 'S 51', startSeconds: 12),
      const EegMarker(type: 'Stimulus', description: 'S 52', startSeconds: 20),
      const EegMarker(type: 'Stimulus', description: 'S 51', startSeconds: 30),
      const EegMarker(type: 'Stimulus', description: 'S 51', startSeconds: 100),
    ];
    const spec = StimEpochSpec(
      markers: ['S 51', 'S 52'],
      cropStartMarker: 'S 8',
      cropMinutes: 1,
    );
    final ev = spec.selectEvents(
      markers,
      selection: const ViewerSelection(
        selectedChannels: [],
        acceptedIntervals: [],
        rejectedIntervals: [
          [29, 31],
        ],
      ),
    );
    expect(ev, [(12.0, 'Stimulus/S 51'), (20.0, 'Stimulus/S 52')]);
  });

  group('synthetic ERP pipeline end-to-end', () {
    late List<CcsEegData> files;
    late ErpAnalysis an;

    setUpAll(() {
      files = [
        _makeSyntheticErpFile(name: 'synth_a-epo_clean.ccseeg.json', seed: 11, effectUv: -4.0),
        _makeSyntheticErpFile(name: 'synth_b-epo_clean.ccseeg.json', seed: 22, effectUv: -1.5),
      ];
      an = ErpEngine.analyzeFiles(
        files,
        const ErpSettings(nPerm: 200, nBoot: 200, seed: 42),
      );
    });

    test('detects injected negative effect and produces valid CSV', () {
      expect(an.results.length, 2);
      final r0 = an.results[0];
      final r1 = an.results[1];
      expect(r0.nA, 24);
      expect(r0.nB, 12);
      expect(r0.times.length, 250);
      expect(r0.pWindow, lessThan(0.01));
      expect(r0.dWindow.abs(), greaterThan(r1.dWindow.abs()));
      expect(r0.clusters, isNotEmpty);
      expect(an.between, isNotEmpty);

      final csv = ErpEngine.statsCsv(an);
      final lines = csv.trim().split('\n');
      expect(lines.length, 7);
      expect(lines[1], contains('synth_a-epo_clean'));
      expect(lines[2], contains('synth_b-epo_clean'));
      expect(lines[4], contains('Between-file effect size'));
    });

    test('produces finite multi-electrode scalp maps', () {
      final topo = ErpEngine.analyzeTopography([files.first], const ErpSettings());
      expect(topo.labels.length, 14);
      expect(topo.windowA.every((v) => v.isFinite), isTrue);
      expect(topo.windowB.every((v) => v.isFinite), isTrue);
      expect(topo.windowP.every((v) => v.isFinite), isTrue);
    });

    testWidgets('renders figures and exports outputs', (tester) async {
      await tester.runAsync(() async {
        await _loadFonts();
        final wave = ErpWaveformFigure(an);
        expect((wave.widthIn * 150).round(), 1350);
        expect((wave.heightIn * 150).round(), 960);
        final eff = ErpEffectFigure(an);
        expect((eff.widthIn * 150).round(), 1125);
        expect((eff.heightIn * 150).round(), greaterThan(500));
        final outDir = Directory.systemTemp.createTempSync('ccs_erp_synth_');
        addTearDown(() => outDir.deleteSync(recursive: true));
        final written = await exportErpOutputs(an, outDir.path);
        expect(written, isNotEmpty);
        for (final p in written) {
          expect(File(p).lengthSync(), greaterThan(100), reason: p);
        }
      });
    });
  });

  test('reader handles key order and skipped channels', () {
    final json =
        '{"labels":["Fz","Cz"],"format":"ccseeg-v1","channels":[[1.5,-2,3e-1],[4,5,6]],'
        '"sample_rate":250.0,"source_epoch_samples":3,"epoch_labels":["Stimulus/S 51"],"epoch_tmin":-0.5}';
    final d = CcsEegData.parse(
      Uint8List.fromList(utf8.encode(json)),
      'x-epo.ccseeg.json',
      keepChannel: (l) => l == 'Cz',
    );
    expect(d.labels, ['Fz', 'Cz']);
    expect(d.channels[0].length, 0);
    expect(d.channels[1], [4.0, 5.0, 6.0]);
    expect(d.epochTmin, -0.5);
    expect(d.sourceEpochSamples, 3);
    final all = CcsEegData.parse(
      Uint8List.fromList(utf8.encode(json)),
      'x.ccseeg.json',
    );
    expect(all.channels[0], [1.5, -2.0, 0.3]);
  });

  test(
    'scalp analysis provides point and window maps with electrode statistics',
    () {
      final json = jsonEncode({
        'format': 'ccseeg-v1',
        'sample_rate': 1.0,
        'labels': ['Fz', 'Cz', 'Pz'],
        'channels': [
          [0, 0, 1, 0, 0, 2, 0, 0, 4, 0, 0, 6],
          [0, 0, 2, 0, 0, 3, 0, 0, 5, 0, 0, 8],
          [0, 0, -1, 0, 0, -2, 0, 0, -4, 0, 0, -7],
        ],
        'source_epoch_samples': 3,
        'epoch_labels': ['S 51', 'S 51', 'S 52', 'S 52'],
        'epoch_tmin': -1.0,
        'epoch_tmax': 1.0,
      });
      final data = CcsEegData.parse(
        Uint8List.fromList(utf8.encode(json)),
        'synthetic-epo.ccseeg.json',
      );
      const settings = ErpSettings(
        baselineStart: -1,
        baselineEnd: 0,
        winStart: 1,
        winEnd: 1,
      );
      final topo = ErpEngine.analyzeTopography([data], settings);
      expect(topo.labels, ['Fz', 'Cz', 'Pz']);
      expect(topo.pointSeconds, 1);
      expect(topo.nA, [2, 2, 2]);
      expect(topo.nB, [2, 2, 2]);
      expect(topo.windowA, topo.pointA);
      expect(topo.windowB, topo.pointB);
      expect(topo.windowB[0] - topo.windowA[0], 3.5);
      expect(topo.windowP.every((p) => p.isFinite), isTrue);
    },
  );
}
