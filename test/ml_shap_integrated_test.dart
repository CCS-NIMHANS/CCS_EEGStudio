import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ccs_eeg_app/src/ml_shap_charts.dart';
import 'package:ccs_eeg_app/src/ml_shap_engine.dart';
import 'package:ccs_eeg_app/src/ml_shap_workbench.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_figure.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TopoFigure paints priority Comment labels even with 1000+ dense events', () async {
    final n = 120;
    final tMin = Float64List.fromList([for (var i = 0; i < n; i++) i * 0.25]);
    final mean = Float64List.fromList([for (var i = 0; i < n; i++) 0.25 + 0.02 * (i % 5)]);
    final band = Float64List.fromList([for (var i = 0; i < n; i++) 0.03]);
    final repr = Float64List.fromList([for (var i = 0; i < n; i++) 0.22 + 0.01 * (i % 3)]);
    final mat = Float64List.fromList([for (var i = 0; i < 32 * n; i++) 0.25]);

    final events = <Map<String, dynamic>>[
      {'type': 'New Segment', 'label': 'New Segment', 'onset_s': 0.0, 'duration_s': 0.0},
      {'type': 'Comment', 'label': 'C1', 'onset_s': 180.0, 'duration_s': 0.0},
      {'type': 'Comment', 'label': 'C2', 'onset_s': 900.0, 'duration_s': 0.0},
      for (var i = 0; i < 1000; i++)
        {'type': 'Stimulus', 'label': 'S 55', 'onset_s': i * 1.5, 'duration_s': 0.0},
    ];

    final sess = TopoSession(
      name: 'Meditation',
      path: '/tmp/synthetic_med.features.csv',
      tMin: tMin,
      mean: mean,
      band: band,
      repr: repr,
      windows: const [],
      events: events,
      matrix: mat,
    );
    final res = TopoStatsResult(
      settings: const TopoStatsSettings(
        recId: 'Sub03_TKG03',
        eventMarkerOpacity: 0.3,
        showEventLabels: true,
      ),
      sessions: [sess],
      baselineIndex: 0,
      baselineTmin: 0,
      baselineTmax: 2,
      yMin: 0.15,
      yMax: 0.40,
      vmax: 3.0,
      log: const [],
    );

    final fig = TopoFigure(res);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(
      rec,
      Rect.fromLTWH(0, 0, fig.widthIn * 72.0, fig.heightIn * 72.0),
    );
    fig.paint(canvas, 72.0);
    final pic = rec.endRecording();
    final img = await pic.toImage((fig.widthIn * 72).round(), (fig.heightIn * 72).round());
    expect(img.width, greaterThan(100));
    img.dispose();
    pic.dispose();

    final desc = fig.describe(TopoHit.line(0, 12));
    expect(desc, contains('Marker: C1'));
  });

  test('Pure-Dart ML, TreeSHAP, Crossnobis & native PNG chart export run with zero Python', () async {
    final tmpDir = await Directory.systemTemp.createTemp('ml_shap_native_test_');
    try {
      final csvFile = File('${tmpDir.path}/Sub01_test.features.csv');
      final outDir = '${tmpDir.path}/out';
      final sb = StringBuffer()
        ..writeln('Chan,Epoch,epoch_start_s,epoch_end_s,Alpha_PSD,Beta1_PSD,Gamma1_Irasa,event_markers');
      final chans = ['Fp1', 'C3', 'P3', 'O1'];
      for (var ep = 0; ep < 60; ep++) {
        final t0 = ep * 2.0;
        final t1 = t0 + 2.0;
        final st = ep ~/ 20; // 0, 1, 2
        final evJson = ep == 20
            ? jsonEncode([
                {'type': 'Comment', 'label': 'StartStateB', 'onset_s': 40.0, 'duration_s': 0.0},
              ])
            : '';
        final evCell = evJson.isEmpty ? '' : '"${evJson.replaceAll('"', '""')}"';
        for (var ci = 0; ci < chans.length; ci++) {
          final alpha = (st == 1 ? 2.5 : (st == 2 ? 0.3 : 1.0)) + 0.05 * ((ep + ci) % 4);
          final beta = (st == 2 ? 2.6 : 0.7) + 0.04 * ((ep + ci) % 3);
          final gamma = (st == 1 ? 0.8 : 0.2) + 0.02 * (ep % 5);
          sb.writeln('${chans[ci]},$ep,$t0,$t1,$alpha,$beta,$gamma,$evCell');
        }
      }
      await csvFile.writeAsString(sb.toString());

      final progressSteps = <double>[];
      final res = await MlShapJobRunner.runNativeJob(
        analysisMode: 'single_subject',
        outputDir: outDir,
        spatialMode: '4_region',
        nBlocks: 4,
        nPerms: 20,
        inputs: [
          MlSubjectRecordingInput(
            subId: 'Sub01_test',
            csvPath: csvFile.path,
            markers: const [
              MlMarkerItem(description: 'StartStateB', type: 'Comment', startSeconds: 40.0),
            ],
            segments: [
              MlSegmentSpec(state: 'StateA', mode: 'manual', startS: 0.0, endS: 38.0),
              MlSegmentSpec(
                state: 'StateB',
                mode: 'relative_to_marker',
                markerDesc: 'StartStateB',
                offsetStartS: 0.0,
                offsetEndS: 38.0,
              ),
              MlSegmentSpec(state: 'StateC', mode: 'manual', startS: 80.0, endS: 118.0),
            ],
          ),
        ],
        onProgress: (p, _) => progressSteps.add(p),
      );

      expect(progressSteps, isNotEmpty);
      expect(res.engine, 'rust_ccs_eeg_engine');
      expect(res.subjects, hasLength(1));
      final sub = res.subjects.first;
      expect(sub.states, ['StateA', 'StateB', 'StateC']);
      expect(sub.models.map((m) => m.model), ['RandomForest', 'ExtraTrees', 'LogReg_L2', 'LinearSVM']);
      expect(sub.models.first.balancedAccuracy, greaterThan(0.65));
      expect(sub.rdmMatrix, hasLength(3));
      expect(sub.mdsCoords, hasLength(3));
      final topShap = sub.topSignaturesByState['StateB'] ?? const <MlFeatureSignature>[];
      expect(topShap, hasLength(sub.nFeatures));
      expect(topShap.any((s) => s.signedShap.abs() > 0), isTrue);
      expect(topShap.any((s) => s.family == 'Oscillatory_PSD'), isTrue);
      expect(topShap.any((s) => s.family == 'Oscillatory_IRASA'), isTrue);
      expect(sub.pairwiseMarkers.containsKey('StateA__vs__StateB'), isTrue);
      expect(sub.pairwiseMarkers['StateA__vs__StateB'], hasLength(sub.nFeatures));
      expect(sub.mdsR2.isFinite && sub.mdsStress1.isFinite, isTrue);

      for (final f in res.exportedFiles) {
        expect(File(f).existsSync(), isTrue);
      }
      expect(File('$outDir${Platform.pathSeparator}segments_config.json').existsSync(), isTrue);
      final discovered = discoverSavedMlSummaryPath([csvFile.path], outputDir: outDir);
      expect(discovered, '$outDir${Platform.pathSeparator}summary.json');
      final reloaded = await loadSavedMlShapResult(discovered!);
      expect(reloaded.result.subjects, hasLength(1));
      expect(reloaded.result.subjects.first.nFeatures, sub.nFeatures);
      expect(reloaded.segmentsByPath[csvFile.path], hasLength(3));
      final pngs = await exportMlChartsToPng(res, outDir);
      expect(pngs.length, greaterThanOrEqualTo(7));
      for (final p in pngs) {
        expect(File(p).existsSync(), isTrue);
      }
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });

  test('Pure-Dart engine handles real 93 MB Sub03_TKG03 Meditation CSV quickly without crash', () async {
    const p1 =
        '/Users/arunsasidharan/Library/CloudStorage/GoogleDrive-arunsasi84@gmail.com/My Drive/Archived_EEGdata/ThukdamStudy/FromPraerna/Preprocessed_FeaturesExtracted_Gyudmed/Sub03_TKG03_13.11.26/Analysis/Sub03_TKG03_1_Pilot_Tukdam_13.11.2026_PreMedRest_clean.features.csv';
    const p2 =
        '/Users/arunsasidharan/Library/CloudStorage/GoogleDrive-arunsasi84@gmail.com/My Drive/Archived_EEGdata/ThukdamStudy/FromPraerna/Preprocessed_FeaturesExtracted_Gyudmed/Sub03_TKG03_13.11.26/Analysis/Sub03_TKG03_2_Pilot_Tukdam_13.11.2026_Meditation_clean.features.csv';
    if (!File(p1).existsSync() || !File(p2).existsSync()) {
      return;
    }

    final tmpDir = await Directory.systemTemp.createTemp('ml_shap_sub03_');
    try {
      final res = await MlShapJobRunner.runNativeJob(
        analysisMode: 'single_subject',
        outputDir: tmpDir.path,
        spatialMode: '4_region',
        nBlocks: 5,
        nPerms: 50,
        inputs: [
          MlSubjectRecordingInput(
            subId: 'Sub03_TKG03',
            csvPath: p1,
            markers: const [],
            segments: [MlSegmentSpec(state: 'Rest', mode: 'manual', startS: 0.0, endS: 120.0)],
          ),
          MlSubjectRecordingInput(
            subId: 'Sub03_TKG03',
            csvPath: p2,
            markers: const [],
            segments: [MlSegmentSpec(state: 'Meditation', mode: 'manual', startS: 100.0, endS: 300.0)],
          ),
        ],
      );
      expect(res.subjects, hasLength(1));
      expect(res.subjects.first.nEpochs, greaterThan(100));
      expect(res.elapsedS, lessThan(20.0));
      for (final m in res.subjects.first.models) {
        expect(m.balancedAccuracy.isFinite, isTrue);
        expect(m.macroOvrAuc.isFinite, isTrue);
      }
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });

  test('Rust parseFeatureCsvsViaRustSync parses real 93 MB Sub03_TKG03 CSV + events quickly', () async {
    const p1 =
        '/Users/arunsasidharan/Library/CloudStorage/GoogleDrive-arunsasi84@gmail.com/My Drive/Archived_EEGdata/ThukdamStudy/FromPraerna/Preprocessed_FeaturesExtracted_Gyudmed/Sub03_TKG03_13.11.26/Analysis/Sub03_TKG03_1_Pilot_Tukdam_13.11.2026_PreMedRest_clean.features.csv';
    const p2 =
        '/Users/arunsasidharan/Library/CloudStorage/GoogleDrive-arunsasi84@gmail.com/My Drive/Archived_EEGdata/ThukdamStudy/FromPraerna/Preprocessed_FeaturesExtracted_Gyudmed/Sub03_TKG03_13.11.26/Analysis/Sub03_TKG03_2_Pilot_Tukdam_13.11.2026_Meditation_clean.features.csv';
    if (!File(p1).existsSync() || !File(p2).existsSync()) {
      return;
    }
    final parsed = parseFeatureCsvsViaRustSync(
      files: [p1, p2],
      features: const ['Gamma1_Irasa'],
      channels: defaultTopoChannels,
    );
    expect(parsed, isNotNull);
    expect(parsed!.length, 2);
    expect(parsed[p2]!.epochs['Gamma1_Irasa'], isNotEmpty);
    expect(parsed[p2]!.events, isNotNull);
    expect(parsed[p2]!.events!.length, greaterThan(100));
  });

  testWidgets('MlShapResultsViewer renders single & multi-subject plots, Snapshot 2-5 views & All Features Table', (tester) async {
    tester.view.physicalSize = const Size(1280, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    List<MlFeatureSignature> makeSigs(double sign) => [
      for (var i = 0; i < 18; i++)
        MlFeatureSignature(
          feature: i % 3 == 0 ? 'Alpha_PSD_F$i' : (i % 3 == 1 ? 'Gamma1_Irasa_P$i' : 'conn_coh_Theta_C$i'),
          region: const ['Frontal', 'Central', 'Parietal', 'Occipital'][i % 4],
          family: const ['Oscillatory_PSD', 'Oscillatory_IRASA', 'Connectivity'][i % 3],
          hedgesG: sign * (2.2 - i * 0.1),
          signedShap: sign * (0.045 - i * 0.002),
          absShap: 0.045 - i * 0.002,
          pValue: i < 8 ? 0.001 : 0.2,
          qValue: i < 8 ? 0.004 : 0.3,
        ),
    ];

    MlSubjectResult makeSub(String subId, double scale) => MlSubjectResult(
      subId: subId,
      nEpochs: 180,
      nFeatures: 18,
      states: const ['Rest_EO', 'Rest_EC', 'Med_EO', 'Med_EC'],
      epochCountsByState: const {'Rest_EO': 45, 'Rest_EC': 45, 'Med_EO': 45, 'Med_EC': 45},
      models: const [
        MlModelMetrics(
          model: 'RandomForest',
          balancedAccuracy: 0.84,
          macroF1: 0.83,
          macroOvrAuc: 0.94,
          blockPermP: 0.005,
          chanceLevel: 0.25,
          confusionMatrix: [
            [38, 4, 2, 1],
            [3, 39, 2, 1],
            [2, 1, 38, 4],
            [1, 2, 3, 39],
          ],
        ),
      ],
      pairwise: [
        MlPairwiseContrast(stateA: 'Rest_EO', stateB: 'Rest_EC', rmsZShift: 1.1, crossnobisD: 4.5 * scale, sumAbsG: 12.0, pairwiseAucMean: 0.88, nFdrSig: 6),
        MlPairwiseContrast(stateA: 'Med_EO', stateB: 'Rest_EO', rmsZShift: 1.5, crossnobisD: 8.2 * scale, sumAbsG: 18.0, pairwiseAucMean: 0.95, nFdrSig: 10),
        MlPairwiseContrast(stateA: 'Med_EC', stateB: 'Rest_EC', rmsZShift: 1.4, crossnobisD: 7.9 * scale, sumAbsG: 17.0, pairwiseAucMean: 0.93, nFdrSig: 9),
        MlPairwiseContrast(stateA: 'Med_EO', stateB: 'Med_EC', rmsZShift: 0.9, crossnobisD: 3.1 * scale, sumAbsG: 9.0, pairwiseAucMean: 0.82, nFdrSig: 4),
      ],
      rdmMatrix: [
        [0.0, 4.5 * scale, 8.2 * scale, 8.8 * scale],
        [4.5 * scale, 0.0, 7.6 * scale, 7.9 * scale],
        [8.2 * scale, 7.6 * scale, 0.0, 3.1 * scale],
        [8.8 * scale, 7.9 * scale, 3.1 * scale, 0.0],
      ],
      mdsCoords: [
        [-4.0 * scale, -1.5 * scale],
        [-3.2 * scale, -4.5 * scale],
        [4.5 * scale, 2.0 * scale],
        [4.8 * scale, 4.2 * scale],
      ],
      mdsR2: 0.962,
      mdsStress1: 0.114,
      topSignaturesByState: {
        'Rest_EO': makeSigs(-1.0),
        'Rest_EC': makeSigs(-0.8),
        'Med_EO': makeSigs(1.0),
        'Med_EC': makeSigs(0.9),
      },
      pairwiseMarkers: {
        'Med_EO__vs__Rest_EO': makeSigs(1.0),
        'Med_EC__vs__Rest_EC': makeSigs(0.9),
        'Rest_EO__vs__Rest_EC': makeSigs(-1.0),
        'Med_EO__vs__Med_EC': makeSigs(0.7),
      },
      regionLabels: const ['Frontal', 'Central', 'Parietal', 'Occipital'],
      familyLabels: const ['Oscillatory_PSD', 'Oscillatory_IRASA', 'Connectivity'],
      regionFamilyShap: const [
        [0.02, 0.03, 0.01],
        [0.01, 0.02, 0.02],
        [0.02, 0.04, 0.03],
        [0.01, 0.02, 0.02],
      ],
    );

    final multiRes = MlShapResult(
      analysisMode: 'group',
      spatialMode: '4_region',
      nBlocks: 5,
      nPerms: 200,
      states: const ['Rest_EO', 'Rest_EC', 'Med_EO', 'Med_EC'],
      elapsedS: 1.4,
      outputDir: '/tmp/ml_viewer_test_out',
      subjects: [makeSub('Sub01', 1.0), makeSub('Sub02', 1.4)],
      groupRdm: const [
        [0, 5.4, 9.8, 10.5],
        [5.4, 0, 9.1, 9.5],
        [9.8, 9.1, 0, 3.7],
        [10.5, 9.5, 3.7, 0],
      ],
      groupMdsCoords: const [
        [-4.8, -1.8],
        [-3.8, -5.4],
        [5.4, 2.4],
        [5.7, 5.0],
      ],
      groupMdsR2: 0.971,
      groupMdsStress1: 0.098,
      exportedFiles: const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1200,
            height: 620,
            child: MlShapResultsViewer(result: multiRes),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('State Features (SHAP)'), findsOneWidget);
    expect(find.text('All Features (18)'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Switch through Snapshot 5 (Key Transitions), Snapshot 2 (2D Metric MDS), Snapshot 3 (Polar Impact), and All Features Table
    await tester.tap(find.text('Key Transitions'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('2D Metric MDS'));
    await tester.pumpAndSettle();
    expect(find.text('Include Group Average panel'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Polar Impact'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('All Features (18)'));
    await tester.pumpAndSettle();
    expect(find.text('Showing 18 of 18 features'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Search inside All Features Table
    await tester.enterText(find.widgetWithText(TextField, 'Search feature…'), 'Gamma1_Irasa');
    await tester.pumpAndSettle();
    expect(find.text('Showing 6 of 18 features'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MlShapResultsViewer Window dropdown filters multi-window features cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final mwSigs = <MlFeatureSignature>[
      for (var i = 0; i < 6; i++)
        MlFeatureSignature(
          feature: 'Alpha_PSD [${i.isEven ? '1s' : '4s'}]',
          region: 'Frontal',
          family: 'Oscillatory_PSD',
          hedgesG: 1.5 - i * 0.1,
          signedShap: 0.04 - i * 0.002,
          absShap: 0.04 - i * 0.002,
          pValue: 0.002,
          qValue: 0.008,
        ),
    ];

    final sub = MlSubjectResult(
      subId: 'SubMW',
      nEpochs: 60,
      nFeatures: 6,
      states: const ['Rest', 'Task'],
      epochCountsByState: const {'Rest': 30, 'Task': 30},
      models: const [
        MlModelMetrics(
          model: 'RandomForest',
          balancedAccuracy: 0.90,
          macroF1: 0.90,
          macroOvrAuc: 0.95,
          blockPermP: 0.01,
          chanceLevel: 0.5,
          confusionMatrix: [[27, 3], [3, 27]],
        ),
      ],
      pairwise: const [
        MlPairwiseContrast(stateA: 'Rest', stateB: 'Task', rmsZShift: 1.3, crossnobisD: 5.0, sumAbsG: 8.0, pairwiseAucMean: 0.92, nFdrSig: 6),
      ],
      rdmMatrix: const [[0, 5], [5, 0]],
      mdsCoords: const [[-2.5, 0], [2.5, 0]],
      mdsR2: 1.0,
      mdsStress1: 0.0,
      topSignaturesByState: {'Rest': mwSigs, 'Task': mwSigs},
      pairwiseMarkers: {'Rest__vs__Task': mwSigs},
      regionLabels: const ['Frontal'],
      familyLabels: const ['Oscillatory_PSD'],
      regionFamilyShap: const [[0.03]],
    );

    final mwRes = MlShapResult(
      analysisMode: 'single_subject',
      spatialMode: '4_region',
      nBlocks: 5,
      nPerms: 20,
      states: const ['Rest', 'Task'],
      elapsedS: 0.5,
      outputDir: '/tmp/ml_mw_viewer_out',
      subjects: [sub],
      groupRdm: const [[0, 5], [5, 0]],
      groupMdsCoords: const [[-2.5, 0], [2.5, 0]],
      exportedFiles: const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 1200, height: 620, child: MlShapResultsViewer(result: mwRes)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All windows'), findsOneWidget);
    await tester.tap(find.text('All Features (6)'));
    await tester.pumpAndSettle();
    expect(find.text('Showing 6 of 6 features'), findsOneWidget);

    await tester.tap(find.text('All windows').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('4s').last);
    await tester.pumpAndSettle();
    expect(find.text('Showing 3 of 6 features'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Rust ML & TreeSHAP uses ALL 5 extraction windows as distinct features on Girish/Testbin', () async {
    const pRest = '/Users/arunsasidharan/EEGdata/EEG_analysis_demo/Girish/Testbin/Girish_02_PreTaskRestEC_20210412_clean.features.csv';
    const pTask = '/Users/arunsasidharan/EEGdata/EEG_analysis_demo/Girish/Testbin/Girish_03_WMTask01_20210412_clean.features.csv';
    if (!File(pRest).existsSync() || !File(pTask).existsSync()) {
      return;
    }

    final tmpDir = await Directory.systemTemp.createTemp('ml_shap_girish_mw_');
    try {
      final res = await MlShapJobRunner.runNativeJob(
        analysisMode: 'single_subject',
        outputDir: tmpDir.path,
        spatialMode: '4_region',
        nBlocks: 5,
        nPerms: 20,
        inputs: [
          MlSubjectRecordingInput(
            subId: 'Girish',
            csvPath: pRest,
            markers: const [],
            segments: [MlSegmentSpec(state: 'RestEC', mode: 'manual', startS: 0.0, endS: 120.0)],
          ),
          MlSubjectRecordingInput(
            subId: 'Girish',
            csvPath: pTask,
            markers: const [],
            segments: [MlSegmentSpec(state: 'WMTask01', mode: 'manual', startS: 0.0, endS: 180.0)],
          ),
        ],
      );
      expect(res.subjects, hasLength(1));
      final sub = res.subjects.first;
      // 5 windows across ~80+ features x 4 regions should yield well over 1000 features!
      expect(sub.nFeatures, greaterThan(1000));
      final sigs = sub.topSignaturesByState['WMTask01'] ?? const <MlFeatureSignature>[];
      final names = {for (final s in sigs) s.feature};
      expect(names.contains('Analysis_Window_s'), isFalse);
      for (final tag in ['[1s]', '[2s]', '[4s]', '[8s]', '[16s]']) {
        expect(names.any((n) => n.endsWith(tag)), isTrue, reason: 'Expected features from window $tag');
      }
      expect(names.contains('Delta_DFA_short [4s]'), isTrue);
      expect(names.contains('Delta_DFA_short [8s]'), isTrue);
      expect(names.contains('Delta_DFA_short [16s]'), isTrue);
      expect(sub.pairwiseMarkers['RestEC__vs__WMTask01'], hasLength(sub.nFeatures));
      for (final m in sub.models) {
        expect(m.balancedAccuracy.isFinite, isTrue);
      }
      expect(res.elapsedS, lessThan(25.0));
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });

  test('Rust ML & TreeSHAP runs 11-recording multi-window 500-perm Girish/Testbin fast without 63% stall', () async {
    const dirPath = '/Users/arunsasidharan/EEGdata/EEG_analysis_demo/Girish/Testbin';
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      return;
    }
    final files = dir
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .where((p) => p.endsWith('.features.csv'))
        .toList()
      ..sort();
    if (files.length < 11) {
      return;
    }

    final tmpDir = await Directory.systemTemp.createTemp('ml_shap_girish_11rec_');
    final progressTicks = <(double, String)>[];
    try {
      final inputs = <MlSubjectRecordingInput>[];
      for (var i = 0; i < files.length; i++) {
        inputs.add(
          MlSubjectRecordingInput(
            subId: 'Girish',
            csvPath: files[i],
            markers: const [],
            segments: [
              MlSegmentSpec(
                state: 'State${(i + 1).toString().padLeft(2, '0')}',
                mode: 'manual',
                startS: 10.0,
                endS: 115.0,
              ),
            ],
          ),
        );
      }

      final res = await MlShapJobRunner.runNativeJob(
        analysisMode: 'single_subject',
        outputDir: tmpDir.path,
        spatialMode: '4_region',
        nBlocks: 5,
        nPerms: 500,
        inputs: inputs,
        onProgress: (p, msg) => progressTicks.add((p, msg)),
      );

      expect(res.subjects, hasLength(1));
      final sub = res.subjects.first;
      expect(sub.states, hasLength(files.length));
      expect(sub.nFeatures, greaterThan(1000));
      expect(res.elapsedS, lessThan(30.0));
      for (final m in sub.models) {
        expect(m.balancedAccuracy.isFinite, isTrue);
        expect(m.macroOvrAuc.isFinite, isTrue);
        expect(m.blockPermP, isNotNull);
        expect(m.blockPermP!.isFinite, isTrue);
      }
      final permUpdates = progressTicks
          .where((e) => e.$2.contains('Block permutations'))
          .toList();
      expect(
        permUpdates.length,
        greaterThanOrEqualTo(5),
        reason: 'Permutation progress should stream smoothly instead of sticking at 63%',
      );
      expect(progressTicks.any((e) => e.$1 > 0.70), isTrue);
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });
}
