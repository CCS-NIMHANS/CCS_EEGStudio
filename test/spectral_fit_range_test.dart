import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccs_eeg_app/src/extraction_service.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:ccs_eeg_app/src/processing_settings_dialog.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart'
    show splitFeatureCsvLine;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

EegRecording _dummyRecording({Map<String, dynamic> provenance = const {}}) =>
    EegRecording(
      path: '/tmp/test.ccseeg.json',
      sampleRate: 250,
      labels: const ['Fz', 'Cz'],
      preview: [Float32List(250), Float32List(250)],
      sampleCount: 250,
      format: 'ccseeg',
      provenance: provenance,
    );

/// Compact radix-2 iterative FFT (in-place). `len` must be a power of 2.
void _fftInPlace(Float64List re, Float64List im, {required bool inverse}) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; (j & bit) != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = 2.0 * math.pi / len * (inverse ? 1.0 : -1.0);
    final wLenR = math.cos(ang);
    final wLenI = math.sin(ang);
    for (var i = 0; i < n; i += len) {
      var wR = 1.0;
      var wI = 0.0;
      final half = len >> 1;
      for (var j = 0; j < half; j++) {
        final uR = re[i + j];
        final uI = im[i + j];
        final vR = re[i + j + half] * wR - im[i + j + half] * wI;
        final vI = re[i + j + half] * wI + im[i + j + half] * wR;
        re[i + j] = uR + vR;
        im[i + j] = uI + vI;
        re[i + j + half] = uR - vR;
        im[i + j + half] = uI - vI;
        final nextR = wR * wLenR - wI * wLenI;
        wI = wR * wLenI + wI * wLenR;
        wR = nextR;
      }
    }
  }
  if (inverse) {
    for (var i = 0; i < n; i++) {
      re[i] /= n;
      im[i] /= n;
    }
  }
}

Float32List _pinkNoise1p5(int samples, double rate, int seed) {
  const nFft = 32768;
  assert(samples <= nFft);
  final re = Float64List(nFft);
  final im = Float64List(nFft);
  final rng = math.Random(seed);
  double gauss() {
    final u1 = rng.nextDouble().clamp(1e-12, 1.0);
    final u2 = rng.nextDouble();
    return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
  }

  for (var k = 1; k <= nFft ~/ 2; k++) {
    final f = k * rate / nFft;
    final amp = math.pow(f, -1.5 / 2.0).toDouble() * 50.0;
    final cr = gauss() * amp;
    final ci = k == nFft ~/ 2 ? 0.0 : gauss() * amp;
    re[k] = cr;
    im[k] = ci;
    if (k != nFft ~/ 2) {
      re[nFft - k] = cr;
      im[nFft - k] = -ci;
    }
  }
  _fftInPlace(re, im, inverse: true);
  final out = Float32List(samples);
  for (var i = 0; i < samples; i++) {
    out[i] = re[i];
  }
  return out;
}

