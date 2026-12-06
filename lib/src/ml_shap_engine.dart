// lib/src/ml_shap_engine.dart
//
// Rust-backed client for ML, Out-of-Sample Exact TreeSHAP, Ledoit-Wolf
// Crossnobis RDM, and Classical 2D MDS (`ccs-eeg-engine` job_type="ml_shap").
// Computation runs in native compiled Rust (Rayon-parallelized); visualization
// and PNG exports stay in pure Dart (`ml_shap_charts.dart`).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'extraction_service.dart';

const List<String> kOrderedRegions = ['Frontal', 'Central', 'Parietal', 'Occipital'];

String inferBrainRegion(String channel) {
  final u = channel.trim().toUpperCase();
  if (u.startsWith('FP') || u.startsWith('AF') || u.startsWith('FT') || (u.startsWith('F') && !u.startsWith('FC'))) {
    return 'Frontal';
  }
  if ((u.startsWith('FC') || u.startsWith('C') || u.startsWith('T')) && !u.startsWith('CP') && !u.startsWith('TP')) {
    return 'Central';
  }
  if (u.startsWith('CP') || u.startsWith('TP') || (u.startsWith('P') && !u.startsWith('PO'))) {
    return 'Parietal';
  }
  if (u.startsWith('PO') || u.startsWith('O') || u.startsWith('I')) {
    return 'Occipital';
  }
  return 'Other';
}

class MlModelMetrics {
  const MlModelMetrics({
    required this.model,
    required this.balancedAccuracy,
    required this.macroF1,
    required this.macroOvrAuc,
    required this.blockPermP,
    required this.chanceLevel,
    required this.confusionMatrix,
  });

  final String model;
  final double balancedAccuracy;
  final double macroF1;
  final double macroOvrAuc;
  final double? blockPermP;
  final double chanceLevel;
  final List<List<int>> confusionMatrix;

  Map<String, dynamic> toJson() => {
    'model': model,
    'balanced_accuracy': balancedAccuracy,
    'macro_f1': macroF1,
    'macro_ovr_auc': macroOvrAuc,
    'block_perm_p': blockPermP,
    'chance_level': chanceLevel,
    'confusion_matrix': confusionMatrix,
  };

  factory MlModelMetrics.fromJson(Map<String, dynamic> m) => MlModelMetrics(
    model: '${m['model'] ?? ''}',
    balancedAccuracy: (m['balanced_accuracy'] as num?)?.toDouble() ?? 0.0,
    macroF1: (m['macro_f1'] as num?)?.toDouble() ?? 0.0,
    macroOvrAuc: (m['macro_ovr_auc'] as num?)?.toDouble() ?? 0.5,
    blockPermP: (m['block_perm_p'] as num?)?.toDouble(),
    chanceLevel: (m['chance_level'] as num?)?.toDouble() ?? 0.5,
    confusionMatrix: [
      for (final row in (m['confusion_matrix'] as List? ?? const []))
        [for (final v in (row as List)) (v as num).toInt()],
    ],
  );
}

class MlPairwiseContrast {
  const MlPairwiseContrast({
    required this.stateA,
    required this.stateB,
    required this.rmsZShift,
    required this.crossnobisD,
    required this.sumAbsG,
    required this.pairwiseAucMean,
    required this.nFdrSig,
  });

  final String stateA;
  final String stateB;
  final double rmsZShift;
  final double crossnobisD;
  final double sumAbsG;
  final double pairwiseAucMean;
  final int nFdrSig;

  Map<String, dynamic> toJson() => {
    'state_A': stateA,
    'state_B': stateB,
    'rms_z_shift': rmsZShift,
    'crossnobis_d': crossnobisD,
    'sum_abs_g': sumAbsG,
    'pairwise_auc_mean': pairwiseAucMean,
    'n_fdr_sig': nFdrSig,
  };

