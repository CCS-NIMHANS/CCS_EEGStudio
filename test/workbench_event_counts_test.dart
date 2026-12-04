import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:ccs_eeg_app/src/erp/erp_workbench_view.dart';
import 'package:ccs_eeg_app/src/erp/workbench_event_counts.dart';

void main() {
  testWidgets(
    'continuous BrainVision markers do not show false empty conditions',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ErpWorkbenchView(
              batchMode: true,
              initialInspection: {
                'files': [
                  {
                    'path': '/tmp/custom.edf',
                    'is_epoched': false,
                    'marker_counts': {'S 51': 400, 'S 52': 100, 'S 55': 500},
                    'profile': {
                      'task': 'Custom',
                      'component_name': 'Custom',
                      'a_name': 'Standard',
                      'b_name': 'Deviant',
                      'a_codes': ['51'],
                      'b_codes': ['52'],
                      'roi': ['Cz'],
                      'epoch': [-0.2, 0.5],
                      'baseline': [-0.2, 0.0],
                      'window': [0.05, 0.15],
                      'polarity': -1.0,
                    },
                  },
                ],
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('erp-stage-1')));
      await tester.pumpAndSettle();
      expect(
        find.text('Standard Event Codes (comma-separated)'),
        findsOneWidget,
      );
      expect(find.text('No matching events in recording'), findsNothing);
      expect(
        find.textContaining('condition(s) have no matching events'),
        findsNothing,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('erp-choose-recorded-events')));
      await tester.tap(find.byKey(const ValueKey('erp-choose-recorded-events')));
      await tester.pumpAndSettle();
      expect(find.text('Choose the recorded stimulus codes'), findsOneWidget);
      await tester.tap(find.text('Apply event mapping')); await tester.pumpAndSettle();
      expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'S 51'), findsOneWidget);
      expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'S 52'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('erp-toggle-workflow'))); await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('erp-stage-1')), findsNothing);
      expect(find.byKey(const ValueKey('erp-open-saved-analysis')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('erp-toggle-workflow'))); await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('erp-stage-1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'BrainVision aliases match native ERP counts without double counting',
    () {
      expect(
        workbenchConditionCount(
          {'S 51': 400, 'Stimulus/S  051': 10, 'S 52': 100, 'S 151': 7},
          ['51', 'S51', 'Stimulus/S 51'],
          savedEpochs: false,
        ),
        410,
      );
      expect(
        workbenchConditionCount(
          {'S 51': 400, 'S 52': 100},
          ['52'],
          savedEpochs: false,
        ),
        100,
      );
    },
  );

  test('filename MMN preset does not match custom 51/52 stimulus codes', () {
    expect(
      workbenchConditionCount(
        {'S 51': 400, 'S 52': 100, 'S 80': 1},
        ['70'],
        savedEpochs: false,
      ),
      0,
    );
    expect(
      workbenchConditionCount(
        {'S 51': 400, 'S 52': 100, 'S 80': 1},
        ['80'],
        savedEpochs: false,
      ),
      1,
    );
  });

  test('saved condition labels retain exact identities', () {
    final inventory = <String, dynamic>{'51': 2, 'S 51': 4, 'Standard': 400};
    expect(workbenchConditionCount(inventory, ['51'], savedEpochs: true), 2);
    expect(
      workbenchConditionCount(inventory, [
        'Standard',
        'Standard',
      ], savedEpochs: true),
      400,
    );
    expect(
      workbenchConditionCount(inventory, ['standard'], savedEpochs: true),
      0,
    );
  });

  test('text labels and slash-qualified labels match without substrings', () {
    expect(
      workbenchConditionCount(
        {'Stimulus/Oddball': 10, 'NotOddball': 4, 'New Segment': 1},
        ['oddball'],
        savedEpochs: false,
      ),
      10,
    );
    expect(workbenchConditionCount({'S 51': 400}, [''], savedEpochs: false), 0);
  });
}
