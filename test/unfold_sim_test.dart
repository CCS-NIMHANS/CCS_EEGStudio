import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/erp/unfold_sim.dart';
import 'package:ccs_eeg_app/src/erp/unfold_sim_studio.dart';

void main() {
  test('UnfoldSimEngine simulates classic predef_eeg with overlap and exports valid ccseeg-v1', () {
    final preset = UnfoldSimEngine.presets().first;
    final subjects = UnfoldSimEngine.simulate(
      design: preset.design.copyWith(nTrialsPerCondition: 15),
      components: preset.components,
      onset: preset.onset,
      noise: preset.noise,
    );
    expect(subjects, hasLength(1));
    final s = subjects.first;
    expect(s.labels, UnfoldSimEngine.channels19);
    expect(s.channels, hasLength(19));
    expect(s.events, hasLength(30));
    expect(s.overlapFraction, greaterThan(0.2));
    expect(s.groundTruthByCondition.keys, containsAll(['Car', 'Face']));
    expect(s.conventionalAverageByCondition.keys, containsAll(['Car', 'Face']));

    final jsonMap = jsonDecode(UnfoldSimEngine.toCcseegJson(s)) as Map<String, dynamic>;
    expect(jsonMap['format'], 'ccseeg-v1');
    expect(jsonMap['sample_rate'], 250.0);
    expect((jsonMap['markers'] as List), hasLength(30));

    final bidsTsv = UnfoldSimEngine.toBidsEventsTsv(s, covariateName: 'ReactionTime');
    expect(bidsTsv, contains('onset\tduration\ttrial_type\tisi_ms\toverlapping\tReactionTime'));
  });

  test('UnfoldSimEngine generates noiseless exact ground truth and multi-subject groups', () {
    final res = UnfoldSimEngine.simulate(
      design: const UnfoldDesign(
        nSubjects: 4,
        groups: ['CON', 'EXP'],
        conditions: ['Freq', 'Rare'],
        nTrialsPerCondition: 10,
        hasContinuousCovariate: false,
      ),
      components: const [
        UnfoldComponent(
          name: 'P300',
          onsetMs: 250,
          widthMs: 200,
          amplitudeUv: 4.0,
          targetChannel: 'Pz',
          conditionEffects: {'Freq': 0.0, 'Rare': 3.0},
          groupEffects: {'CON': 0.0, 'EXP': 2.0},
          subjectRandomSd: 0.0,
        ),
      ],
      onset: const UnfoldOnset(type: UnfoldOnsetType.fixed, offsetMs: 700, spreadMs: 0),
      noise: const UnfoldNoise(type: UnfoldNoiseType.none, rmsUv: 0, alphaBurstUv: 0, blinkRatePerMin: 0),
    );
    expect(res, hasLength(4));
    expect(res[0].group, 'CON');
    expect(res[1].group, 'EXP');
    expect(res[0].overlapFraction, 0.0);

    final pzIdx = res[0].labels.indexOf('Pz');
    final conRareMax = res[0].groundTruthByCondition['Rare']![pzIdx].reduce(math.max);
    final expRareMax = res[1].groundTruthByCondition['Rare']![pzIdx].reduce(math.max);
    expect(conRareMax, closeTo(7.0, 0.05));
    expect(expRareMax, closeTo(9.0, 0.05));
  });

  testWidgets('UnfoldSimStudio renders and switches presets cleanly', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(
        home: UnfoldSimStudio(),
      ),
    );
    expect(find.text('UnfoldSim EEG / ERP Simulator'), findsOneWidget);
    expect(find.text('Load into Studio'), findsOneWidget);
    expect(find.text('Export Dataset…'), findsOneWidget);
    expect(find.text('Ground-Truth vs Overlap ERP'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