  factory MlPairwiseContrast.fromJson(Map<String, dynamic> m) => MlPairwiseContrast(
    stateA: '${m['state_A'] ?? ''}',
    stateB: '${m['state_B'] ?? ''}',
    rmsZShift: (m['rms_z_shift'] as num?)?.toDouble() ?? 0.0,
    crossnobisD: (m['crossnobis_d'] as num?)?.toDouble() ?? 0.0,
    sumAbsG: (m['sum_abs_g'] as num?)?.toDouble() ?? 0.0,
    pairwiseAucMean: (m['pairwise_auc_mean'] as num?)?.toDouble() ?? 0.5,
    nFdrSig: (m['n_fdr_sig'] as num?)?.toInt() ?? 0,
  );
}

class MlFeatureSignature {
  const MlFeatureSignature({
    required this.feature,
    required this.region,
    required this.family,
    required this.hedgesG,
    required this.signedShap,
    required this.absShap,
    required this.pValue,
    required this.qValue,
  });

  final String feature;
  final String region;
  final String family;
  final double hedgesG;
  final double signedShap;
  final double absShap;
  final double pValue;
  final double qValue;

  Map<String, dynamic> toJson() => {
    'feature': feature,
    'region': region,
    'family': family,
    'hedges_g': hedgesG,
    'signed_shap_rf': signedShap,
    'abs_shap': absShap,
    'p_value': pValue,
    'q_value': qValue,
  };

  factory MlFeatureSignature.fromJson(Map<String, dynamic> m) => MlFeatureSignature(
    feature: '${m['feature'] ?? ''}',
    region: '${m['region'] ?? ''}',
    family: '${m['family'] ?? ''}',
    hedgesG: (m['hedges_g'] as num?)?.toDouble() ?? 0.0,
    signedShap: (m['signed_shap_rf'] as num?)?.toDouble() ?? 0.0,
    absShap: (m['abs_shap'] as num?)?.toDouble() ?? 0.0,
    pValue: (m['p_value'] as num?)?.toDouble() ?? 1.0,
    qValue: (m['q_value'] as num?)?.toDouble() ?? 1.0,
  );
}

class MlSubjectResult {
  const MlSubjectResult({
    required this.subId,
    required this.nEpochs,
    required this.nFeatures,
    required this.states,
    required this.epochCountsByState,
    required this.models,
    required this.pairwise,
    required this.rdmMatrix,
    required this.mdsCoords,
    this.mdsR2 = 0.0,
    this.mdsStress1 = 0.0,
    required this.topSignaturesByState,
    this.pairwiseMarkers = const {},
    required this.regionLabels,
    required this.familyLabels,
    required this.regionFamilyShap,
  });

  final String subId;
  final int nEpochs;
  final int nFeatures;
  final List<String> states;
  final Map<String, int> epochCountsByState;
  final List<MlModelMetrics> models;
  final List<MlPairwiseContrast> pairwise;
  final List<List<double>> rdmMatrix;
  final List<List<double>> mdsCoords;
  final double mdsR2;
  final double mdsStress1;
  final Map<String, List<MlFeatureSignature>> topSignaturesByState;
  final Map<String, List<MlFeatureSignature>> pairwiseMarkers;
  final List<String> regionLabels;
  final List<String> familyLabels;
  final List<List<double>> regionFamilyShap;

  Map<String, dynamic> toJson() => {
    'sub_id': subId,
    'n_epochs': nEpochs,
    'n_features': nFeatures,
    'states': states,
    'epoch_counts': epochCountsByState,
    'models': [for (final m in models) m.toJson()],
    'pairwise': [for (final p in pairwise) p.toJson()],
    'rdm_matrix': rdmMatrix,
    'mds_coords': mdsCoords,
    'mds_r2': mdsR2,
    'mds_stress1': mdsStress1,
    'top_markers': {
      for (final e in topSignaturesByState.entries)
        e.key: [for (final s in e.value) s.toJson()],
    },
    'pairwise_markers': {
      for (final e in pairwiseMarkers.entries)
        e.key: [for (final s in e.value) s.toJson()],
    },
    'region_labels': regionLabels,
    'family_labels': familyLabels,
    'region_family_shap': regionFamilyShap,
  };

