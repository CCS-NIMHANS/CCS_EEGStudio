import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ccs_eeg_app/src/batch_channels.dart';
import 'package:ccs_eeg_app/src/models.dart';

void main() {
  EegRecording recording(
    List<String> labels, {
    List<String> stages = const [],
  }) => EegRecording(
    path: 'input.ccseeg',
    format: 'ccseeg',
    sampleRate: 200,
    labels: labels,
    preview: [
      for (var i = 0; i < labels.length; i++)
        Float32List.fromList([i.toDouble()]),
    ],
    sampleCount: 1,
    completedStages: stages,
  );

  test('numbered channels use their number rather than their row position', () {
    final mapping = BatchChannels(
      {},
      byIndex: {1: 'Fp1', 2: 'Fp2', 3: 'C3', 4: 'C4'},
    );
    final result = mapping.apply(
      recording(['Ch99', 'Ch4', 'Ch2', 'Ch1', 'Ch3', 'ECG']),
    );
    expect(result.labels, ['C4', 'Fp2', 'Fp1', 'C3']);
    expect(result.preview.map((v) => v.single), [1, 2, 3, 4]);
  });

  test(
    'named channels retain identity when a numbered montage is reordered',
    () {
      final mapping = BatchChannels(
        {'Ch1': 'Fp1', 'Ch2': 'Fp2', 'Ch3': 'C3', 'Ch4': 'C4'},
        byIndex: {1: 'Fp1', 2: 'Fp2', 3: 'C3', 4: 'C4'},
      );
      final result = mapping.apply(
        recording(['C4', 'EEG C3-Ref', 'Fp2', 'Fp1', 'ECG']),
      );
      expect(result.labels, ['C4', 'C3', 'Fp2', 'Fp1']);
    },
  );

  test('scalp mapping preserves custom source atlas regions', () {
    final source = recording(
      ['Custom ROI 1', 'Custom ROI 2'],
      stages: ['source'],
    );
    expect(
      identical(BatchChannels({'Fp1': 'Fp1'}).apply(source), source),
      isTrue,
    );
  });

  test('batch mapping renames and selects matching samples', () {
    final labels = [
      'EEG Fp1-Ref',
      'EEG Fp2-Ref',
      'EEG C3-Ref',
      'EEG C4-Ref',
      'POL SpO2',
    ];
    final rec = EegRecording(
      path: 'input.edf',
      format: 'edf',
      sampleRate: 200,
      labels: labels,
      preview: [
        for (var i = 0; i < 5; i++)
          Float32List.fromList([i.toDouble(), i + 1.0]),
      ],
      sampleCount: 2,
    );
    final mapping = BatchChannels({
      for (final l in labels)
        l: l.startsWith('EEG ') ? suggestedEegName(l) : '',
    });
    final result = mapping.apply(rec);
    expect(result.labels, ['Fp1', 'Fp2', 'C3', 'C4']);
    expect(result.preview[2], [2, 3]);
    expect(result.format, 'ccseeg');
    expect(result.path, rec.path);
    expect(result.provenance['original_source'], 'input.edf');
    expect(
      () => BatchChannels({labels.first: 'Fp1'}).apply(rec),
      throwsStateError,
    );
    expect(
      () => BatchChannels({for (final l in labels) l: 'Fp1'}).apply(rec),
      throwsStateError,
    );
  });

  test('M1 and M2 map to TP9 and TP10 unless TP9/TP10 already exist', () {
    expect(suggestedEegName('M1'), 'TP9');
    expect(suggestedEegName('M2'), 'TP10');
    expect(suggestedEegName('EEG M1-Ref'), 'TP9');
    expect(suggestedEegName('EEG M2-LE'), 'TP10');
    expect(
      suggestedEegName('M1', existingLabels: ['Fp1', 'TP9', 'M1', 'M2']),
      'M1',
    );
    expect(
      suggestedEegName('M2', existingLabels: ['Fp1', 'TP10', 'M1', 'M2']),
      'M2',
    );
  });

  test('BatchChannels JSON serialization round-trips names and byIndex', () {
    final original = BatchChannels(
      {'M1': 'TP9', 'M2': 'TP10', 'ECG': ''},
      byIndex: {1: 'TP9', 2: 'TP10'},
    );
    final decoded = BatchChannels.fromJson(original.toJson());
    expect(decoded, isNotNull);
    expect(decoded!.names, original.names);
    expect(decoded.byIndex, original.byIndex);
  });
}
