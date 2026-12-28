// Test that the Licences dialog opens and shows notices & Flutter licences button.
import 'package:ccs_eeg_app/src/licences_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Licences dialog opens with tabs and Flutter licences button', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showAppLicencesDialog(context),
              child: const Text('Open Licences'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Licences'));
    await tester.pumpAndSettle();

    expect(find.text('Licences & Third-Party Notices'), findsOneWidget);
    expect(find.text('Third-Party Notices'), findsOneWidget);
    expect(find.text('Full Licence Texts'), findsOneWidget);
    expect(find.text('Flutter & package licences'), findsOneWidget);
  });
}
