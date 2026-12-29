// Verify legacy saved microstate JSON results containing E-G labels still load cleanly.
import 'package:ccs_eeg_app/src/microstate_analysis.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('legacy microstate result with E-G labels loads cleanly', () {
    final json = <String, dynamic>{
      'selected_states': 7,
      'state_labels': ['A', 'B', 'C', 'D', 'E', 'F', 'G'],
      'channel_labels': ['Fp1', 'Fp2', 'O1', 'O2'],
      'channel_positions': [
        {'label': 'Fp1', 'x': -0.3, 'y': 0.9},
        {'label': 'Fp2', 'x': 0.3, 'y': 0.9},
        {'label': 'O1', 'x': -0.3, 'y': -0.9},
        {'label': 'O2', 'x': 0.3, 'y': -0.9},
      ],
      'prototypes': List.generate(7, (_) => [1.0, -1.0, 0.5, -0.5]),
      'canonical_correlations': [0.92, 0.90, 0.88, 0.87, 0.74, 0.71, 0.65],
      'model_fits': [],
      'recordings': [],
    };
    final result = MicrostateResult.fromJson('/tmp/legacy', json);
    expect(result.selectedStates, 7);
    expect(result.stateLabels, ['A', 'B', 'C', 'D', 'E', 'F', 'G']);
    expect(result.templateSource, isNull);
    expect(result.canonicalCorrelations.length, 7);
    expect(result.canonicalCorrelations[4], closeTo(0.74, 1e-9));
    expect(result.canonicalCorrelations[6], closeTo(0.65, 1e-9));

    final withSource = Map<String, dynamic>.from(json)
      ..['template_source'] = 'custom.set';
    expect(
      MicrostateResult.fromJson('/tmp/new', withSource).templateSource,
      'custom.set',
    );
  });
}
