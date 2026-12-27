import 'dart:io';

import 'package:ccs_eeg_app/src/edf_loader.dart';
import 'package:ccs_eeg_app/src/marker_import.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('direct CSV/TSV marker import and generic clock alignment work on synthetic data', () async {
    final tmp = await Directory.systemTemp.createTemp('ccs_marker_test_');
    addTearDown(() => tmp.delete(recursive: true));

    final csvFile = File('${tmp.path}/events.csv');
    final buf = StringBuffer('timestamp_s,label\n');
    final hwMarkers = <EegMarker>[];
    // Synthetic clock: t_edf = 1.0001 * t_psy + 12.5
    for (var i = 0; i < 30; i++) {
      final tPsy = 5.0 + i * 2.0;
      buf.writeln('${tPsy.toStringAsFixed(6)},tone');
      final tEdf = 1.0001 * tPsy + 12.5;
      hwMarkers.add(
        EegMarker(
          type: 'Hardware',
          description: 'MARK ON',
          startSeconds: tEdf,
        ),
      );
    }
    await csvFile.writeAsString(buf.toString());

    final table = await MarkerImportService.readMarkerFile(csvFile.path);
    final direct = MarkerImportService.importDirectMarkers(
      table: table,
      onsetColumn: 'timestamp_s',
      timeUnit: MarkerTimeUnit.seconds,
      sampleRate: 250.0,
      labelColumn: 'label',
    );
    expect(direct.length, 30);

    final aligned = MarkerImportService.runGenericAlignment(
      recordingMarkers: hwMarkers,
      recordingDurationS: 100.0,
      sampleRate: 250.0,
      table: table,
      timestampColumn: 'timestamp_s',
      timeUnit: MarkerTimeUnit.seconds,
      labelColumn: 'label',
      hwTriggerLabel: 'MARK ON',
      anchorLabels: const {'tone'},
    );
    expect(aligned.hwTriggersExplained, 30);
    expect(aligned.slopeA, closeTo(1.0001, 1e-6));
    expect(aligned.interceptBS, closeTo(12.5, 1e-3));
  });

  test('PsychoPy marker alignment achieves numerical parity on optional fixture', () async {
    final baseDir = Platform.environment['CCS_TEST_DATA'] ?? '';
    final edfFile = File('$baseDir/marker_fixture.edf');
    final markersFile = File('$baseDir/marker_fixture_markers.csv');
    final trialsFile = File('$baseDir/marker_fixture_trials.csv');

    if (baseDir.isEmpty || !edfFile.existsSync() || !markersFile.existsSync() || !trialsFile.existsSync()) {
      markTestSkipped('Set CCS_TEST_DATA to run optional marker alignment test.');
      return;
    }

    final loaded = EdfLoader().load(edfFile.path);
    final durationS = loaded.channelSamples.first.length / loaded.sampleRateHz;
    final markersTable = await MarkerImportService.readMarkerFile(markersFile.path);
    final trialsTable = await MarkerImportService.readMarkerFile(trialsFile.path);

    final res = MarkerImportService.runAngelPsychopyAlignment(
      recordingMarkers: loaded.markers,
      recordingDurationS: durationS,
      markersTable: markersTable,
      trialsTable: trialsTable,
    );

    // Exact targets from aligned_markers/alignment_report.json
    expect(res.slopeA, closeTo(0.9999985772547485, 1e-7));
    expect(res.interceptBS, closeTo(-34.113541449616335, 0.0005));
    expect(res.pass1AnchorMatched, 225);
    expect(res.pass2AnchorMatched, 225);
    expect(res.pass2AnchorInliers, 225);
    expect(res.totalHwTriggers, 637);
    expect(res.hwTriggersExplained, 637);
    expect(res.hwTriggersUnexplained, 0);
    expect(res.alignedEvents.length, 3920);
  });
}
