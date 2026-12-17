import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccs_eeg_app/src/batch_channel_audit.dart';
import 'package:ccs_eeg_app/src/batch_channels.dart';
import 'package:ccs_eeg_app/src/channel_types.dart';
import 'package:ccs_eeg_app/src/erp/protocol_tools.dart';
import 'package:ccs_eeg_app/src/extraction_service.dart';
import 'package:ccs_eeg_app/src/models.dart';
import 'package:ccs_eeg_app/src/recording_loader.dart';
import 'package:ccs_eeg_app/src/recording_storage.dart';
import 'package:flutter_test/flutter_test.dart';

EegRecording _makeSineRecording({
  required String path,
  required List<String> labels,
  double sampleRate = 100.0,
  int sampleCount = 1000,
}) {
  final channels = <Float32List>[];
  for (var c = 0; c < labels.length; c++) {
    final samples = Float32List(sampleCount);
    for (var s = 0; s < sampleCount; s++) {
      final t = s / sampleRate;
      samples[s] =
          25.0 * math.sin(2.0 * math.pi * 10.0 * t + c * 0.25) +
          5.0 * math.cos(2.0 * math.pi * 6.0 * t);
    }
    channels.add(samples);
  }
  return EegRecording(
    path: path,
    sampleRate: sampleRate,
    labels: labels,
    preview: channels,
    sampleCount: sampleCount,
    format: 'edf',
  );
}

