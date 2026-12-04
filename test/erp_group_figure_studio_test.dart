import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/erp/group_figure_studio.dart';
import 'package:ccs_eeg_app/src/group_statistics_plots.dart';

void main() {
  testWidgets('missing Python exposes actionable and copyable error details', (tester) async {
    final directory = Directory.systemTemp.createTempSync('erp_python_error');
    addTearDown(() => directory.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(1400, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ErpGroupFigureStudio(
      inspection: const {'headers': ['participant_id','Condition'], 'rows': [],
        'factor_levels': {'Condition': ['Standard','Rare']}},
      csvPath: '${directory.path}/measurements.csv',
      config: const StatsPlotLayoutConfig(), levelOrder: const {}, excludedLevels: const {},
      findPython: () async => null,
    )));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Generate publication figures'));
    await tester.tap(find.text('Generate publication figures'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Open / copy error details'));
    await tester.tap(find.text('Open / copy error details')); await tester.pumpAndSettle();
    expect(find.text('ERP plotting error'), findsOneWidget);
    expect(find.textContaining('py -3 -m pip install'), findsOneWidget);
    expect(find.text('Copy details'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'publication studio offers regrouping, model modes and time-frequency parameters',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: ErpGroupFigureStudio(
            inspection: const {
              'headers': ['participant_id', 'group', 'Session', 'Condition'],
              'rows': [],
              'factor_levels': {
                'group': ['ADV', 'CON'],
                'Session': ['03', '05'],
                'Condition': ['Freq', 'Rare'],
              },
            },
            csvPath:
                '${Directory.systemTemp.path}${Platform.pathSeparator}measurements.csv',
            config: const StatsPlotLayoutConfig(
              seriesFactor: 'group',
              facetColFactor: 'Session',
            ),
            levelOrder: const {},
            excludedLevels: const {},
            findPython: () async => null,
          ),
        ),
      );
      expect(find.text('Grouped ERP publication studio'), findsOneWidget);
      expect(find.text('Lines / cohorts'), findsOneWidget);
      await tester.tap(find.text('Conditions + differences'));
      await tester.pumpAndSettle();
      expect(find.text('Conditions to plot:'), findsOneWidget);
      expect(ErpGroupFigureStudio.savedSettingsByFolder.values.any(
        (s) => s.plotDifferences && s.includeConditionErps), isTrue);
      await tester.tap(find.text('ERP grand averages'));
      await tester.pumpAndSettle();
      expect(find.text('rERP coefficients'), findsOneWidget);
      expect(find.text('ML decoding AUC'), findsOneWidget);
      await tester.tap(find.text('ITC (recompute epochs)').last);
      await tester.pumpAndSettle();
      expect(find.text('Minimum Hz'), findsOneWidget);
      expect(find.text('Baseline start ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'publication studio provides interactive window slider and persists arrangements across reopens',
    (tester) async {
      ErpGroupFigureStudio.savedSettingsByFolder.clear();
      await tester.binding.setSurfaceSize(const Size(1400, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final subDir = Directory.systemTemp.createTempSync('studio_persist_');
      addTearDown(() => subDir.deleteSync(recursive: true));
      final csvPath =
          '${subDir.path}${Platform.pathSeparator}measurements.csv';

      Widget buildStudio() => MaterialApp(
        home: ErpGroupFigureStudio(
          inspection: const {
            'headers': ['participant_id', 'group', 'Session', 'Condition'],
            'rows': [],
            'factor_levels': {
              'group': ['ADV', 'CON'],
              'Session': ['03', '05'],
              'Condition': ['Freq', 'Rare'],
            },
          },
          csvPath: csvPath,
          config: const StatsPlotLayoutConfig(
            seriesFactor: 'group',
            facetColFactor: 'Session',
          ),
          levelOrder: const {},
          excludedLevels: const {},
          findPython: () async => null,
        ),
      );

      await tester.pumpWidget(buildStudio());
      expect(find.byType(RangeSlider), findsOneWidget);
      expect(find.textContaining('Interactive window: 300 – 600 ms'), findsOneWidget);
      expect(find.text('Re-measure ERPs & update stats'), findsOneWidget);

      // Edit ROI channels and window fields, and toggle Shade window on waveform
      await tester.enterText(
        find.widgetWithText(TextField, 'ROI channels (comma separated)'),
        'Pz, CP1, CP2',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Window / Topo start (ms)'),
        '250',
      );
      await tester.tap(find.text('Shade window on waveform'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Interactive window: 250 – 600 ms'), findsOneWidget);

      // Replace widget tree (simulate navigating back & reopening studio)
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();
      await tester.pumpWidget(buildStudio());
      await tester.pumpAndSettle();

      expect(find.text('Pz, CP1, CP2'), findsOneWidget);
      expect(find.textContaining('Interactive window: 250 – 600 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
