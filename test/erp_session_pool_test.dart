import 'dart:convert';
import 'dart:io';

import 'package:ccs_eeg_app/src/erp/erp_workbench_view.dart';
import 'package:ccs_eeg_app/src/erp/grouped_grand_average_plot.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pooling keeps session name separate from the repeated participant ID', () async {
    final root = Directory.systemTemp.createTempSync('erp_session_pool_');
    addTearDown(() => root.deleteSync(recursive: true));
    final files = <String>[];
    for (final session in ['Emptiness', 'Meditation', 'Reading']) {
      final folder = Directory('${root.path}/$session')..createSync();
      final file = File('${folder.path}/erp_results.ccserp');
      file.writeAsStringSync(jsonEncode({
        'schema': 'ccs-erp-workbench-v1',
        'files': [{
          'path': '${folder.path}/same-person.edf',
          'subject': 'S01',
          'task': 'Custom',
          'times': [-.2, 0, .2],
          'labels': ['Cz'],
          'condition_names': ['Standard', 'Rare'],
          'condition_waves': {'Standard': [0, 1, 2], 'Rare': [0, 2, 3]},
          'profile': {'roi': ['Cz'], 'window': [0, .2]},
        }],
      }));
      files.add(file.path);
    }
    final result = await loadErpFolderInWorker(files, folderSessions: true);
    final recordings = (result.merged['files'] as List).cast<Map>();
    expect(recordings.map((f) => f['session']), ['Emptiness', 'Meditation', 'Reading']);
    expect(recordings.map((f) => f['subject']).toSet(), {'S01'});
  });

  final pooled = Platform.environment['CCS_TEST_POOLED_ERP'];
  testWidgets('real pooled ERP previews all or one participant by session', (tester) async {
    tester.view.physicalSize = const Size(1700, 1150);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('erp_session_stats_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final input = File(pooled!).copySync('${dir.path}/erp_results.ccserp');
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: ErpWorkbenchView(initialResultPath: input.path, batchMode: true),
    )));
    await tester.pumpAndSettle();
    GroupedGrandAveragePlot plot() =>
        tester.widget<GroupedGrandAveragePlot>(find.byType(GroupedGrandAveragePlot));
    expect(plot().splitFactor, 'Session');
    expect(plot().files.length, 18);
    await tester.tap(find.text('Within subject'));
    await tester.pumpAndSettle();
    expect(plot().files.length, 3);
    expect(plot().files.map((f) => f['session']).toSet(),
        {'Emptiness', 'Meditation', 'Reading'});
    expect(plot().files.map((f) => f['subject']).toSet().length, 1);
    final stats = File('${dir.path}/Details/Group_Statistics/ERP_Custom_conditions_group_input.csv');
    await tester.runAsync(() async {
      await tester.tap(find.text('Continue to statistics…'));
      for (var i = 0; i < 50 && !stats.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    final rows = stats.readAsLinesSync();
    expect(rows, hasLength(37));
    expect(rows.first.split(','), containsAll(['subjid', 'Session', 'Condition']));
    for (final session in ['Emptiness', 'Meditation', 'Reading']) {
      expect(rows.skip(1).where((row) => row.contains(',"$session",')), hasLength(12));
    }

    expect(tester.takeException(), isNull);
  }, skip: pooled == null);
}