void main() {
  test('auditBatchChannels detects uniform files and canonicalizes M1/M2', () async {
    final dir = Directory.systemTemp.createTempSync('ccs_audit_uniform_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final p1 = '${dir.path}${Platform.pathSeparator}sub01.edf';
    final p2 = '${dir.path}${Platform.pathSeparator}sub02.edf';
    await RecordingStorage.save(
      _makeSineRecording(
        path: p1,
        labels: const ['Fp1', 'Fp2', 'C3', 'C4', 'M1', 'M2', 'ECG'],
      ),
      p1,
    );
    await RecordingStorage.save(
      _makeSineRecording(
        path: p2,
        labels: const ['Fp1', 'Fp2', 'C3', 'C4', 'M1', 'M2', 'ECG'],
      ),
      p2,
    );

    final audit = await auditBatchChannels([p1, p2], random: math.Random(42));
    expect(audit.validFileCount, 2);
    expect(audit.allSameChannelCount, isTrue);
    expect(audit.allSameLabels, isTrue);
    expect(audit.allSameOrder, isTrue);
    expect(audit.allSameSampleRate, isTrue);
    expect(audit.randomTemplate, isNotNull);
    expect(audit.uncommonChannels, isEmpty);
    expect(
      audit.commonChannels,
      ['Fp1', 'Fp2', 'C3', 'C4', 'TP9', 'TP10', 'ECG'],
    );
    final log = audit.toLogLines().join('\n');
    expect(log, contains('Channel counts: uniform'));
    expect(log, contains('exact match'));
    expect(audit.toJson()['all_same_labels'], isTrue);
    expect(audit.toCsv(), contains('TP9'));
    expect(audit.toCsv(), contains('TP10'));
  });

  test('auditBatchChannels reports mismatches, uncommon channels, and missing files', () async {
    final dir = Directory.systemTemp.createTempSync('ccs_audit_mismatch_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final p1 = '${dir.path}${Platform.pathSeparator}sub01.edf';
    final p2 = '${dir.path}${Platform.pathSeparator}sub02.edf';
    await RecordingStorage.save(
      _makeSineRecording(
        path: p1,
        labels: const ['Fp1', 'Fp2', 'C3', 'C4', 'M1', 'M2'],
        sampleRate: 100.0,
      ),
      p1,
    );
    await RecordingStorage.save(
      _makeSineRecording(
        path: p2,
        labels: const ['Fp1', 'Fp2', 'C3', 'C4', 'TP9', 'TP10', 'HEOG'],
        sampleRate: 200.0,
        sampleCount: 2000,
      ),
      p2,
    );

    final audit = await auditBatchChannels([p1, p2], random: math.Random(1));
    expect(audit.validFileCount, 2);
    expect(audit.allSameChannelCount, isFalse);
    expect(audit.allSameLabels, isFalse);
    expect(audit.allSameSampleRate, isFalse);
    expect(audit.commonChannels, ['Fp1', 'Fp2', 'C3', 'C4', 'TP9', 'TP10']);
    expect(audit.uncommonChannels.map((c) => c.canonicalLabel), ['HEOG']);
    expect(audit.uncommonChannels.single.missingInFiles, ['sub01.edf']);
    final log = audit.toLogLines().join('\n');
    expect(log, contains('Channel counts DIFFER'));
    expect(log, contains('HEOG [1/2 files]'));
  });

  test('end-to-end preprocessing preserves M1/M2 as TP9/TP10 and handles BatchChannels mapping without exit code 1', () async {
    const engineBin = 'bridge/target/release/ccs-eeg-engine';
    if (!File(engineBin).existsSync()) return;

    final dir = Directory.systemTemp.createTempSync('ccs_m1_m2_e2e_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final edfPath = '${dir.path}${Platform.pathSeparator}mastoid_test.edf';
    await RecordingStorage.save(
      _makeSineRecording(
        path: edfPath,
        labels: const ['Fp1', 'Fp2', 'C3', 'C4', 'M1', 'M2', 'ECG'],
      ),
      edfPath,
    );
    final loaded = await RecordingLoader().load(edfPath);
    final service = ExtractionService(enginePath: engineBin);

    const prepOpts = PreprocessingOptions(
      downsample: false,
      downsampleFreq: 100.0,
      filter: true,
      lowHz: 1.0,
      highHz: 40.0,
      notchHz: 0,
      badchannel: false,
      gedai: false,
      gedaiEpochSeconds: 1.0,
      gedaiThreshold: 'auto',
      interpolate: false,
      referenceMode: 'average',
      sourceLocalization: false,
    );

    // Case 1: Auto-detect keeps M1 & M2 as EEG, removes ECG, and engine outputs TP9 & TP10.
    final types = ChannelTypeMap.autoDetect(loaded.labels);
    expect(types.nonEegChannels, ['ECG']);
    final out1 = '${dir.path}${Platform.pathSeparator}out_auto.ccseeg';
    final cleanedAuto = await service.preprocess(
      recording: loaded,
      outputPath: out1,
      options: PreprocessingOptions.fromJson({
        ...prepOpts.toJson(),
        'non_eeg_channels': types.nonEegChannels,
      }),
      onProgress: (_, __) {},
    );
    expect(cleanedAuto.labels, ['Fp1', 'Fp2', 'C3', 'C4', 'TP9', 'TP10']);

    // Case 2: BatchChannels.apply() previously passed format='ccseeg' with raw .edf path -> exit code 1.
    final full = await RecordingLoader().loadFull(loaded);
    final mapping = BatchChannels({
      for (final l in full.labels)
        l: l == 'ECG' ? '' : suggestedEegName(l, existingLabels: full.labels),
    });
    final mapped = mapping.apply(full);
    expect(mapped.labels, ['Fp1', 'Fp2', 'C3', 'C4', 'TP9', 'TP10']);

    final out2 = '${dir.path}${Platform.pathSeparator}out_mapped.ccseeg';
    final cleanedMapped = await service.preprocess(
      recording: mapped,
      outputPath: out2,
      options: prepOpts,
      onProgress: (_, __) {},
    );
    expect(cleanedMapped.labels, ['Fp1', 'Fp2', 'C3', 'C4', 'TP9', 'TP10']);
  });

  test('preprocessing and protocol JSON round-trips channel overrides, mappings, and stimEpochs safely', () {
    final cfg = AnalysisConfig()
      ..stimEpochs = false
      ..manualBadChannels = ['Fp1']
      ..channelKindOverrides = {'M1': 'eeg', 'ECG': 'ecg', 'Cz': 'other'}
      ..batchChannelMapping = {'M1': 'TP9', 'M2': 'TP10', 'ECG': ''}
      ..batchChannelByIndex = {1: 'TP9', 2: 'TP10'}
      ..batchChannelPolicy = 'common_only';

    final pipelineJson =
        jsonDecode(jsonEncode(cfg.toPreprocessingJson())) as Map<String, dynamic>;
    final restoredPipeline = AnalysisConfig();
    restoredPipeline.applyPreprocessingJson(pipelineJson);
    expect(restoredPipeline.manualBadChannels, ['Fp1']);
    expect(restoredPipeline.channelKindOverrides, cfg.channelKindOverrides);
    expect(restoredPipeline.batchChannelMapping, cfg.batchChannelMapping);
    expect(restoredPipeline.batchChannelByIndex, cfg.batchChannelByIndex);
    expect(restoredPipeline.batchChannelPolicy, 'common_only');

    // ERP protocol saved when stimEpochs == false must keep stimEpochs == false
    // while preserving preprocessing channel overrides.
    final protoJson =
        jsonDecode(jsonEncode(erpProtocolJson(cfg))) as Map<String, dynamic>;
    final restoredProto = AnalysisConfig();
    applyErpProtocol(restoredProto, protoJson);
    expect(restoredProto.stimEpochs, isFalse);
    expect(restoredProto.channelKindOverrides, cfg.channelKindOverrides);
    expect(restoredProto.batchChannelPolicy, 'common_only');

    // Loading a .ccspipeline file via applyErpProtocol also works without throwing.
    final restoredFromPipeline = AnalysisConfig();
    applyErpProtocol(restoredFromPipeline, pipelineJson);
    expect(restoredFromPipeline.batchChannelMapping, cfg.batchChannelMapping);
  });
}