  factory MlSubjectResult.fromJson(Map<String, dynamic> m) => MlSubjectResult(
    subId: '${m['sub_id'] ?? ''}',
    nEpochs: (m['n_epochs'] as num?)?.toInt() ?? 0,
    nFeatures: (m['n_features'] as num?)?.toInt() ?? 0,
    states: [for (final s in (m['states'] as List? ?? const [])) '$s'],
    epochCountsByState: {
      for (final e in ((m['epoch_counts'] as Map?) ?? const {}).entries)
        '${e.key}': (e.value as num).toInt(),
    },
    models: [
      for (final item in (m['models'] as List? ?? const []))
        MlModelMetrics.fromJson(Map<String, dynamic>.from(item as Map)),
    ],
    pairwise: [
      for (final item in (m['pairwise'] as List? ?? const []))
        MlPairwiseContrast.fromJson(Map<String, dynamic>.from(item as Map)),
    ],
    rdmMatrix: [
      for (final row in (m['rdm_matrix'] as List? ?? const []))
        [for (final v in (row as List)) (v as num).toDouble()],
    ],
    mdsCoords: [
      for (final row in (m['mds_coords'] as List? ?? const []))
        [for (final v in (row as List)) (v as num).toDouble()],
    ],
    mdsR2: (m['mds_r2'] as num?)?.toDouble() ?? 0.0,
    mdsStress1: (m['mds_stress1'] as num?)?.toDouble() ?? 0.0,
    topSignaturesByState: {
      for (final e in ((m['top_markers'] as Map?) ?? const {}).entries)
        '${e.key}': [
          for (final item in (e.value as List))
            MlFeatureSignature.fromJson(Map<String, dynamic>.from(item as Map)),
        ],
    },
    pairwiseMarkers: {
      for (final e in ((m['pairwise_markers'] as Map?) ?? const {}).entries)
        '${e.key}': [
          for (final item in (e.value as List))
            MlFeatureSignature.fromJson(Map<String, dynamic>.from(item as Map)),
        ],
    },
    regionLabels: [for (final r in (m['region_labels'] as List? ?? const [])) '$r'],
    familyLabels: [for (final f in (m['family_labels'] as List? ?? const [])) '$f'],
    regionFamilyShap: [
      for (final row in (m['region_family_shap'] as List? ?? const []))
        [for (final v in (row as List)) (v as num).toDouble()],
    ],
  );
}

class MlShapResult {
  const MlShapResult({
    this.engine = 'rust_ccs_eeg_engine',
    required this.analysisMode,
    required this.spatialMode,
    required this.nBlocks,
    required this.nPerms,
    required this.states,
    required this.elapsedS,
    required this.outputDir,
    required this.subjects,
    required this.groupRdm,
    required this.groupMdsCoords,
    this.groupMdsR2 = 0.0,
    this.groupMdsStress1 = 0.0,
    required this.exportedFiles,
  });

  final String engine;
  final String analysisMode;
  final String spatialMode;
  final int nBlocks;
  final int nPerms;
  final List<String> states;
  final double elapsedS;
  final String outputDir;
  final List<MlSubjectResult> subjects;
  final List<List<double>> groupRdm;
  final List<List<double>> groupMdsCoords;
  final double groupMdsR2;
  final double groupMdsStress1;
  final List<String> exportedFiles;

