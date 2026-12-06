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

  test('ANGEL PsychoPy alignment achieves full numerical parity with align_angel_edf_markers.py', () async {
    const baseDir = '/Users/arunsasidharan/EEGdata/Pragya_DST/Pre Processed Data';
    final edfFile = File('$baseDir/FA6590B2_1-1+_prepared_eeg_mapped_clean.edf');
    final markersFile = File('$baseDir/angel_lokeshwari_m_pre_28_11_1_20261128_143047_markers.csv');
    final trialsFile = File('$baseDir/angel_lokeshwari_m_pre_28_11_1_20261128_143047.csv');

    if (!edfFile.existsSync() || !markersFile.existsSync() || !trialsFile.existsSync()) {
      markTestSkipped('Pragya_DST reference dataset not present on this machine.');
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
