import 'dart:convert';
import 'dart:io';

import 'package:ccs_eeg_app/src/ml_shap_engine.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('TopoStatsView loads CSVs via top-level isolates, computes figure, and opens ML dock', (tester) async {
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tmp = await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('topostats_widget_open_');
      final f1 = File('${dir.path}/01_Sub99_PreRest.features.csv');
      final f2 = File('${dir.path}/02_Sub99_Meditation.features.csv');
      final chans = ['Fp1', 'Fp2', 'F3', 'Fz', 'F4', 'C3', 'Cz', 'C4', 'P3', 'Pz', 'P4', 'O1', 'O2'];

      for (final entry in [(f1, 0.20, 'S120'), (f2, 0.42, 'C1')]) {
        final sb = StringBuffer()
          ..writeln('Chan,Epoch,epoch_start_s,epoch_end_s,Gamma1_Irasa,Alpha_PSD,event_markers');
        for (var ep = 0; ep < 130; ep++) {
          final t0 = ep * 2.0;
          final t1 = t0 + 2.0;
          final evJson = ep == 5
              ? jsonEncode([
                  {'type': 'Comment', 'label': entry.$3, 'onset_s': t0, 'duration_s': 0.0},
                ])
              : '';
          final evCell = evJson.isEmpty ? '' : '"${evJson.replaceAll('"', '""')}"';
          for (var ci = 0; ci < chans.length; ci++) {
            final g = entry.$2 + 0.02 * ((ep + ci) % 5);
            final a = 0.8 - entry.$2 + 0.03 * (ep % 4);
            sb.writeln('${chans[ci]},$ep,$t0,$t1,$g,$a,$evCell');
          }
        }
        await entry.$1.writeAsString(sb.toString());
      }
      return dir;
    });
    final f1 = File('${tmp!.path}/01_Sub99_PreRest.features.csv');
    final f2 = File('${tmp.path}/02_Sub99_Meditation.features.csv');
    addTearDown(() => tester.runAsync(() async {
      if (await tmp.exists()) {
        await tmp.delete(recursive: true);
      }
    }));

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TopoStatsView(
              featureFilePaths: [f1.path, f2.path],
              initialSettings: const TopoStatsSettings(nPermutations: 20),
            ),
          ),
        ),
      );
      for (var step = 0; step < 30; step++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
        if (find.textContaining('Preparing').evaluate().isEmpty &&
            find.textContaining('Computed').evaluate().isNotEmpty) {
          break;
        }
      }
    });
    await tester.pumpAndSettle(const Duration(milliseconds: 200));

    expect(find.textContaining('Preparing'), findsNothing);
    expect(find.text('No feature CSV yet — run Feature Extraction or pick files'), findsNothing);
    expect(find.textContaining('Failed to load feature CSVs'), findsNothing);
    expect(find.textContaining('PreRest'), findsWidgets);

    // Open ML & SHAP dock and verify saved ML reload restores results & segments
    await tester.runAsync(() async {
      final mlOut = Directory('${tmp.path}/ML_SHAP_Analysis')..createSync(recursive: true);
      final mockRes = MlShapResult(
        analysisMode: 'single_subject',
        spatialMode: '4_region',
        nBlocks: 5,
        nPerms: 20,
        states: const ['Rest', 'Med'],
        elapsedS: 0.4,
        outputDir: mlOut.path,
        subjects: [
          MlSubjectResult(
            subId: 'Sub99',
            nEpochs: 100,
            nFeatures: 2,
            states: const ['Rest', 'Med'],
            epochCountsByState: const {'Rest': 50, 'Med': 50},
            models: const [
              MlModelMetrics(
                model: 'RandomForest',
                balancedAccuracy: 0.91,
                macroF1: 0.91,
                macroOvrAuc: 0.96,
                blockPermP: 0.005,
                chanceLevel: 0.5,
                confusionMatrix: [[45, 5], [4, 46]],
              ),
            ],
            pairwise: const [
              MlPairwiseContrast(
                stateA: 'Rest',
                stateB: 'Med',
                rmsZShift: 1.4,
                crossnobisD: 6.2,
                sumAbsG: 5.0,
                pairwiseAucMean: 0.94,
                nFdrSig: 2,
              ),
            ],
            rdmMatrix: const [[0, 6.2], [6.2, 0]],
            mdsCoords: const [[-3.1, 0], [3.1, 0]],
            mdsR2: 1.0,
            mdsStress1: 0.0,
            topSignaturesByState: const {
              'Rest': [
                MlFeatureSignature(
                  feature: 'Gamma1_Irasa',
                  region: 'Frontal',
                  family: 'Oscillatory_IRASA',
                  hedgesG: -2.0,
                  signedShap: -0.04,
                  absShap: 0.04,
                  pValue: 0.001,
                  qValue: 0.002,
                ),
              ],
              'Med': [
                MlFeatureSignature(
                  feature: 'Gamma1_Irasa',
                  region: 'Frontal',
                  family: 'Oscillatory_IRASA',
                  hedgesG: 2.0,
                  signedShap: 0.04,
                  absShap: 0.04,
                  pValue: 0.001,
                  qValue: 0.002,
                ),
              ],
            },
            regionLabels: const ['Frontal'],
            familyLabels: const ['Oscillatory_IRASA'],
            regionFamilyShap: const [[0.04]],
          ),
        ],
        groupRdm: const [[0, 6.2], [6.2, 0]],
        groupMdsCoords: const [[-3.1, 0], [3.1, 0]],
        exportedFiles: const [],
      );
      await File('${mlOut.path}/summary.json').writeAsString(jsonEncode(mockRes.toJson()));
      await File('${mlOut.path}/segments_config.json').writeAsString(
        jsonEncode({
          'recordings': [
            {
              'sub_id': 'Sub99',
              'csv_path': f1.path,
              'segments': [
                {'state': 'Rest', 'mode': 'manual', 'start_s': 0.0, 'end_s': 60.0},
              ],
            },
          ],
        }),
      );
    });

    final mlBtn = find.text('ML & SHAP');
    expect(mlBtn, findsOneWidget);
    await tester.tap(mlBtn);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('ML, Out-of-Sample SHAP & Crossnobis'), findsOneWidget);
    expect(find.text('Reload Existing'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.text('Reload Existing'));
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    expect(find.text('State Features (SHAP)'), findsOneWidget);
    expect(find.textContaining('2. Results & Figures (1)'), findsOneWidget);
  });

  testWidgets('TopoStatsView opens real Sub03_TKG03 8-session CSV folder without sticking on Preparing', (tester) async {
    const dirPath =
        '/Users/arunsasidharan/Library/CloudStorage/GoogleDrive-arunsasi84@gmail.com/My Drive/Archived_EEGdata/ThukdamStudy/FromPraerna/Preprocessed_FeaturesExtracted_Gyudmed/Sub03_TKG03_13.11.26/Analysis';
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return;

    final files = dir
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .where((p) => p.endsWith('.features.csv'))
        .toList()
      ..sort();
    if (files.isEmpty) return;

    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TopoStatsView(
              featureFilePaths: files,
              initialSettings: const TopoStatsSettings(nPermutations: 20),
            ),
          ),
        ),
      );
      for (var step = 0; step < 40; step++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await tester.pump();
        if (find.textContaining('Preparing').evaluate().isEmpty &&
            find.textContaining('Computed').evaluate().isNotEmpty) {
          break;
        }
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('Preparing'), findsNothing);
    expect(find.textContaining('Failed to load feature CSVs'), findsNothing);
    expect(find.text('No feature CSV yet — run Feature Extraction or pick files'), findsNothing);
  });

  testWidgets('TopoStatsView switches features reliably on multi-window Girish/Testbin (11 recordings)', (tester) async {
    const dirPath = '/Users/arunsasidharan/EEGdata/EEG_analysis_demo/Girish/Testbin';
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return;

    final files = dir
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .where((p) => p.endsWith('.features.csv'))
        .toList()
      ..sort();
    if (files.isEmpty) return;

    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TopoStatsView(
              featureFilePaths: files,
              initialSettings: const TopoStatsSettings(nPermutations: 10),
            ),
          ),
        ),
      );
      for (var step = 0; step < 50; step++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await tester.pump();
        if (find.textContaining('Preparing').evaluate().isEmpty &&
            find.textContaining('Computed').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.textContaining('share no extraction window length'), findsNothing);
      expect(find.text('Gamma1_Irasa'), findsWidgets);

      // Select all 11 recordings and switch feature from Gamma1_Irasa -> Beta2_Irasa (Previous feature)
      await tester.tap(find.text('Select all'));
      await tester.pump();
      await tester.tap(find.byTooltip('Previous feature'));
      for (var step = 0; step < 50; step++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
        if (find.textContaining('Computed').evaluate().isNotEmpty &&
            find.textContaining('Computing').evaluate().isEmpty &&
            find.text('Beta2_Irasa').evaluate().isNotEmpty) {
          break;
        }
      }
    });
    await tester.pump();

    expect(find.textContaining('share no extraction window length'), findsNothing);
    // kReferenceFeatureList[1] after Gamma1_Irasa is Beta2_Irasa
    expect(find.text('Beta2_Irasa'), findsWidgets);
  });
}
