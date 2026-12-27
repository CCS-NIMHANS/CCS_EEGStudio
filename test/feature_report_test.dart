// Renders the new per-recording feature report and the batch TopoStats
// outputs on the Study pilot data (skipped when the data is absent).

import 'dart:io';

import 'package:ccs_eeg_app/src/recording_loader.dart';
import 'package:ccs_eeg_app/src/report/feature_report.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_batch.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _testData = Platform.environment['CCS_TEST_DATA'] ?? '';
final _analysis = _testData;
final _out = _testData.isEmpty ? '' : '$_testData/Figures_TopoStats_Dart';

Future<void> _loadFont() async {
  final f = FontLoader('DejaVuSans')
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File('assets/fonts/DejaVuSans.ttf').readAsBytesSync(),
        ),
      ),
    );
  await f.load();
}

void main() {
  final has = _analysis.isNotEmpty && Directory(_analysis).existsSync();

  testWidgets(
    'feature report PDF',
    (tester) async {
      await tester.runAsync(() async {
        await _loadFont();
        Directory(_out).createSync(recursive: true);
        final stem = '$_analysis/sample_clean';
        final rec = await RecordingLoader().load('$stem.ccseeg.json');
        final sw = Stopwatch()..start();
        await writeFeatureReport(
          outputPath: '$_out/sample_features_report.pdf',
          csvPath: '$stem.features.csv',
          recording: rec,
        );
        // ignore: avoid_print
        print(
          'report ${sw.elapsedMilliseconds} ms, '
          '${File('$_out/sample_features_report.pdf').lengthSync()} bytes',
        );
      });
    },
    skip: !has,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'batch TopoStats outputs',
    (tester) async {
      await tester.runAsync(() async {
        await _loadFont();
        final csvs =
            Directory(_analysis)
                .listSync()
                .map((e) => e.path)
                .where((p) => p.endsWith('_clean.features.csv'))
                .toList()
              ..sort();
        final sw = Stopwatch()..start();
        final out = await generateTopoStatsFigures(
          csvPaths: csvs,
          outputDir: '$_out/batch',
          onProgress: (p, m) {
            // ignore: avoid_print
            if (m.isNotEmpty) print(m);
          },
        );
        // ignore: avoid_print
        print('batch: ${out.length} figures in ${sw.elapsedMilliseconds} ms');
        expect(out, isNotEmpty);
      });
    },
    skip: !has,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
