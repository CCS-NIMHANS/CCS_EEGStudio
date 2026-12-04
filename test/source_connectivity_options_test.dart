import 'package:ccs_eeg_app/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  EegRecording source({
    List<String> stages = const [],
    Map<String, dynamic> provenance = const {},
    List<String> labels = const ['custom ROI'],
  }) => EegRecording(
    path: 'recording.ccseeg',
    format: 'ccseeg',
    sampleRate: 200,
    labels: labels,
    preview: const [],
    sampleCount: 0,
    completedStages: stages,
    provenance: provenance,
  );

  test('source identity uses saved provenance and supports custom atlases', () {
    expect(source(stages: ['source']).isSourceSpace, isTrue);
    expect(
      source(
        provenance: {
          'summary': {'source_localized': true},
        },
      ).isSourceSpace,
      isTrue,
    );
    expect(
      source(labels: ['bankssts-lh', 'bankssts-rh']).isSourceSpace,
      isTrue,
    );
    expect(source(labels: ['Fp1', 'Cz']).isSourceSpace, isFalse);
    expect(source(labels: []).isSourceSpace, isFalse);
    expect(source(labels: ['Fp1', 'custom-lh']).isSourceSpace, isFalse);
  });

  test('source extraction disables scalp reference and auxiliary removal', () {
    final cfg = AnalysisConfig()
      ..featureReferenceMode = 'selected'
      ..featureReferenceChannels = ['Cz']
      ..removeNonEeg = true;
    final rec = source(stages: ['source']);
    final options = cfg.toExtractionOptions(
      isSourceSpace: rec.isSourceSpace,
      nonEegChannels: ['custom ROI'],
    );
    expect(options.referenceMode, 'none');
    expect(options.referenceChannels, isEmpty);
    expect(options.removeNonEeg, isFalse);
    expect(options.nonEegChannels, isEmpty);
  });

  test(
    'source method and custom atlas survive preprocessing options serialization',
    () {
      final cfg = AnalysisConfig()
        ..sourceMethod = 'sloreta'
        ..sourceModelPath = '/tmp/hcpex.json.gz';
      final options = cfg.toPreprocessingOptions(sourceLocalizationOnly: true);
      final restored = PreprocessingOptions.fromJson(options.toJson());
      expect(restored.sourceMethod, 'sloreta');
      expect(restored.sourceModelPath, '/tmp/hcpex.json.gz');
    },
  );
  test('GCMI TE and graph choices reach the native options', () {
    final cfg = AnalysisConfig()
      ..gcmi = true
      ..transferEntropy = true
      ..spectralGraph = true
      ..connectivityOutput = 'graph'
      ..graphDensity = .3
      ..teMaxDelay = 10
      ..teSourceHistory = 2
      ..teTargetHistory = 3
      ..teHistoryStep = 2;
    final json = cfg.toExtractionOptions().toJson();
    final info = json['information'] as Map;
    expect(info['gcmi'], true);
    expect(info['te'], true);
    expect(info['spectral_graph'], true);
    expect(info['output'], 'graph');
    expect(info['graph_density'], .3);
    expect(info['te_max_delay'], 10);
    expect(info['te_source_history'], 2);
    expect(info['te_target_history'], 3);
    expect(info['te_history_step'], 2);
    expect(info['te_estimator'], 'time_copula_cmi');
  });
}
