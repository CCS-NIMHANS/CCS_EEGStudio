import 'dart:io';

import 'package:ccs_eeg_app/src/models.dart';
import 'package:ccs_eeg_app/src/report/feature_report.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('legacy removed methods compatibility', () {
    test(
      'old settings JSON with all 5 removed methods loads disabled with one warning',
      () {
        final legacyJson = <String, dynamic>{
          'downsample': true,
          'downsample_freq': 250,
          'filter': true,
          'low_hz': 0.5,
          'high_hz': 40,
          'notch_hz': 50,
          'badchannel': true,
          'interpolate': true,
          'gedai': true,
          'gedai_threshold': 'auto',
          'asr_mode': 'correct',
          'asr_cutoff': 20,
          'muscle_method': 'wica',
          'icanclean': true,
          'dfa_fei': true,
          'dfa_fei_window_seconds': 30,
          'dfa_fei_short_epoch': true,
        };

        final cfg = AnalysisConfig()..applyPreprocessingJson(legacyJson);
        expect(cfg.muscleMethod, 'none');
        expect(cfg.dfa, isTrue);
        expect(cfg.dfaWindowSeconds, 30);
        expect(cfg.dfaShortEpoch, isTrue);
        final warning = cfg.removedMethodsWarning;
        expect(warning, isNotNull);
        for (final name in ['GEDAI', 'ASR', 'wICA', 'iCanClean', 'fE/I']) {
          expect(warning, contains(name));
        }

        final opts = PreprocessingOptions.fromJson(legacyJson);
        expect(opts.muscleMethod, 'none');
        expect(opts.removedMethodsWarning, isNotNull);
        for (final name in ['GEDAI', 'ASR', 'wICA', 'iCanClean', 'fE/I']) {
          expect(opts.removedMethodsWarning, contains(name));
        }
      },
    );

    test('muscle_method=icanclean is coerced to none with a warning', () {
      final legacyJson = <String, dynamic>{
        'muscle_method': 'icanclean',
      };
      final cfg = AnalysisConfig()..applyPreprocessingJson(legacyJson);
      expect(cfg.muscleMethod, 'none');
      expect(cfg.removedMethodsWarning, contains('iCanClean'));

      final opts = PreprocessingOptions.fromJson(legacyJson);
      expect(opts.muscleMethod, 'none');
      expect(opts.removedMethodsWarning, contains('iCanClean'));
    });

    test('legacy feature CSV with Alpha_fEI and dfa_fei metadata loads cleanly', () {
      final dir = Directory.systemTemp.createTempSync('legacy-fei-csv-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final csvFile = File('${dir.path}${Platform.pathSeparator}legacy.csv')
        ..writeAsStringSync(
          'Chan,Epoch,Alpha_DFA,Alpha_fEI,dfa_fei_window_s,dfa_fei_context_start_s,dfa_fei_context_end_s\n'
          'Fz,0,0.72,0.98,60,0,60\n'
          'Cz,0,0.68,1.01,60,0,60\n'
          'Fz,1,0.75,0.95,60,2,62\n'
          'Cz,1,0.70,0.99,60,2,62\n',
        );

      final channels = detectChannels(csvFile.path);
      expect(channels, containsAll(['Fz', 'Cz']));

      final cols = numericFeatureColumns(csvFile.path);
      expect(cols, containsAll(['Alpha_DFA', 'Alpha_fEI']));
      expect(cols, isNot(contains('dfa_fei_window_s')));

      final parsed = parseFeatureCsv(csvFile.path, cols, channels);
      expect(parsed.values['Alpha_DFA'], isNotNull);
      expect(parsed.values['Alpha_fEI'], isNotNull);
      expect(featureFamily('Alpha_DFA'), 'dfa_fei');
      expect(featureFamily('Alpha_fEI'), 'dfa_fei');
    });
  });
}
