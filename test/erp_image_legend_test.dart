import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/erp/erp_image_panel.dart';
import 'package:ccs_eeg_app/src/erp/interactive_erp_session.dart';
import 'package:ccs_eeg_app/src/models.dart';

void main() {
  testWidgets(
    'ErpImagePanel renders event-group legend chips with condition counts',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final recording = EegRecording(
        path: '/tmp/sample.edf',
        sampleRate: 100.0,
        sampleCount: 400,
        format: 'ccseeg',
        labels: const ['Cz'],
        preview: [
          Float32List.fromList(List<double>.generate(400, (i) => (i % 20) * 0.2)),
        ],
        epochCount: 4,
        pointsPerEpoch: 100,
        epochTmin: -0.2,
        epochLabels: const ['Freq', 'Rare', 'Freq', 'Rare'],
      );
      final session = InteractiveErpSession(recording);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ErpImagePanel(
              session: session,
              channelIndex: 0,
              trialIndices: const [0, 1, 2, 3],
              windowStartMs: 250,
              windowEndMs: 500,
              onToggleReject: (_, _) {},
            ),
          ),
        ),
      );

      expect(find.text('Event groups (left bar):'), findsOneWidget);
      expect(find.text('Freq (n=2)'), findsOneWidget);
      expect(find.text('Rare (n=2)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
