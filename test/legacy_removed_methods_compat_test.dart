import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ccs_eeg_app/src/extraction_service.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:ccs_eeg_app/src/report/feature_report.dart';
import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('legacy removed methods compatibility', () {
    test(
      'old settings JSON with removed methods disables them with one warning omitting ASR',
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
          'ica_fit_asr_cutoff': 15,
          'muscle_method': 'wica',
          'icanclean': true,
          'dfa_fei': true,
          'dfa_fei_window_seconds': 30,
          'dfa_fei_short_epoch': true,
        };

        final cfg = AnalysisConfig()..applyPreprocessingJson(legacyJson);
        expect(cfg.muscleMethod, 'none');
        expect(cfg.asrMode, 'correct');
        expect(cfg.asrRepairCutoff, 10.0);
        expect(cfg.icaFitRepairCutoff, 7.5);
        expect(cfg.dfa, isTrue);
        expect(cfg.dfaWindowSeconds, 30);
        expect(cfg.dfaShortEpoch, isTrue);
        final warning = cfg.removedMethodsWarning;
        expect(warning, isNotNull);
        for (final name in ['GEDAI', 'wICA', 'iCanClean', 'fE/I']) {
          expect(warning, contains(name));
        }
        expect(warning, isNot(contains('ASR')));
        expect(cfg.asrMigrationNote, isNotNull);
        expect(cfg.asrMigrationNote, contains('10.0'));
        expect(cfg.asrMigrationNote, contains('7.5'));

        final opts = PreprocessingOptions.fromJson(legacyJson);
        expect(opts.muscleMethod, 'none');
        expect(opts.asrMode, 'correct');
        expect(opts.asrRepairCutoff, 10.0);
        expect(opts.icaFitRepairCutoff, 7.5);
        expect(opts.removedMethodsWarning, isNotNull);
        for (final name in ['GEDAI', 'wICA', 'iCanClean', 'fE/I']) {
          expect(opts.removedMethodsWarning, contains(name));
        }
        expect(opts.removedMethodsWarning, isNot(contains('ASR')));
      },
    );

    test('old settings JSON with ASR variant runs standard ASR with a clear note', () {
      final legacyJson = <String, dynamic>{
        'asr_mode': 'correct',
        'asr_cutoff': 20,
        'asr_variant': 'riemannian',
      };
      final cfg = AnalysisConfig()..applyPreprocessingJson(legacyJson);
      expect(cfg.asrMode, 'correct');
      expect(cfg.asrRepairCutoff, 10.0);
      expect(cfg.removedMethodsWarning, isNull);
      expect(cfg.asrMigrationNote, isNotNull);
      expect(cfg.asrMigrationNote, contains('riemannian'));
      expect(cfg.asrMigrationNote, contains('standard ASR'));
    });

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

    test(
      'ASR off/correct/reject preserve or clear markers and timeline_preserved',
      () async {
        final engine = File('bridge/target/release/ccs-eeg-engine');
        if (!engine.existsSync()) return;
        final dir = Directory.systemTemp.createTempSync('asr-e2e-');
        addTearDown(() => dir.deleteSync(recursive: true));
        const rate = 250.0;
        const n = 250 * 20;
        final preview = List.generate(4, (c) {
          final arr = Float32List(n);
          for (var t = 0; t < n; t++) {
            final burst = (t >= 250 * 10 && t < 250 * 11)
                ? (c == 0 ? 300.0 : -260.0)
                : 0.0;
            arr[t] = (2.0 * (t % 25) / 25.0 - 1.0) + burst;
          }
          return arr;
        });
        final rec = EegRecording(
          path: '${dir.path}/input.ccseeg',
          sampleRate: rate,
          labels: const ['Fp1', 'Fp2', 'Cz', 'Pz'],
          preview: preview,
          sampleCount: n,
          format: 'ccseeg',
          markers: const [
            EegMarker(type: 'Event', description: 'M1', startSeconds: 4.0),
          ],
        );
        final svc = ExtractionService(enginePath: engine.path);

        final offOut = '${dir.path}/off.ccseeg.json';
        final offRec = await svc.preprocess(
          recording: rec,
          outputPath: offOut,
          options: const PreprocessingOptions(
            downsample: false,
            downsampleFreq: rate,
            filter: false,
            lowHz: 1,
            highHz: 40,
            notchHz: 0,
            badchannel: false,
            interpolate: false,
            asrMode: 'off',
          ),
          onProgress: (_, _) {},
        );
        expect(offRec.sampleCount, n);
        expect(offRec.markers.length, 1);

        final corrOut = '${dir.path}/corr.ccseeg.json';
        final corrRec = await svc.preprocess(
          recording: rec,
          outputPath: corrOut,
          options: const PreprocessingOptions(
            downsample: false,
            downsampleFreq: rate,
            filter: false,
            lowHz: 1,
            highHz: 40,
            notchHz: 0,
            badchannel: false,
            interpolate: false,
            asrMode: 'correct',
            asrRepairCutoff: 10.0,
          ),
          onProgress: (_, _) {},
        );
        expect(corrRec.sampleCount, n);
        expect(corrRec.markers.length, 1);

        final rejOut = '${dir.path}/rej.ccseeg.json';
        final rejRec = await svc.preprocess(
          recording: rec,
          outputPath: rejOut,
          options: const PreprocessingOptions(
            downsample: false,
            downsampleFreq: rate,
            filter: false,
            lowHz: 1,
            highHz: 40,
            notchHz: 0,
            badchannel: false,
            interpolate: false,
            asrMode: 'reject',
            asrRepairCutoff: 10.0,
          ),
          onProgress: (_, _) {},
        );
        expect(rejRec.sampleCount, lessThan(n));
        expect(rejRec.markers, isEmpty);
        final hist = jsonDecode(
          File('$rejOut.ccshistory').readAsStringSync(),
        ) as Map<String, dynamic>;
        expect(hist['timeline_preserved'], isFalse);
      },
    );
  });
}