  Map<String, dynamic> toJson() => {
    'engine': engine,
    'analysis_mode': analysisMode,
    'spatial_mode': spatialMode,
    'n_blocks': nBlocks,
    'n_perms': nPerms,
    'states': states,
    'n_subjects': subjects.length,
    'elapsed_s': elapsedS,
    'output_dir': outputDir,
    'subjects': [for (final s in subjects) s.toJson()],
    'group_rdm': groupRdm,
    'group_mds_coords': groupMdsCoords,
    'group_mds_r2': groupMdsR2,
    'group_mds_stress1': groupMdsStress1,
    'exported_files': exportedFiles,
  };

  factory MlShapResult.fromJson(Map<String, dynamic> m) => MlShapResult(
    engine: '${m['engine'] ?? 'rust_ccs_eeg_engine'}',
    analysisMode: '${m['analysis_mode'] ?? 'single_subject'}',
    spatialMode: '${m['spatial_mode'] ?? '4_region'}',
    nBlocks: (m['n_blocks'] as num?)?.toInt() ?? 5,
    nPerms: (m['n_perms'] as num?)?.toInt() ?? 200,
    states: [for (final s in (m['states'] as List? ?? const [])) '$s'],
    elapsedS: (m['elapsed_s'] as num?)?.toDouble() ?? 0.0,
    outputDir: '${m['output_dir'] ?? ''}',
    subjects: [
      for (final s in (m['subjects'] as List? ?? const []))
        MlSubjectResult.fromJson(Map<String, dynamic>.from(s as Map)),
    ],
    groupRdm: [
      for (final row in (m['group_rdm'] as List? ?? const []))
        [for (final v in (row as List)) (v as num).toDouble()],
    ],
    groupMdsCoords: [
      for (final row in (m['group_mds_coords'] as List? ?? const []))
        [for (final v in (row as List)) (v as num).toDouble()],
    ],
    groupMdsR2: (m['group_mds_r2'] as num?)?.toDouble() ?? 0.0,
    groupMdsStress1: (m['group_mds_stress1'] as num?)?.toDouble() ?? 0.0,
    exportedFiles: [for (final f in (m['exported_files'] as List? ?? const [])) '$f'],
  );
}

