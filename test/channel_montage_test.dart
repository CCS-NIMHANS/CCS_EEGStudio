import 'dart:io';
import 'package:ccs_eeg_app/src/batch_channels.dart';
import 'package:ccs_eeg_app/src/extraction_service.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:ccs_eeg_app/src/recording_loader.dart';
import 'package:ccs_eeg_app/src/topostats/topo_interp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('suggestedEegName cleans prefixes/suffixes, legacy 10-20, and EGI 128/256 labels', () {
    expect(suggestedEegName('EEG Fp1-Ref'), 'Fp1');
    expect(suggestedEegName('EEG t3-LE'), 'T7');
    expect(suggestedEegName('T4-Avg'), 'T8');
    expect(suggestedEegName('T5'), 'P7');
    expect(suggestedEegName('T6'), 'P8');
    expect(suggestedEegName('fcc5h'), 'FCC5h');
    expect(suggestedEegName('VREF'), 'Cz');
    expect(suggestedEegName('E005'), 'E5');
    expect(suggestedEegName('EEG E011-Ref'), 'E11');
    expect(suggestedEegName('E129', egi256: false), 'Cz');
    expect(suggestedEegName('E129', egi256: true), 'E129');
    expect(suggestedEegName('E257', egi256: true), 'Cz');
    expect(suggestedEegName('CBZ'), 'CBz');
    expect(suggestedEegName('ECG'), 'ECG');
  });

  test('isStandard1020Channel and topoPositions locate 10-05, T3/T4/T5/T6, and EGI 128/256 nets', () {
    expect(isStandard1020Channel('FCC5h'), isTrue);
    expect(isStandard1020Channel('CB1'), isTrue);
    expect(isStandard1020Channel('CBZ'), isTrue);
    expect(isStandard1020Channel('F11'), isTrue);
    expect(isStandard1020Channel('F12'), isTrue);
    expect(isStandard1020Channel('FT11'), isTrue);
    expect(isStandard1020Channel('FT12'), isTrue);
    expect(isStandard1020Channel('T3'), isTrue);
    expect(isStandard1020Channel('E005'), isTrue);
    expect(isStandard1020Channel('E250', contextLabels: List.generate(257, (i) => i == 256 ? 'Cz' : 'E${i + 1}')), isTrue);

    final pts1005 = topoPositions(['T3', 'T4', 'T5', 'T6', 'FCC5h', 'CB1']);
    expect(pts1005, hasLength(6));

    final ptsEgi256 = topoPositions(['E005', 'E200', 'E256', 'E257']);
    expect(ptsEgi256, hasLength(4));
  });

  test('real AKNLTP015_ANGEL2.set locates all 129 channels and preprocesses fast with muscle cleaning', () async {
    const setPath = '/Users/arunsasidharan/EEGdata/CCS_MeditationData/SelectedRawData/AKNLTP015_ANGEL2.set';
    if (!File(setPath).existsSync()) {
      return;
    }
    final rec = await RecordingLoader().load(setPath);
    expect(rec.labels.length, 129);
    for (final ch in rec.labels) {
      expect(
        isStandard1020Channel(ch, contextLabels: rec.labels),
        isTrue,
        reason: 'Expected channel $ch to resolve to 10-05 or EGI-128 location',
      );
    }
    expect(topoPositions(rec.labels), hasLength(129));

    const engineBin = 'bridge/target/release/ccs-eeg-engine';
    final service = ExtractionService(
      enginePath: File(engineBin).existsSync() ? engineBin : null,
    );
    final messages = <String>[];
    final tmpDir = await Directory.systemTemp.createTemp('ccs_angel2_prep_test_');
    try {
      final outPath = '${tmpDir.path}${Platform.pathSeparator}clean_angel2.ccseeg';
      final sw = Stopwatch()..start();
      final cleaned = await service.preprocess(
        recording: rec,
        outputPath: outPath,
        options: const PreprocessingOptions(
          downsample: true,
          downsampleFreq: 250,
          filter: true,
          lowHz: 1.0,
          highHz: 40.0,
          notchHz: 50.0,
          badchannel: true,
          gedai: false,
          gedaiEpochSeconds: 2.0,
          gedaiThreshold: 'auto',
          icaMethod: 'none',
          muscleMethod: 'bss_cca',
          asrMode: 'off',
          interpolate: true,
          referenceMode: 'average',
          sourceLocalization: false,
        ),
        selection: const ViewerSelection.empty(),
        onProgress: (_, msg) => messages.add(msg),
      );
      sw.stop();
      expect(sw.elapsed.inSeconds, lessThan(20), reason: 'AKNLTP015_ANGEL2.set took ${sw.elapsed}');
      expect(
        messages.any((m) => m.contains('skipped for epoched input')),
        isFalse,
        reason: 'Single-epoch continuous .set must not skip muscle/ASR: $messages',
      );
      expect(cleaned.sampleRate, closeTo(250.0, 1.0));
      expect(cleaned.labels.length, 129);
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });

  test('128-ch RapidCap datasets resolve all 128 channels (including F11/F12/FT11/FT12/CBZ)', () async {
    const paths = [
      '/Users/arunsasidharan/EEGdata/Pradyumna_PhD_Audiology/IISc_Study/DataPreprocessingissue_20261209/sub-006_f0s9_2.set',
      '/Users/arunsasidharan/EEGdata/Pradyumna_PhD_Audiology/IISc_Study/DataPreprocessingIssue_20260522/signalqualitycheckpostpreprocessing/JeetParikh_H_E_201125_m8s9_1.set',
    ];
    for (final setPath in paths) {
      if (!File(setPath).existsSync()) continue;
      final rec = await RecordingLoader().load(setPath);
      expect(rec.labels.length, 128);
      for (final ch in rec.labels) {
        expect(
          isStandard1020Channel(ch, contextLabels: rec.labels),
          isTrue,
          reason: 'Expected $ch in $setPath to resolve cleanly',
        );
      }
      expect(topoPositions(rec.labels), hasLength(128));
    }
  });

  test('detectMontageNet & topoPositions cover Extended 10-05, EGI 64/128/256, and BioSemi 128/160/256 without collisions', () {
    for (final ch in [
      'O9', 'O10', 'T1', 'T2', 'AF11', 'AF12', 'F11', 'F12',
      'FT11', 'FT12', 'T11', 'T12', 'TP11', 'TP12', 'P11', 'P12',
      'PO11', 'PO12', 'O11', 'O12', 'CB1', 'CB2', 'CBZ',
    ]) {
      expect(isStandard1020Channel(ch), isTrue, reason: 'missing $ch');
    }

    final egi64 = List.generate(65, (i) => 'E${i + 1}');
    expect(detectMontageNet(egi64), MontageNet.egi64);
    expect(suggestedEegName('E65', net: MontageNet.egi64), 'Cz');
    expect(topoPositions(egi64), hasLength(65));

    final egi128 = List.generate(129, (i) => 'E${i + 1}');
    expect(detectMontageNet(egi128), MontageNet.standard1005OrEgi128);
    expect(topoPositions(egi128), hasLength(129));

    final egi256 = List.generate(257, (i) => 'E${i + 1}');
    expect(detectMontageNet(egi256), MontageNet.egi256);
    expect(topoPositions(egi256), hasLength(257));

    List<String> bs(List<String> banks) => [
      for (final b in banks)
        for (var n = 1; n <= 32; n++) '$b$n',
    ];
    final bs128 = bs(['A', 'B', 'C', 'D']);
    final bs160 = bs(['A', 'B', 'C', 'D', 'E']);
    final bs256 = bs(['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H']);

    expect(detectMontageNet(bs128), MontageNet.bioSemi128);
    expect(detectMontageNet(bs160), MontageNet.bioSemi160);
    expect(detectMontageNet(bs256), MontageNet.bioSemi256);

    expect(suggestedEegName('EEG A05-Ref', net: MontageNet.bioSemi256), 'A5');
    expect(topoPositions(bs128), hasLength(128));
    expect(topoPositions(bs160), hasLength(160));
    final ptsBs256 = topoPositions(bs256);
    expect(ptsBs256, hasLength(256));
    // BioSemi A1 is Cz vertex (near 0,0), not 10-20 left auricular (x < -0.09)
    expect(ptsBs256.first.x.abs(), lessThan(0.01));
    expect(ptsBs256.first.y.abs(), lessThan(0.01));
  });
}
