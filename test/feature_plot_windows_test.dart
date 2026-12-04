import 'dart:io';

import 'package:ccs_eeg_app/src/topostats/topostats_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('window filtering precedes the epoch pivot and time assignment', () {
    final dir = Directory.systemTemp.createTempSync('feature_plot_windows_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/mixed.features.csv')
      ..writeAsStringSync(
        'Chan,Epoch,Gamma,epoch_end_s,Analysis_Window_s\n'
        'Fz,1,101,1,1\n'
        'Fz,2,102,2,1\n'
        'Fz,3,103,3,1\n'
        'Fz,1,401,4,4\n'
        'Fz,2,402,8,4\n',
      );
    expect(featureAnalysisWindowLengths(file.path), [1, 4]);
    expect(numericFeatureColumns(file.path), ['Gamma']);
    final one = parseFeatureCsv(file.path, ['Gamma'], ['Fz']);
    final four = parseFeatureCsv(
      file.path, ['Gamma'], ['Fz'], analysisWindowSeconds: 4,
    );
    expect(one.values['Gamma'], [101, 102, 103]);
    expect(one.epochEndSeconds.values, [1, 2, 3]);
    expect(four.values['Gamma'], [401, 402]);
    expect(four.epochEndSeconds.values, [4, 8]);
    const settings = TopoStatsSettings();
    expect(settings.copyWith(analysisWindowSeconds: 1.0).statsKey([file.path]),
        isNot(settings.copyWith(analysisWindowSeconds: 4.0).statsKey([file.path])));
  });

  final folder = Platform.environment['CCS_WINDOW_PLOT_TEST_FOLDER'];
  test('Testbin uses a monotonic time axis for every extraction duration', () {
    final files = Directory(folder!).listSync().whereType<File>()
        .where((file) => file.path.endsWith('.features.csv')).toList();
    expect(files, hasLength(4));
    for (final file in files) {
      final durations = featureAnalysisWindowLengths(file.path);
      expect(durations, [1, 2, 4, 8, 16]);
      final channels = detectChannels(file.path);
      for (final seconds in durations) {
        final parsed = parseFeatureCsv(file.path, ['Gamma1_Irasa'], channels,
            analysisWindowSeconds: seconds);
        final epochs = parsed.epochs['Gamma1_Irasa']!;
        expect(epochs.length, greaterThan(1));
        final times = [for (final epoch in epochs) parsed.epochEndSeconds[epoch]!];
        for (var i = 1; i < times.length; i++) {
          expect(times[i], greaterThan(times[i - 1]));
        }
      }
    }
  }, skip: folder == null);
}