/// Invokes the compiled Rust engine (`ccs-eeg-engine`, `job_type: "ml_shap"`)
/// asynchronously with live progress updates on `stderr` and instant cancellation.
Future<MlShapResult> runNativeMlShapPipeline(
  Map<String, dynamic> rawConfig, {
  void Function(double progress, String message)? onProgress,
  void Function(String logLine)? onLog,
  void Function(void Function() cancel)? onCancelReady,
}) async {
  final engine = ExtractionService.findEngine();
  final tempDir = await Directory.systemTemp.createTemp('ccs_rust_ml_shap_');
  Process? proc;
  var cancelled = false;

  onCancelReady?.call(() {
    cancelled = true;
    proc?.kill();
  });

  try {
    final jobFile = File('${tempDir.path}${Platform.pathSeparator}ml_shap_job.json');
    final jobPayload = <String, dynamic>{
      'job_type': 'ml_shap',
      ...rawConfig,
    };
    await jobFile.writeAsString(jsonEncode(jobPayload));

    proc = await Process.start(engine, [jobFile.path]);
    final stdoutBuf = StringBuffer();
    final errLines = <String>[];

    final stdoutSub = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stdoutBuf.write);
    final stderrSub = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) return;
          if (trimmed.startsWith('{')) {
            try {
              final m = jsonDecode(trimmed);
              if (m is Map && m.containsKey('progress')) {
                final p = (m['progress'] as num).toDouble();
                final msg = '${m['message'] ?? ''}';
                onProgress?.call(p, msg);
                onLog?.call(msg);
                return;
              }
            } catch (_) {}
          }
          errLines.add(line);
          onLog?.call(line);
        });

    final code = await proc.exitCode;
    await stdoutSub.cancel();
    await stderrSub.cancel();

    if (cancelled) {
      throw StateError('Cancelled by user.');
    }
    if (code != 0) {
      throw StateError(
        'Rust engine exited with code $code: ${errLines.isNotEmpty ? errLines.join("\n") : stdoutBuf.toString()}',
      );
    }

    final rawOut = stdoutBuf.toString().trim();
    if (rawOut.isNotEmpty) {
      final parsed = jsonDecode(rawOut) as Map<String, dynamic>;
      return MlShapResult.fromJson(parsed);
    }
    final outDir = '${rawConfig['output_dir'] ?? ''}';
    final sumFile = File('$outDir${Platform.pathSeparator}summary.json');
    if (sumFile.existsSync()) {
      final parsed = jsonDecode(sumFile.readAsStringSync()) as Map<String, dynamic>;
      return MlShapResult.fromJson(parsed);
    }
    throw StateError('Rust ML & SHAP engine returned empty output.');
  } finally {
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

class SavedMlShapBundle {
  const SavedMlShapBundle({
    required this.result,
    required this.summaryPath,
    this.segmentsByPath = const {},
  });

  final MlShapResult result;
  final String summaryPath;
  final Map<String, List<Map<String, dynamic>>> segmentsByPath;
}

String? discoverSavedMlSummaryPath(
  List<String> csvPaths, {
  String? outputDir,
}) {
  final candidates = <String>[];
  final out = outputDir?.trim() ?? '';
  if (out.isNotEmpty) {
    candidates.add('$out${Platform.pathSeparator}summary.json');
  }
  if (csvPaths.isNotEmpty) {
    final parent = File(csvPaths.first).parent.path;
    candidates.add('$parent${Platform.pathSeparator}ML_SHAP_Analysis${Platform.pathSeparator}summary.json');
    candidates.add('$parent${Platform.pathSeparator}summary.json');
  }
  for (final c in candidates) {
    if (File(c).existsSync()) return c;
  }
  return null;
}

Future<SavedMlShapBundle> loadSavedMlShapResult(String pathOrDir) async {
  final trimmed = pathOrDir.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('No file or folder path provided.');
  }
  late File sumFile;
  if (FileSystemEntity.isDirectorySync(trimmed)) {
    final direct = File('$trimmed${Platform.pathSeparator}summary.json');
    final nested = File('$trimmed${Platform.pathSeparator}ML_SHAP_Analysis${Platform.pathSeparator}summary.json');
    sumFile = direct.existsSync() ? direct : nested;
  } else {
    sumFile = File(trimmed);
  }
  if (!sumFile.existsSync()) {
    throw FileSystemException('Saved ML summary.json not found', sumFile.path);
  }
  final decoded = jsonDecode(await sumFile.readAsString());
  if (decoded is! Map) {
    throw const FormatException('Invalid summary.json format (expected JSON object).');
  }
  final res = MlShapResult.fromJson(Map<String, dynamic>.from(decoded));
  if (res.subjects.isEmpty) {
    throw const FormatException('Saved summary.json contains no subject results.');
  }

  final segmentsByPath = <String, List<Map<String, dynamic>>>{};
  final segCfgFile = File('${sumFile.parent.path}${Platform.pathSeparator}segments_config.json');
  if (segCfgFile.existsSync()) {
    try {
      final segDecoded = jsonDecode(await segCfgFile.readAsString());
      if (segDecoded is Map && segDecoded['recordings'] is List) {
        for (final rec in segDecoded['recordings'] as List) {
          if (rec is! Map) continue;
          final csvPath = '${rec['csv_path'] ?? ''}'.trim();
          final rawSegs = rec['segments'] as List? ?? const [];
          if (csvPath.isNotEmpty && rawSegs.isNotEmpty) {
            segmentsByPath[csvPath] = [
              for (final s in rawSegs)
                if (s is Map) Map<String, dynamic>.from(s),
            ];
          }
        }
      }
    } catch (_) {}
  }

  return SavedMlShapBundle(
    result: res,
    summaryPath: sumFile.path,
    segmentsByPath: segmentsByPath,
  );
}
