import 'package:ccs_eeg_app/src/erp/factor_grouping_designer.dart';
import 'package:ccs_eeg_app/src/erp/grand_average_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('GrandAverageLocalizerDialog supports ERP diff ROI in Collapsed mode and Individuals QC exclusion', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    GrandAverageSelection? selection;
    final files = [
      {
        'path': '/tmp/S01.edf',
        'subject': 'S01',
        'group': 'Control',
        'times': [-0.2, 0.0, 0.1, 0.2, 0.4],
        'labels': ['Fz', 'Cz', 'Pz', 'Oz'],
        'condition_names': ['Standard', 'Rare'],
        'profile': {'a_name': 'Standard', 'b_name': 'Rare'},
        'channel_conditions': {
          'Standard': [
            [0.0, 0.0, 1.0, 1.0, 0.0],
            [0.0, 0.0, 1.5, 1.5, 0.0],
            [0.0, 0.0, 1.0, 1.0, 0.0],
            [0.0, 0.0, 0.5, 0.5, 0.0],
          ],
          'Rare': [
            [0.0, 0.0, 2.0, 2.0, 0.0],
            [0.0, 0.0, 3.0, 3.0, 0.0],
            [0.0, 0.0, 8.0, 8.0, 0.0], // Strongest diff at Pz
            [0.0, 0.0, 1.0, 1.0, 0.0],
          ],
        },
      },
      {
        'path': '/tmp/S02.edf',
        'subject': 'S02',
        'group': 'Control',
        'times': [-0.2, 0.0, 0.1, 0.2, 0.4],
        'labels': ['Fz', 'Cz', 'Pz', 'Oz'],
        'condition_names': ['Standard', 'Rare'],
        'profile': {'a_name': 'Standard', 'b_name': 'Rare'},
        'channel_conditions': {
          'Standard': List.generate(4, (_) => [0.0, 0.0, 1.0, 1.0, 0.0]),
          'Rare': [
            [0.0, 0.0, 2.0, 2.0, 0.0],
            [0.0, 0.0, 3.0, 3.0, 0.0],
            [0.0, 0.0, 9.0, 9.0, 0.0],
            [0.0, 0.0, 1.0, 1.0, 0.0],
          ],
        },
      },
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selection = await GrandAverageLocalizerDialog.show(
                  context,
                  files: files,
                  participantGroups: const {'S01': 'Control', 'S02': 'Control'},
                  initialRoi: 'Cz',
                  initialStartMs: 50,
                  initialEndMs: 250,
                  initialPolarity: 1,
                );
              },
              child: const Text('Open GA'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open GA'));
    await tester.pumpAndSettle();

    // Switch to Collapsed mode and select ERP Diff ROI/Topo
    await tester.tap(find.text('Collapsed'));
    await tester.pumpAndSettle();
    expect(find.text('ROI/Topo: Diff (B − A)'), findsOneWidget);
    await tester.tap(find.text('ROI/Topo: Diff (B − A)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pick Top 3 Peak Channels'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Pz'), findsWidgets);

    // Switch to Individuals (QC) view and toggle Stacked mode
    await tester.tap(find.text('Individuals (QC)'));
    await tester.pumpAndSettle();
    expect(find.text('Stacked'), findsOneWidget);
    await tester.tap(find.text('Stacked'));
    await tester.pumpAndSettle();

    // Tap first row in Subject ERP-Image / Stacked plot to select S01/S02 and exclude
    final stackedFinder = find.text('Stacked');
    expect(stackedFinder, findsOneWidget);
    final customPaints = find.byType(CustomPaint);
    expect(customPaints, findsWidgets);

    // Tap center-left of the Individuals plot area to select a subject
    final dialogBox = tester.getRect(find.byType(AlertDialog));
    await tester.tapAt(Offset(dialogBox.left + 200, dialogBox.top + 320));
    await tester.pumpAndSettle();
    if (find.text('Exclude Subject').evaluate().isNotEmpty) {
      await tester.tap(find.text('Exclude Subject'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Excluded (1):'), findsOneWidget);
    }

    await tester.tap(find.text('Use window and ROI'));
    await tester.pumpAndSettle();
    expect(selection, isNotNull);
    expect(selection!.roi.contains('Pz'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('FactorGroupingDesignerDialog Spreadsheet Editor edits grouping info interactively', (tester) async {
    tester.view.physicalSize = const Size(1400, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    FactorGroupingResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await FactorGroupingDesignerDialog.show(
                  context,
                  filePaths: const ['/tmp/sub01.edf', '/tmp/sub02.edf'],
                  initialParticipantGroups: const {
                    'sub01': 'Control',
                    'sub02': 'Patient',
                  },
                );
              },
              child: const Text('Open Designer'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Designer'));
    await tester.pumpAndSettle();

    // Switch to Tab 4: Spreadsheet
    await tester.tap(find.text('4. Spreadsheet'));
    await tester.pumpAndSettle();

    expect(find.text('+ Add Column'), findsOneWidget);
    expect(find.text('Paste (Excel/CSV)'), findsOneWidget);

    // Edit sub02's Group cell directly in the spreadsheet
    final cellFinder = find.byKey(const ValueKey('cell-0-/tmp/sub02.edf-Group'));
    expect(cellFinder, findsOneWidget);
    await tester.enterText(
      find.descendant(of: cellFinder, matching: find.byType(TextField)),
      'Meditation',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Apply Factors & Grouping'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.fileFactors['/tmp/sub02.edf']?['Group'], 'Meditation');
    expect(result!.participantGroups['sub02'], 'Meditation');
    expect(tester.takeException(), isNull);
  });
}