void main() {
  group('ExtractionService.filterContextFor', () {
    test('returns null when no preprocessing provenance exists', () {
      expect(ExtractionService.filterContextFor(_dummyRecording()), isNull);
    });

    test('reads direct preprocessing map including notch_hz', () {
      final rec = _dummyRecording(
        provenance: {
          'preprocessing': {
            'filter': true,
            'low_hz': 0.5,
            'high_hz': 40.0,
            'filter_type': 'fir',
            'iir_order': 4,
            'fir_taps': 0,
            'notch_hz': 60.0,
          },
        },
      );
      expect(ExtractionService.filterContextFor(rec), {
        'filter_applied': true,
        'low_hz': 0.5,
        'high_hz': 40.0,
        'filter_type': 'fir',
        'iir_order': 4,
        'fir_taps': 0,
        'notch_hz': 60.0,
      });
    });

    test('walks parent_provenance to find most recent active filter', () {
      final rec = _dummyRecording(
        provenance: {
          'preprocessing': {
            'filter': false,
            'low_hz': 0.0,
            'high_hz': 0.0,
            'filter_type': 'fir',
            'iir_order': 4,
            'fir_taps': 0,
            'notch_hz': 0.0,
          },
          'parent_provenance': {
            'preprocessing': {
              'filter': true,
              'low_hz': 1.0,
              'high_hz': 45.0,
              'filter_type': 'iir',
              'iir_order': 2,
              'fir_taps': 0,
              'notch_hz': 50.0,
            },
          },
        },
      );
      expect(ExtractionService.filterContextFor(rec), {
        'filter_applied': true,
        'low_hz': 1.0,
        'high_hz': 45.0,
        'filter_type': 'iir',
        'iir_order': 2,
        'fir_taps': 0,
        'notch_hz': 50.0,
      });
    });

    test('falls back to nearest unfiltered entry if no filter was applied', () {
      final rec = _dummyRecording(
        provenance: {
          'preprocessing': {
            'filter': false,
            'low_hz': 0.5,
            'high_hz': 40.0,
            'notch_hz': 50.0,
          },
        },
      );
      final ctx = ExtractionService.filterContextFor(rec);
      expect(ctx, isNotNull);
      expect(ctx!['filter_applied'], isFalse);
      expect(ctx['notch_hz'], 50.0);
    });
  });

  group('showProcessingSettings spectral range UI', () {
    Future<void> openDialog(
      WidgetTester tester,
      AnalysisConfig cfg,
      String section,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProcessingSettings(
                  context,
                  cfg,
                  'Feature Extraction',
                  section: section,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'FOOOF and IRASA show mode selector and 4 range fields; default peaks is 5',
      (tester) async {
        final cfg = AnalysisConfig();
        await openDialog(tester, cfg, 'FOOOF');
        expect(find.text('FOOOF / IRASA fit range mode'), findsOneWidget);
        expect(
          find.text('Manual FOOOF/IRASA fit minimum, Hz (0 = automatic)'),
          findsOneWidget,
        );
        expect(
          find.text('Manual FOOOF/IRASA fit maximum, Hz (0 = automatic)'),
          findsOneWidget,
        );
        expect(
          find.text('Acquisition low-pass already in the data, Hz (0 = unknown)'),
          findsOneWidget,
        );
        expect(
          find.text(
            'Acquisition high-pass already in the data, Hz (0 = unknown)',
          ),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(TextField, 'FOOOF maximum peaks'),
          findsOneWidget,
        );
        final peaksField = tester.widget<TextField>(
          find.widgetWithText(TextField, 'FOOOF maximum peaks'),
        );
        expect(peaksField.controller?.text, '5');

        // Change mode to legacy and Apply.
        await tester.tap(find.byType(DropdownButtonFormField<String>).last);
        await tester.pumpAndSettle();
        await tester.tap(
          find.text('Legacy (fixed 1–40 Hz, ignores filters)').last,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();
        expect(cfg.featureParameters['spectral_range_mode'], 'legacy');

        // IRASA section also shows the mode selector and 4 range fields.
        await openDialog(tester, cfg, 'IRASA');
        expect(find.text('FOOOF / IRASA fit range mode'), findsOneWidget);
        expect(
          find.text('Manual FOOOF/IRASA fit minimum, Hz (0 = automatic)'),
          findsOneWidget,
        );
        expect(
          find.text('Acquisition low-pass already in the data, Hz (0 = unknown)'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('Nonlinear section hides spectral range fields', (tester) async {
      final cfg = AnalysisConfig();
      await openDialog(tester, cfg, 'Nonlinear');
      expect(find.text('FOOOF / IRASA fit range mode'), findsNothing);
      expect(
        find.text('Manual FOOOF/IRASA fit minimum, Hz (0 = automatic)'),
        findsNothing,
      );
      expect(
        find.text('Acquisition low-pass already in the data, Hz (0 = unknown)'),
        findsNothing,
      );
      expect(find.text('Higuchi kmax'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });
  });

  final engine = File(
    '${Directory.current.path}/bridge/target/release/ccs-eeg-engine${Platform.isWindows ? '.exe' : ''}',
  );

  test(
    'end-to-end auto vs legacy on default 0.5-40 Hz FIR filtered 1/f^1.5 data',
    () async {
      final dir = Directory.systemTemp.createTempSync('spectral_range_e2e_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final rec = EegRecording(
        path: '${dir.path}/synth.ccseeg.json',
        sampleRate: 250,
        labels: const ['Fz', 'Cz'],
        preview: [
          _pinkNoise1p5(30000, 250, 42),
          _pinkNoise1p5(30000, 250, 43),
        ],
        sampleCount: 30000,
        format: 'ccseeg',
      );
      final prepCfg = AnalysisConfig()
        ..downsample = false
        ..filter = true
        ..lowHz = 0.5
        ..highHz = 40.0
        ..filterType = 'fir'
        ..notchHz = 0
        ..badChannels = false
        ..interpolate = false
        ..gedai = false
        ..icaMethod = 'none'
        ..asrMode = 'off'
        ..muscleMethod = 'none'
        ..referenceMode = 'none'
        ..epochBeforeGedai = false;
      final service = ExtractionService(enginePath: engine.path);
      final cleaned = await service.preprocess(
        recording: rec,
        outputPath: '${dir.path}/cleaned.ccseeg.json',
        options: prepCfg.toPreprocessingOptions(),
        onProgress: (_, _) {},
      );

      final autoCsv = '${dir.path}/auto.csv';
      final autoCfg = AnalysisConfig()
        ..psd = false
        ..individualAlpha = false
        ..spectralRatios = false
        ..fooof = true
        ..irasa = true
        ..nonlinear = false
        ..acw = false
        ..dfaFei = false
        ..coh = false
        ..plv = false
        ..ciplv = false
        ..pli = false
        ..wpli = false
        ..mic = false
        ..mim = false
        ..gc = false
        ..gcTr = false
        ..featureReferenceMode = 'none'
        ..featureParameters = {'spectral_range_mode': 'auto'};
      await service.run(
        recordings: [cleaned],
        outputPath: autoCsv,
        options: autoCfg.toExtractionOptions(),
        epochSeconds: 120,
        onProgress: (_, _) {},
      );

      final rangesFile = File('$autoCsv.spectral_ranges.json');
      expect(rangesFile.existsSync(), isTrue);
      final resolved =
          jsonDecode(rangesFile.readAsStringSync()) as Map<String, dynamic>;
      expect((resolved['irasa'] as Map)['min_hz'], 1);
      expect((resolved['irasa'] as Map)['max_hz'], 21);
      expect((resolved['fooof'] as Map)['min_hz'], 1);
      expect((resolved['fooof'] as Map)['max_hz'], 40);

      final analysisMeta =
          jsonDecode(File('$autoCsv.ccsanalysis').readAsStringSync())
              as Map<String, dynamic>;
      expect(analysisMeta['spectral_fit_ranges'], isA<Map>());
      expect((analysisMeta['spectral_fit_ranges'] as Map).isNotEmpty, isTrue);

      final autoLines = File(autoCsv).readAsLinesSync();
      final autoHead = splitFeatureCsvLine(autoLines.first);
      final autoRow = splitFeatureCsvLine(autoLines[1]);
      expect(double.parse(autoRow[autoHead.indexOf('Delta_Irasa')]).isFinite, isTrue);
      expect(autoRow[autoHead.indexOf('Beta2_Irasa')], isEmpty);
      expect(autoRow[autoHead.indexOf('Gamma1_Irasa')], isEmpty);
      expect(double.parse(autoRow[autoHead.indexOf('Delta_FOOOF')]).isFinite, isTrue);
      expect(double.parse(autoRow[autoHead.indexOf('Alpha_Irasa')]).isFinite, isTrue);
      expect(double.parse(autoRow[autoHead.indexOf('Alpha_FOOOF')]).isFinite, isTrue);
      final autoSlope = double.parse(autoRow[autoHead.indexOf('slope_Irasa')]);
      final autoExp = double.parse(autoRow[autoHead.indexOf('exponent_FOOOF')]);
      expect(autoSlope, closeTo(-1.5, 0.2));
      expect(autoExp, closeTo(1.5, 0.2));

      final legacyCsv = '${dir.path}/legacy.csv';
      final legacyCfg = AnalysisConfig()
        ..psd = false
        ..individualAlpha = false
        ..spectralRatios = false
        ..fooof = true
        ..irasa = true
        ..nonlinear = false
        ..acw = false
        ..dfaFei = false
        ..coh = false
        ..plv = false
        ..ciplv = false
        ..pli = false
        ..wpli = false
        ..mic = false
        ..mim = false
        ..gc = false
        ..gcTr = false
        ..featureReferenceMode = 'none'
        ..featureParameters = {'spectral_range_mode': 'legacy'};
      await service.run(
        recordings: [cleaned],
        outputPath: legacyCsv,
        options: legacyCfg.toExtractionOptions(),
        epochSeconds: 120,
        onProgress: (_, _) {},
      );
      final legacyLines = File(legacyCsv).readAsLinesSync();
      final legacyHead = splitFeatureCsvLine(legacyLines.first);
      final legacyRow = splitFeatureCsvLine(legacyLines[1]);
      final legacySlope =
          double.parse(legacyRow[legacyHead.indexOf('slope_Irasa')]);
      expect(legacySlope, lessThan(-2.0));
    },
    skip: !engine.existsSync(),
  );
}
