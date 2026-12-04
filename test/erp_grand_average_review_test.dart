import 'package:ccs_eeg_app/src/erp/grand_average_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('grand-average review shows condition and paired difference maps', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: Builder(builder: (context) => TextButton(
        onPressed: () => GrandAverageLocalizerDialog.show(
          context,
          files: [
            {
              'path': 'demo.edf',
              'subject': 'S01',
              'times': [-.2, 0.0, .1, .2, .8],
              'labels': ['Fz', 'Cz', 'Pz', 'Oz'],
              'condition_names': ['Standard', 'Rare'],
              'profile': {'a_name': 'Standard', 'b_name': 'Rare'},
              'channel_conditions': {
                'Standard': List.generate(4, (_) => [0, 0, 2, 1, 0]),
                'Rare': List.generate(4, (_) => [0, 0, 3, 2, 0]),
              },
            },
          ],
          participantGroups: const {},
          initialRoi: 'Cz', initialStartMs: 50, initialEndMs: 180,
          initialPolarity: -1,
        ),
        child: const Text('Review'),
      )),
    )));
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Review grand average'), findsOneWidget);
    expect(tester.widget<GrandAverageLocalizerDialog>(
      find.byType(GrandAverageLocalizerDialog),
    ).negativeUp, isFalse);
    await tester.tap(find.text('Map: Standard'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Map: Rare − Standard').last);
    await tester.pumpAndSettle();
    expect(find.text('Map: Rare − Standard'), findsOneWidget);
    expect(find.text('Use window and ROI'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
