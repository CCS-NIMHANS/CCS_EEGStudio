import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'erp/stim_epochs.dart';

export 'erp/stim_epochs.dart' show StimEpochSpec;

/// Inspects a loaded settings map for methods removed in the MIT release.
///
/// Returns a single user-facing warning naming every removed method that was
/// enabled in [json], or `null` if none were enabled.
String? detectRemovedMethodsWarning(Map<String, dynamic> json) {
  final removed = <String>[];
  if (json['gedai'] == true) {
    removed.add('GEDAI');
  }
  final muscleMethod = json['muscle_method'];
  if (muscleMethod == 'wica' || json['wica'] == true) {
    removed.add('wICA');
  }
  if (muscleMethod == 'icanclean' || json['icanclean'] == true) {
    removed.add('iCanClean');
  }
  if (json['dfa_fei'] == true) {
    removed.add('fE/I');
  }
  if (removed.isEmpty) return null;
  final names = removed.join(', ');
  return 'These removed methods were disabled and skipped: $names. '
      'ICA, BSS-CCA, and DFA remain available.';
}

/// Inspects a loaded settings map for legacy ASR cutoffs or removed ASR variants.
///
/// Returns a single short note describing any automatic migration to the new
/// standard ASR scale (`asr_repair_cutoff` / `ica_fit_repair_cutoff`), or `null`.
String? detectAsrMigrationNote(Map<String, dynamic> json) {
  final notes = <String>[];
  if (json['asr_repair_cutoff'] == null && json['asr_cutoff'] is num) {
    final old = (json['asr_cutoff'] as num).toDouble();
    final halved = old * 0.5;
    notes.add('Legacy ASR cutoff $old halved to $halved for the new scale.');
  }
  if (json['ica_fit_repair_cutoff'] == null &&
      json['ica_fit_asr_cutoff'] is num) {
    final old = (json['ica_fit_asr_cutoff'] as num).toDouble();
    final halved = old * 0.5;
    notes.add(
      'Legacy ICA fit ASR cutoff $old halved to $halved for the new scale.',
    );
  }
  final variant = json['asr_variant'];
  if (variant is String &&
      variant.trim().isNotEmpty &&
      variant.trim().toLowerCase() != 'standard') {
    notes.add(
      'ASR variant \'${variant.trim()}\' is not included in this release; running standard ASR instead.',
    );
  }
  if (notes.isEmpty) return null;
  return notes.join(' ');
}

String _sanitizeMuscleMethod(Object? value) {
  if (value is String && value == 'bss_cca') return 'bss_cca';
  return 'none';
}

class LoadedEeg {
  const LoadedEeg({
    required this.sampleRateHz,
    required this.channelLabels,
    required this.channelSamples,
    required this.sourceDescription,
    this.markers = const [],
  });

  final double sampleRateHz;
  final List<String> channelLabels;
  final List<List<double>> channelSamples;
  final String sourceDescription;
  final List<EegMarker> markers;
}

class EegMarker {
  const EegMarker({
    required this.type,
    required this.description,
    required this.startSeconds,
    this.durationSeconds = 0.0,
    this.channelIndex,
    this.epochIndex,
  });

  final String type;
  final String description;
  final double startSeconds;
  final double durationSeconds;
  final int? channelIndex;
  final int? epochIndex;

  String get label => description.isNotEmpty ? description : type;

  Map<String, dynamic> toJson() => {
    'type': type,
    'description': description,
    'start_seconds': startSeconds,
    'duration_seconds': durationSeconds,
    if (channelIndex != null) 'channel_index': channelIndex,
    if (epochIndex != null) 'epoch_index': epochIndex,
  };

  factory EegMarker.fromJson(Map<String, dynamic> json) => EegMarker(
    type: json['type'] as String? ?? 'Marker',
    description: json['description'] as String? ?? '',
    startSeconds: (json['start_seconds'] as num?)?.toDouble() ?? 0.0,
    durationSeconds: (json['duration_seconds'] as num?)?.toDouble() ?? 0.0,
    channelIndex: (json['channel_index'] as num?)?.toInt(),
    epochIndex: (json['epoch_index'] as num?)?.toInt(),
  );
}

class EegRecording {
  const EegRecording({
    required this.path,
    required this.sampleRate,
    required this.labels,
    required this.preview,
    required this.sampleCount,
    required this.format,
    this.dataPath,
    this.epochCount = 1,
    this.pointsPerEpoch,
    this.epochLabels,
    this.markers = const [],
    this.epochTmin,
    this.completedStages = const [],
    this.epochStartSeconds = const [],
    this.sourceDurationSeconds,
    this.provenance = const {},
  });

  final Map<String, dynamic> provenance;
  final List<String> completedStages;
  final List<double> epochStartSeconds;
  final double? sourceDurationSeconds;
  final String path;
  final String? dataPath;
  /// Saved source provenance is authoritative, including custom atlases whose
  /// region names do not use the Desikan hemisphere suffixes.
  bool get isSourceSpace {
    if (completedStages.contains('source')) return true;
    final summary = provenance['summary'];
    if (summary is Map && summary['source_localized'] == true) return true;
    return labels.isNotEmpty &&
        labels.every((label) => label.endsWith('-lh') || label.endsWith('-rh'));
  }

  final double sampleRate;
  final List<String> labels;
  final List<Float32List> preview;
  final int sampleCount;
  final String format;
  final int epochCount;
  final int? pointsPerEpoch;
  final List<String>? epochLabels;
  final List<EegMarker> markers;

  /// Start of each epoch relative to its event (s), for stimulus-locked
  /// epochs. Null for continuous data or fixed-length epochs.
  final double? epochTmin;

  /// Repaired channels retain their detection history, but are no longer bad.
  Set<String> get interpolatedChannels {
    final summary = provenance['summary'];
    if (summary is! Map) return {};
    final explicit = summary['interpolated_channels'];
    if (explicit is List) return explicit.map((v) => '$v').toSet();
    // Older engines did not save a repair list. Only infer repair when the
    // completed interactive stage and known montage positions both agree.
    final steps = provenance['interactive_applied_steps'];
    if (steps is! Map || steps['interpolate'] is! Map ||
        (steps['interpolate'] as Map)['interpolate'] != true) return {};
    final bad = (summary['bad_channels'] as List? ?? []).map((v) => '$v').toSet();
    const standard = {'fp1','fp2','fz','f3','f4','f7','f8','ft9','ft10','fc5','fc6','fc1','fc2','c3','c4','cz','t7','t8','cp5','cp6','cp1','cp2','p3','p4','pz','p7','p8','o1','o2','oz','tp9','tp10'};
    return bad.where((v) => standard.contains(v.toLowerCase())).toSet();
  }

  double get durationSeconds => sampleCount / sampleRate;
  bool get isEpoched => epochCount >= 1 && (pointsPerEpoch ?? 0) > 0;
  double get epochDurationSeconds =>
      isEpoched ? (pointsPerEpoch! / sampleRate) : durationSeconds;

  EegRecording copyWith({
    String? path,
    String? dataPath,
    double? sampleRate,
    List<String>? labels,
    List<Float32List>? preview,
    int? sampleCount,
    String? format,
    int? epochCount,
    int? pointsPerEpoch,
    List<String>? epochLabels,
    List<EegMarker>? markers,
    double? epochTmin,
    List<String>? completedStages,
    List<double>? epochStartSeconds,
    double? sourceDurationSeconds,
    Map<String, dynamic>? provenance,
  }) => EegRecording(
    path: path ?? this.path,
    dataPath: dataPath ?? this.dataPath,
    sampleRate: sampleRate ?? this.sampleRate,
    labels: labels ?? this.labels,
    preview: preview ?? this.preview,
    sampleCount: sampleCount ?? this.sampleCount,
    format: format ?? this.format,
    epochCount: epochCount ?? this.epochCount,
    pointsPerEpoch: pointsPerEpoch ?? this.pointsPerEpoch,
    epochLabels: epochLabels ?? this.epochLabels,
    markers: markers ?? this.markers,
    epochTmin: epochTmin ?? this.epochTmin,
    completedStages: completedStages ?? this.completedStages,
    epochStartSeconds: epochStartSeconds ?? this.epochStartSeconds,
    sourceDurationSeconds: sourceDurationSeconds ?? this.sourceDurationSeconds,
    provenance: provenance ?? this.provenance,
  );
}

enum DurationMode { full, interval, bins, middleTwoMinutes }

class ViewerSelection {
  const ViewerSelection({
    required this.selectedChannels,
    required this.acceptedIntervals,
    required this.rejectedIntervals,
  });

  const ViewerSelection.empty()
    : selectedChannels = const [],
      acceptedIntervals = const [],
      rejectedIntervals = const [];

  final List<String> selectedChannels;
  final List<List<double>> acceptedIntervals;
  final List<List<double>> rejectedIntervals;

  bool get hasLimits =>
      selectedChannels.isNotEmpty ||
      acceptedIntervals.isNotEmpty ||
      rejectedIntervals.isNotEmpty;
}

class PreprocessingOptions {
  const PreprocessingOptions({
    this.previewCacheDir,
    required this.downsample,
    required this.downsampleFreq,
    required this.filter,
    required this.lowHz,
    required this.highHz,
    required this.notchHz,
    required this.badchannel,
    required this.interpolate,
    this.interpolateRequireSurround = true,
    this.interpolateMinNeighbors = 3,
    this.interpolateMaxAngleDeg = 60.0,
    this.interpolateMaxGapDeg = 210.0,
    this.sourceLocalization = false,
    this.referenceMode = 'none',
    this.referenceChannels = const [],
    this.firTaps = 0,
    this.badVarianceRatio = 25,
    this.splineStiffness = 4,
    this.splineRegularization = 1e-5,
    this.filterType = 'fir',
    this.iirOrder = 4,
    this.notchWidthHz = 1,
    this.notchTransitionHz = 2,
    this.sourceMethod = 'mne',
    this.sourceModelPath = '',
    this.sourceSnr = 3,
    this.sourceRegions = const [],
    this.epochBeforeOutput = false,
    this.nonEegChannels = const [],
    this.manualBadChannels = const [],
    this.stimEpochs,
    this.icaMethod = 'none',
    this.icaBlink = true,
    this.icaOther = true,
    this.icaEyeChannel = '',
    this.icaBlinkEpochs = 20,
    this.icaBlinkThreshold = 0.99,
    this.icaBlinkThresholdFloor = 0.60,
    this.icaRemoveEcg = true,
    this.icaArtefacts = const [],
    this.icaOtherThreshold = 0.99,
    this.icaOtherThresholdFloor = 0.60,
    this.icaFitAsr = true,
    this.icaFitRepairCutoff = 7.5,
    this.icaSeed = 1,
    this.asrMode = 'off',
    this.asrRepairCutoff = 10.0,
    this.muscleMethod = 'none',
    this.bsscaNRemove = 3,
    this.removedMethodsWarning,
    this.asrMigrationNote,
  });

  factory PreprocessingOptions.fromJson(
    Map<String, dynamic> json,
  ) => PreprocessingOptions(
    previewCacheDir: json['preview_cache_dir'] as String?,
    downsample: json['downsample'] as bool? ?? true,
    downsampleFreq: (json['downsample_freq'] as num?)?.toDouble() ?? 250,
    filter: json['filter'] as bool? ?? true,
    lowHz: (json['low_hz'] as num?)?.toDouble() ?? 0.5,
    highHz: (json['high_hz'] as num?)?.toDouble() ?? 40,
    notchHz: (json['notch_hz'] as num?)?.toDouble() ?? 50,
    badchannel: json['badchannel'] as bool? ?? true,
    interpolate: json['interpolate'] as bool? ?? true,
    interpolateRequireSurround:
        json['interpolate_require_surround'] as bool? ?? true,
    interpolateMinNeighbors:
        (json['interpolate_min_neighbors'] as num?)?.toInt() ?? 3,
    interpolateMaxAngleDeg:
        (json['interpolate_max_angle_deg'] as num?)?.toDouble() ?? 60.0,
    interpolateMaxGapDeg:
        (json['interpolate_max_gap_deg'] as num?)?.toDouble() ?? 210.0,
    referenceMode: json['reference_mode'] as String? ?? 'none',
    referenceChannels:
        (json['reference_channels'] as List?)?.cast<String>() ?? const [],
    firTaps: (json['fir_taps'] as num?)?.toInt() ?? 0,
    filterType: json['filter_type'] as String? ?? 'fir',
    iirOrder: (json['iir_order'] as num?)?.toInt() ?? 4,
    notchWidthHz: (json['notch_width_hz'] as num?)?.toDouble() ?? 1,
    notchTransitionHz: (json['notch_transition_hz'] as num?)?.toDouble() ?? 2,
    sourceMethod: json['source_method'] as String? ?? 'mne',
    sourceModelPath: json['source_model_path'] as String? ?? '',
    sourceSnr: (json['source_snr'] as num?)?.toDouble() ?? 3,
    sourceRegions:
        (json['source_regions'] as List?)?.cast<String>() ?? const [],
    sourceLocalization: json['source_localization'] as bool? ?? false,
    epochBeforeOutput: json['epoch_before_output'] as bool? ??
        json['epoch_before_gedai'] as bool? ??
        false,
    stimEpochs: json['stim_epochs_spec'] is Map
        ? StimEpochSpec.fromJson(
            Map<String, dynamic>.from(json['stim_epochs_spec'] as Map),
          )
        : null,
    nonEegChannels:
        (json['non_eeg_channels'] as List?)?.cast<String>() ?? const [],
    manualBadChannels:
        (json['manual_bad_channels'] as List?)?.cast<String>() ?? const [],
    icaMethod: json['ica_method'] as String? ?? 'none',
    icaBlink: json['ica_blink'] as bool? ?? true,
    icaOther: json['ica_other'] as bool? ?? true,
    icaEyeChannel: json['ica_eye_channel'] as String? ?? '',
    icaBlinkEpochs: (json['ica_blink_epochs'] as num?)?.toInt() ?? 20,
    icaBlinkThreshold:
        (json['ica_blink_threshold'] as num?)?.toDouble() ?? 0.99,
    icaBlinkThresholdFloor:
        (json['ica_blink_threshold_floor'] as num?)?.toDouble() ?? 0.60,
    icaRemoveEcg: json['ica_remove_ecg'] as bool? ?? true,
    icaArtefacts: (json['ica_artefacts'] as List?)?.cast<String>() ?? const [],
    icaOtherThreshold:
        (json['ica_other_threshold'] as num?)?.toDouble() ?? 0.99,
    icaOtherThresholdFloor:
        (json['ica_other_threshold_floor'] as num?)?.toDouble() ?? 0.60,
    icaFitAsr: json['ica_fit_asr'] as bool? ?? true,
    icaFitRepairCutoff: (json['ica_fit_repair_cutoff'] as num?)?.toDouble() ??
        ((json['ica_fit_asr_cutoff'] as num?)?.toDouble() != null
            ? (json['ica_fit_asr_cutoff'] as num).toDouble() * 0.5
            : 7.5),
    icaSeed: (json['ica_seed'] as num?)?.toInt() ?? 1,
    asrMode: (json['asr_mode'] is String &&
            const ['correct', 'reject'].contains(json['asr_mode']))
        ? json['asr_mode'] as String
        : 'off',
    asrRepairCutoff: (json['asr_repair_cutoff'] as num?)?.toDouble() ??
        ((json['asr_cutoff'] as num?)?.toDouble() != null
            ? (json['asr_cutoff'] as num).toDouble() * 0.5
            : 10.0),
    muscleMethod: _sanitizeMuscleMethod(json['muscle_method']),
    bsscaNRemove: (json['bssca_n_remove'] as num?)?.toInt() ??
        (json['bsscca_n_remove'] as num?)?.toInt() ??
        3,
    removedMethodsWarning: detectRemovedMethodsWarning(json),
    asrMigrationNote: detectAsrMigrationNote(json),
  );

  /// Stimulus-locked epoching (ERP): cut epochs around these markers after
  /// filtering and before bad-channel detection / interpolation.
  final StimEpochSpec? stimEpochs;

  final String? previewCacheDir;
  final bool downsample;
  final double downsampleFreq;
  final bool filter;
  final double lowHz;
  final double highHz;
  final double notchHz;
  final bool badchannel;
  final bool interpolate;
  final bool interpolateRequireSurround;
  final int interpolateMinNeighbors;
  final double interpolateMaxAngleDeg;
  final double interpolateMaxGapDeg;
  final bool sourceLocalization;
  final String referenceMode;
  final List<String> referenceChannels;
  final int firTaps;
  final double badVarianceRatio, splineRegularization;
  final int splineStiffness;
  final String filterType;
  final int iirOrder;
  final String sourceMethod, sourceModelPath;
  final double notchWidthHz, notchTransitionHz, sourceSnr;
  final List<String> sourceRegions;
  final bool epochBeforeOutput;

  /// ICA cleaning: 'none' | 'runica' | 'picard'
  /// (blink-locked stage + second stage, components classified by ICLabel).
  final String icaMethod;
  final bool icaBlink, icaOther, icaRemoveEcg, icaFitAsr;

  /// Standard ASR cutoff for the 1 Hz ICA fit copy (default 7.5; 7.5 ≈ 15 in EEGLAB).
  final double icaFitRepairCutoff;

  /// Blink-detection channel label (empty = automatic frontal channel).
  final String icaEyeChannel;
  final int icaBlinkEpochs, icaSeed;
  final double icaBlinkThreshold,
      icaBlinkThresholdFloor,
      icaOtherThreshold,
      icaOtherThresholdFloor;

  /// ICLabel classes removed by the second ICA stage (empty = Muscle,
  /// Line Noise, Channel Noise).
  final List<String> icaArtefacts;

  /// Standard ASR mode: 'off' | 'correct' | 'reject'.
  final String asrMode;

  /// Standard ASR cutoff (default 10.0; 10 ≈ 20 in EEGLAB).
  final double asrRepairCutoff;

  /// Muscle cleaner: 'none' | 'bss_cca'.
  final String muscleMethod;
  final int bsscaNRemove;

  /// Warning generated when loading a legacy JSON with removed methods.
  final String? removedMethodsWarning;

  /// Short note generated when migrating legacy ASR cutoffs or variants.
  final String? asrMigrationNote;

  /// Channels the user has marked as non-EEG.  These are excluded from bad
  /// channel detection, interpolation and the common average reference.
  final List<String> nonEegChannels;
  final List<String> manualBadChannels;

  Map<String, dynamic> toJson() => {
    if (previewCacheDir != null) 'preview_cache_dir': previewCacheDir,
    'downsample': downsample,
    'downsample_freq': downsampleFreq,
    'filter': filter,
    'low_hz': lowHz,
    'high_hz': highHz,
    'notch_hz': notchHz,
    'badchannel': badchannel,
    'interpolate': interpolate,
    'interpolate_require_surround': interpolateRequireSurround,
    'interpolate_min_neighbors': interpolateMinNeighbors,
    'interpolate_max_angle_deg': interpolateMaxAngleDeg,
    'interpolate_max_gap_deg': interpolateMaxGapDeg,
    'source_localization': sourceLocalization,
    'reference_mode': referenceMode,
    'reference_channels': referenceChannels,
    'fir_taps': firTaps,
    'bad_variance_ratio': badVarianceRatio,
    'spline_stiffness': splineStiffness,
    'spline_regularization': splineRegularization,
    'filter_type': filterType,
    'iir_order': iirOrder,
    'notch_width_hz': notchWidthHz,
    'notch_transition_hz': notchTransitionHz,
    'source_snr': sourceSnr,
    'source_method': sourceMethod,
    'source_model_path': sourceModelPath,
    'source_regions': sourceRegions,
    'epoch_before_output': epochBeforeOutput,
    'non_eeg_channels': nonEegChannels,
    'manual_bad_channels': manualBadChannels,
    'ica_method': icaMethod,
    'ica_blink': icaBlink,
    'ica_other': icaOther,
    'ica_eye_channel': icaEyeChannel,
    'ica_blink_epochs': icaBlinkEpochs,
    'ica_blink_threshold': icaBlinkThreshold,
    'ica_blink_threshold_floor': icaBlinkThresholdFloor,
    'ica_remove_ecg': icaRemoveEcg,
    'ica_artefacts': icaArtefacts,
    'ica_other_threshold': icaOtherThreshold,
    'ica_other_threshold_floor': icaOtherThresholdFloor,
    'ica_fit_asr': icaFitAsr,
    'ica_fit_repair_cutoff': icaFitRepairCutoff,
    'ica_seed': icaSeed,
    'asr_mode': asrMode,
    'asr_repair_cutoff': asrRepairCutoff,
    'muscle_method': muscleMethod,
    'bsscca_n_remove': bsscaNRemove,
    if (stimEpochs != null) 'stim_epochs_spec': stimEpochs!.toJson(),
  };
}

class ExtractionOptions {
  const ExtractionOptions({
    required this.mode,
    required this.startSeconds,
    required this.endSeconds,
    required this.binSeconds,
    required this.psd,
    this.individualAlpha = true,
    this.iafMinHz = 7.0,
    this.iafMaxHz = 14.0,
    this.spectralRatios = true,
    required this.fooof,
    required this.irasa,
    required this.nonlinear,
    required this.acw,
    required this.connectivity,
    required this.mic,
    required this.mim,
    required this.gc,
    required this.gcTr,
    this.gcContrast = false,
    this.information = const {},
    this.dfa = false,
    this.dfaWindowSeconds = 0,
    this.dfaShortEpoch = false,
    this.psdMethod = 'welch',
    this.psdMultitaperNw = 3.0,
    this.psdMultitaperAdaptive = true,
    this.psdWindowSeconds = 1,
    this.psdAverage = 'median',
    this.psdBands = const [],
    this.advancedParameters = const {},
    this.referenceMode = 'average',
    this.referenceChannels = const [],
    required this.coh,
    required this.plv,
    required this.ciplv,
    required this.pli,
    required this.wpli,
    required this.removeNonEeg,
    required this.exclusions,
    this.nonEegChannels = const [],
  });

  final DurationMode mode;
  final double startSeconds;
  final double endSeconds;
  final double binSeconds;
  final bool psd;
  final bool individualAlpha;
  final double iafMinHz;
  final double iafMaxHz;
  final bool spectralRatios;
  final bool fooof;
  final bool irasa;
  final bool nonlinear;
  final bool acw;
  final bool connectivity;
  final bool mic;
  final bool mim;
  final bool gc;
  final bool gcTr;
  final bool gcContrast;
  final Map<String, dynamic> information;
  final bool dfa;
  final double dfaWindowSeconds;
  final bool dfaShortEpoch;
  final String psdMethod;
  final double psdMultitaperNw;
  final bool psdMultitaperAdaptive;
  final double psdWindowSeconds;
  final String psdAverage;
  final List<Map<String, dynamic>> psdBands;
  final Map<String, dynamic> advancedParameters;
  final String referenceMode;
  final List<String> referenceChannels;
  final bool coh;
  final bool plv;
  final bool ciplv;
  final bool pli;
  final bool wpli;
  final bool removeNonEeg;
  final List<String> exclusions;

  /// Explicit non-EEG channel labels for this recording.  When non-empty the
  /// engine drops exactly these channels rather than applying its own built-in
  /// name heuristics, so the UI and the engine can never disagree.
  final List<String> nonEegChannels;

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'start_seconds': startSeconds,
    'end_seconds': endSeconds,
    'bin_seconds': binSeconds,
    'psd': psd,
    'individual_alpha': individualAlpha,
    'iaf_min_hz': iafMinHz,
    'iaf_max_hz': iafMaxHz,
    'spectral_ratios': spectralRatios,
    'psd_method': psdMethod,
    'psd_multitaper_nw': psdMultitaperNw,
    'psd_multitaper_adaptive': psdMultitaperAdaptive,
    'psd_window_seconds': psdWindowSeconds,
    'psd_average': psdAverage,
    'psd_bands': psdBands,
    'advanced_parameters': advancedParameters,
    'reference_mode': referenceMode,
    'reference_channels': referenceChannels,
    'fooof': fooof,
    'irasa': irasa,
    'nonlinear': nonlinear,
    'acw': acw,
    'connectivity': connectivity,
    'mic': mic,
    'mim': mim,
    'gc': gc,
    'gc_tr': gcTr,
    'gc_contrast': gcContrast,
    'information': information,
    'dfa': dfa,
    'dfa_window_seconds': dfaWindowSeconds,
    'dfa_short_epoch': dfaShortEpoch,
    'coh': coh,
    'plv': plv,
    'ciplv': ciplv,
    'pli': pli,
    'wpli': wpli,
    'remove_non_eeg': removeNonEeg,
    'exclusions': exclusions,
    'non_eeg_channels': nonEegChannels,
  };
}

/// Mutable analysis configuration shared by the Interactive and Batch tabs.
///
/// Both tabs bind to the *same* instance, which guarantees the two workflows
/// expose an identical option set: a feature added here shows up in both
/// places, and a setting changed in one tab carries over to the other.  This
/// replaces the previous arrangement where the Batch tab re-declared a subset
/// of the flags inline and silently omitted connectivity, duration mode and
/// source localisation.
class AnalysisConfig {
  bool erpEpochFirst = false;
  Map<String, dynamic> erpAnalysisProtocol = {};
  // ── Preprocessing ────────────────────────────────────────────────────────
  bool downsample = true;
  double downsampleFreq = 250;
  bool filter = true;
  double lowHz = 0.5;
  double highHz = 40;
  double notchHz = 50;
  bool badChannels = true;
  bool interpolate = true;
  bool interpolateRequireSurround = true;
  int interpolateMinNeighbors = 3;
  double interpolateMaxAngleDeg = 60.0;
  double interpolateMaxGapDeg = 210.0;
  bool epochBeforeOutput = false;
  double preprocessingEpochSeconds = 5;
  // ICA (runica / Picard + ICLabel) and optional BSS-CCA muscle cleaning.
  String icaMethod = 'none';
  bool icaBlink = true;
  bool icaOther = true;
  String icaEyeChannel = '';
  int icaBlinkEpochs = 20;
  double icaBlinkThreshold = 0.99;
  double icaBlinkThresholdFloor = 0.60;
  bool icaRemoveEcg = true;
  List<String> icaArtefacts = [];
  double icaOtherThreshold = 0.99;
  double icaOtherThresholdFloor = 0.60;
  bool icaFitAsr = true;
  double icaFitRepairCutoff = 7.5;
  int icaSeed = 1;
  String asrMode = 'off';
  double asrRepairCutoff = 10.0;
  String muscleMethod = 'none';
  int bsscaNRemove = 3;
  String? removedMethodsWarning;
  String? asrMigrationNote;
  String referenceMode = 'average';
  List<String> referenceChannels = [];
  int firTaps = 0;
  double badVarianceRatio = 25, splineRegularization = 1e-5;
  int splineStiffness = 4;
  String filterType = 'fir';
  int iirOrder = 4;
  String sourceMethod = 'mne', sourceModelPath = '';
  double notchWidthHz = 1, notchTransitionHz = 2, sourceSnr = 3;
  List<String> sourceRegions = [];

  // ── Stimulus-locked epochs (ERP) ────────────────────────────────────────
  bool stimEpochs = false;
  // ── Physiological event extraction (blinks, EOG, EMG surges, ECG R-peaks) ─
  bool extractPhysioEvents = false;
  bool physioDetectBlinks = true;
  bool physioDetectEyeMovements = true;
  bool physioDetectEmgSurges = true;
  bool physioDetectEcg = true;
  bool physioDetectArtifactBursts = false;
  String physioBlinkChannel = '';
  String physioEogChannel = '';
  String physioEmgChannel = '';
  String physioEcgChannel = '';
  double physioEyeMovementZ = 3.5;
  double physioEmgZ = 3.5;
  double physioEmgMinDurationSec = 0.25;
  double physioArtifactZ = 5.0;
  List<String> stimMarkers = const [];
  String stimPattern = '';
  Map<String, List<String>> stimMarkerGroups = {};
  Map<String, dynamic> stimResponseRules = {};
  double stimTmin = -0.5;
  double stimTmax = 1.2;
  bool stimBaseline = true;
  double stimBaselineStart = -0.2;
  double stimBaselineEnd = 0.0;
  String stimCropMarker = '';
  double stimCropMinutes = 0;

  StimEpochSpec? get stimEpochSpec => !stimEpochs
      ? null
      : StimEpochSpec(
          markers: {
            ...stimMarkers,
            ...stimMarkerGroups.values.expand((v) => v),
          }.toList(),
          markerGroups: stimMarkerGroups,
          responseRules: stimResponseRules,
          pattern: stimPattern,
          tmin: stimTmin,
          tmax: stimTmax,
          baseline: stimBaseline,
          baselineStart: stimBaselineStart,
          baselineEnd: stimBaselineEnd,
          cropStartMarker: stimCropMarker,
          cropMinutes: stimCropMinutes,
        );

  /// File suffix of preprocessed outputs ("-epo_clean" for stimulus epochs).
  String get cleanSuffix => stimEpochs ? '-epo_clean' : '_clean';

  // ── Source space ─────────────────────────────────────────────────────────
  bool sourceLocalization = false;

  // ── Epoching / duration ──────────────────────────────────────────────────
  double epochSeconds = 2;
  double epochOverlapSeconds = 0;
  double preprocessingOverlapSeconds = 0;
  bool subepochExisting = false;
  DurationMode mode = DurationMode.full;
  double startSeconds = 0;
  double endSeconds = 120;
  double binSeconds = 60;

  // ── Feature families ─────────────────────────────────────────────────────
  bool psd = true;
  bool individualAlpha = true;
  double iafMinHz = 7.0;
  double iafMaxHz = 14.0;
  bool spectralRatios = true;
  String psdMethod = 'welch';
  double psdMultitaperNw = 3.0;
  bool psdMultitaperAdaptive = true;
  double psdWindowSeconds = 1;
  String psdAverage = 'median';
  List<Map<String, dynamic>> psdBands = [];
  Map<String, dynamic> featureParameters = {};
  String featureReferenceMode = 'average';
  List<String> featureReferenceChannels = [];
  bool fooof = true;
  bool irasa = true;
  bool nonlinear = true;
  bool acw = true;

  // Multivariate connectivity
  bool mic = true;
  bool mim = false;
  bool gc = false;
  bool gcTr = false;
  bool gcContrast = false;
  bool spectralGraph = false;
  bool gcmi = false, transferEntropy = false;
  String connectivityOutput = 'both';
  double graphDensity = 0.2;
  // Graph theory (Louvain communities + node/global measures) on the connectivity matrices
  double louvainGamma = 1.0;
  int louvainRestarts = 10;
  // Explicit ROI -> ROI definition of MIC / MIM / GC (empty = built-in frontal -> parieto-occipital)
  List<String> roiSeed = [];
  List<String> roiTarget = [];
  String roiSeedName = '';
  String roiTargetName = '';
  int teMinDelay = 0, teMaxDelay = 1, teStep = 1;
  int teSourceHistory = 1, teTargetHistory = 1, teHistoryStep = 1;
  bool dfa = false;
  double dfaWindowSeconds = 60;
  bool dfaShortEpoch = false;
  bool detailedReport = false;

  // Bivariate connectivity
  bool coh = true;
  bool plv = false;
  bool ciplv = false;
  bool pli = false;
  bool wpli = false;

  bool get anyConnectivity =>
      gcmi ||
      transferEntropy ||
      mic ||
      mim ||
      gc ||
      gcTr ||
      gcContrast ||
      coh ||
      plv ||
      ciplv ||
      pli ||
      wpli;

  bool get anyFeature =>
      psd ||
      individualAlpha ||
      spectralRatios ||
      fooof ||
      irasa ||
      nonlinear ||
      dfa ||
      acw ||
      anyConnectivity;

  // ── Channel handling ─────────────────────────────────────────────────────
  /// Channels the user has marked as non-EEG.  These are excluded from bad
  /// channel detection, interpolation and the common average reference.
  bool removeNonEeg = true;
  List<String> manualBadChannels = [];

  /// Per-channel type overrides keyed by label -> ChannelKind.name
  /// (e.g. `'M1': 'eeg'`, `'HEOG': 'eog'`, `'Fp1': 'other'`).
  Map<String, String> channelKindOverrides = {};

  /// Optional batch channel mapping (raw label -> standardized EEG label or ''
  /// to exclude) and index fallback map.
  Map<String, String> batchChannelMapping = {};
  Map<int, String> batchChannelByIndex = {};

  /// Batch channel consistency policy: `'all'` or `'common_only'`.
  String batchChannelPolicy = 'all';

  /// Comma-separated filename exclusion patterns.
  List<String> exclusions = const ['OBD', 'HRDT', 'ARSQ'];

  // ── Outputs ──────────────────────────────────────────────────────────────
  /// Write one features CSV per input file.
  bool perFileCsv = true;

  /// Also write a single pooled CSV across all inputs.
  bool combinedCsv = false;

  bool generatePlots = true;

  /// Also write one combined TopoStats PDF (summary + every figure) and one
  /// stats table per recording next to the PNGs.
  bool topoStatsPdf = true;
  bool topoStatsPng = false;

  bool generatePdfReport = true;

  int nTopoWindows = 2;
  int smoothingWindow = 25;

  // ── Derived option objects ───────────────────────────────────────────────

  PreprocessingOptions toPreprocessingOptions({
    List<String> nonEegChannels = const [],
    bool sourceLocalizationOnly = false,
  }) {
    if (sourceLocalizationOnly) {
      return PreprocessingOptions(
        downsample: false,
        downsampleFreq: downsampleFreq,
        filter: false,
        lowHz: lowHz,
        highHz: highHz,
        notchHz: notchHz,
        badchannel: false,
        interpolate: false,
        referenceMode: referenceMode,
        referenceChannels: referenceChannels,
        firTaps: firTaps,
        badVarianceRatio: badVarianceRatio,
        splineStiffness: splineStiffness,
        splineRegularization: splineRegularization,
        filterType: filterType,
        iirOrder: iirOrder,
        notchWidthHz: notchWidthHz,
        notchTransitionHz: notchTransitionHz,
        sourceMethod: sourceMethod,
        sourceModelPath: sourceModelPath,
        sourceSnr: sourceSnr,
        sourceRegions: sourceRegions,
        sourceLocalization: true,
        epochBeforeOutput: false,
        nonEegChannels: nonEegChannels,
        manualBadChannels: manualBadChannels,
      );
    }
    return PreprocessingOptions(
      downsample: downsample,
      downsampleFreq: downsampleFreq,
      filter: filter,
      lowHz: lowHz,
      highHz: highHz,
      notchHz: notchHz,
      badchannel: badChannels,
      interpolate: interpolate,
      interpolateRequireSurround: interpolateRequireSurround,
      interpolateMinNeighbors: interpolateMinNeighbors,
      interpolateMaxAngleDeg: interpolateMaxAngleDeg,
      interpolateMaxGapDeg: interpolateMaxGapDeg,
      referenceMode: referenceMode,
      referenceChannels: referenceChannels,
      firTaps: firTaps,
      badVarianceRatio: badVarianceRatio,
      splineStiffness: splineStiffness,
      splineRegularization: splineRegularization,
      filterType: filterType,
      iirOrder: iirOrder,
      notchWidthHz: notchWidthHz,
      notchTransitionHz: notchTransitionHz,
      sourceMethod: sourceMethod,
      sourceModelPath: sourceModelPath,
      sourceSnr: sourceSnr,
      sourceRegions: sourceRegions,
      sourceLocalization: false,
      epochBeforeOutput: stimEpochs ? false : epochBeforeOutput,
      nonEegChannels: nonEegChannels,
      manualBadChannels: manualBadChannels,
      stimEpochs: stimEpochSpec,
      icaMethod: icaMethod,
      icaBlink: icaBlink,
      icaOther: icaOther,
      icaEyeChannel: icaEyeChannel,
      icaBlinkEpochs: icaBlinkEpochs,
      icaBlinkThreshold: icaBlinkThreshold,
      icaBlinkThresholdFloor: icaBlinkThresholdFloor,
      icaRemoveEcg: icaRemoveEcg,
      icaArtefacts: icaArtefacts,
      icaOtherThreshold: icaOtherThreshold,
      icaOtherThresholdFloor: icaOtherThresholdFloor,
      icaFitAsr: icaFitAsr,
      icaFitRepairCutoff: icaFitRepairCutoff,
      icaSeed: icaSeed,
      asrMode: asrMode,
      asrRepairCutoff: asrRepairCutoff,
      muscleMethod: muscleMethod,
      bsscaNRemove: bsscaNRemove,
      removedMethodsWarning: removedMethodsWarning,
      asrMigrationNote: asrMigrationNote,
    );
  }

  ExtractionOptions toExtractionOptions({
    List<String> nonEegChannels = const [],
    bool applyExclusions = true,
    bool isSourceSpace = false,
  }) => ExtractionOptions(
    mode: mode,
    startSeconds: startSeconds,
    endSeconds: endSeconds,
    binSeconds: binSeconds,
    psd: psd,
    individualAlpha: individualAlpha,
    iafMinHz: iafMinHz,
    iafMaxHz: iafMaxHz,
    spectralRatios: spectralRatios,
    fooof: fooof,
    irasa: irasa,
    nonlinear: nonlinear,
    dfa: dfa,
    dfaWindowSeconds: dfaWindowSeconds,
    dfaShortEpoch: dfaShortEpoch,
    acw: acw,
    connectivity: anyConnectivity,
    mic: mic,
    mim: mim,
    gc: gc,
    gcTr: gcTr,
    gcContrast: gcContrast,
    information: {
      'spectral_graph': spectralGraph,
      'gcmi': gcmi,
      'te': transferEntropy,
      'output': connectivityOutput,
      'graph_density': graphDensity,
      'te_min_delay': teMinDelay,
      'te_max_delay': teMaxDelay,
      'te_step': teStep,
      'te_source_history': teSourceHistory,
      'te_target_history': teTargetHistory,
      'te_history_step': teHistoryStep,
      'te_estimator': 'time_copula_cmi',
      'louvain_gamma': louvainGamma,
      'louvain_restarts': louvainRestarts,
      'roi_seed': List<String>.from(roiSeed),
      'roi_target': List<String>.from(roiTarget),
      'roi_seed_name': roiSeedName,
      'roi_target_name': roiTargetName,
    },
    psdMethod: psdMethod,
    psdMultitaperNw: psdMultitaperNw,
    psdMultitaperAdaptive: psdMultitaperAdaptive,
    psdWindowSeconds: psdWindowSeconds,
    psdAverage: psdAverage,
    psdBands: psdBands,
    advancedParameters: featureParameters,
    referenceMode: isSourceSpace ? 'none' : featureReferenceMode,
    referenceChannels: isSourceSpace ? const [] : featureReferenceChannels,
    coh: coh,
    plv: plv,
    ciplv: ciplv,
    pli: pli,
    wpli: wpli,
    removeNonEeg: isSourceSpace ? false : removeNonEeg,
    exclusions: applyExclusions ? exclusions : const [],
    nonEegChannels: isSourceSpace ? const [] : nonEegChannels,
  );

  Map<String, dynamic> toPreprocessingJson() => {
    'schema': 'ccs-preprocessing-pipeline-v1',
    'downsample': downsample,
    'downsample_freq': downsampleFreq,
    'filter': filter,
    'low_hz': lowHz,
    'high_hz': highHz,
    'notch_hz': notchHz,
    'bad_channels': badChannels,
    'manual_bad_channels': manualBadChannels,
    'interpolate': interpolate,
    'interpolate_require_surround': interpolateRequireSurround,
    'interpolate_min_neighbors': interpolateMinNeighbors,
    'interpolate_max_angle_deg': interpolateMaxAngleDeg,
    'interpolate_max_gap_deg': interpolateMaxGapDeg,
    'epoch_before_output': epochBeforeOutput,
    'preprocessing_epoch_seconds': preprocessingEpochSeconds,
    'ica_method': icaMethod,
    'ica_blink': icaBlink,
    'ica_other': icaOther,
    'ica_eye_channel': icaEyeChannel,
    'ica_blink_epochs': icaBlinkEpochs,
    'ica_blink_threshold': icaBlinkThreshold,
    'ica_blink_threshold_floor': icaBlinkThresholdFloor,
    'ica_remove_ecg': icaRemoveEcg,
    'ica_artefacts': icaArtefacts,
    'ica_other_threshold': icaOtherThreshold,
    'ica_other_threshold_floor': icaOtherThresholdFloor,
    'ica_fit_asr': icaFitAsr,
    'ica_fit_repair_cutoff': icaFitRepairCutoff,
    'ica_seed': icaSeed,
    'asr_mode': asrMode,
    'asr_repair_cutoff': asrRepairCutoff,
    'muscle_method': muscleMethod,
    'bssca_n_remove': bsscaNRemove,
    'reference_mode': referenceMode,
    'reference_channels': referenceChannels,
    'fir_taps': firTaps,
    'bad_variance_ratio': badVarianceRatio,
    'spline_regularization': splineRegularization,
    'spline_stiffness': splineStiffness,
    'filter_type': filterType,
    'iir_order': iirOrder,
    'notch_width_hz': notchWidthHz,
    'notch_transition_hz': notchTransitionHz,
    'source_localization': sourceLocalization,
    'source_method': sourceMethod,
    'source_model_path': sourceModelPath,
    'source_snr': sourceSnr,
    'source_regions': sourceRegions,
    'stim_epochs': stimEpochs,
    'stim_markers': stimMarkers,
    'stim_pattern': stimPattern,
    'stim_marker_groups': stimMarkerGroups,
    'stim_response_rules': stimResponseRules,
    'stim_tmin': stimTmin,
    'stim_tmax': stimTmax,
    'stim_baseline': stimBaseline,
    'stim_baseline_start': stimBaselineStart,
    'stim_baseline_end': stimBaselineEnd,
    'stim_crop_marker': stimCropMarker,
    'stim_crop_minutes': stimCropMinutes,
    'extract_physio_events': extractPhysioEvents,
    'physio_detect_blinks': physioDetectBlinks,
    'physio_detect_eye_movements': physioDetectEyeMovements,
    'physio_detect_emg_surges': physioDetectEmgSurges,
    'physio_detect_ecg': physioDetectEcg,
    'physio_detect_artifact_bursts': physioDetectArtifactBursts,
    'physio_blink_channel': physioBlinkChannel,
    'physio_eog_channel': physioEogChannel,
    'physio_emg_channel': physioEmgChannel,
    'physio_ecg_channel': physioEcgChannel,
    'physio_eye_movement_z': physioEyeMovementZ,
    'physio_emg_z': physioEmgZ,
    'physio_emg_min_duration_sec': physioEmgMinDurationSec,
    'physio_artifact_z': physioArtifactZ,
    'channel_kind_overrides': channelKindOverrides,
    'batch_channel_mapping': batchChannelMapping,
    'batch_channel_by_index': {
      for (final e in batchChannelByIndex.entries) '${e.key}': e.value,
    },
    'batch_channel_policy': batchChannelPolicy,
  };

  static List<String> _stringList(Object? value) => value is List
      ? [for (final item in value) '$item']
      : <String>[];

  void applyPreprocessingJson(Map<String, dynamic> json) {
    if (json['downsample'] is bool) downsample = json['downsample'] as bool;
    if (json['downsample_freq'] is num)
      downsampleFreq = (json['downsample_freq'] as num).toDouble();
    if (json['filter'] is bool) filter = json['filter'] as bool;
    if (json['low_hz'] is num) lowHz = (json['low_hz'] as num).toDouble();
    if (json['high_hz'] is num) highHz = (json['high_hz'] as num).toDouble();
    if (json['notch_hz'] is num) notchHz = (json['notch_hz'] as num).toDouble();
    if (json['bad_channels'] is bool)
      badChannels = json['bad_channels'] as bool;
    if (json['manual_bad_channels'] is List)
      manualBadChannels = _stringList(json['manual_bad_channels']);
    if (json['interpolate'] is bool) interpolate = json['interpolate'] as bool;
    if (json['interpolate_require_surround'] is bool)
      interpolateRequireSurround = json['interpolate_require_surround'] as bool;
    if (json['interpolate_min_neighbors'] is num)
      interpolateMinNeighbors =
          (json['interpolate_min_neighbors'] as num).toInt();
    if (json['interpolate_max_angle_deg'] is num)
      interpolateMaxAngleDeg =
          (json['interpolate_max_angle_deg'] as num).toDouble();
    if (json['interpolate_max_gap_deg'] is num)
      interpolateMaxGapDeg =
          (json['interpolate_max_gap_deg'] as num).toDouble();
    removedMethodsWarning = detectRemovedMethodsWarning(json);
    asrMigrationNote = detectAsrMigrationNote(json);
    if (json['epoch_before_output'] is bool) {
      epochBeforeOutput = json['epoch_before_output'] as bool;
    } else if (json['epoch_before_gedai'] is bool) {
      epochBeforeOutput = json['epoch_before_gedai'] as bool;
    }
    if (json['preprocessing_epoch_seconds'] is num)
      preprocessingEpochSeconds = (json['preprocessing_epoch_seconds'] as num)
          .toDouble();
    if (json['ica_method'] is String) icaMethod = json['ica_method'] as String;
    if (json['ica_blink'] is bool) icaBlink = json['ica_blink'] as bool;
    if (json['ica_other'] is bool) icaOther = json['ica_other'] as bool;
    if (json['ica_eye_channel'] is String)
      icaEyeChannel = json['ica_eye_channel'] as String;
    if (json['ica_blink_epochs'] is num)
      icaBlinkEpochs = (json['ica_blink_epochs'] as num).toInt();
    if (json['ica_blink_threshold'] is num)
      icaBlinkThreshold = (json['ica_blink_threshold'] as num).toDouble();
    if (json['ica_blink_threshold_floor'] is num)
      icaBlinkThresholdFloor = (json['ica_blink_threshold_floor'] as num)
          .toDouble();
    if (json['ica_remove_ecg'] is bool)
      icaRemoveEcg = json['ica_remove_ecg'] as bool;
    if (json['ica_artefacts'] is List)
      icaArtefacts = _stringList(json['ica_artefacts']);
    if (json['ica_other_threshold'] is num)
      icaOtherThreshold = (json['ica_other_threshold'] as num).toDouble();
    if (json['ica_other_threshold_floor'] is num)
      icaOtherThresholdFloor = (json['ica_other_threshold_floor'] as num)
          .toDouble();
    if (json['ica_fit_asr'] is bool) icaFitAsr = json['ica_fit_asr'] as bool;
    if (json['ica_fit_repair_cutoff'] is num) {
      icaFitRepairCutoff = (json['ica_fit_repair_cutoff'] as num).toDouble();
    } else if (json['ica_fit_asr_cutoff'] is num) {
      icaFitRepairCutoff = (json['ica_fit_asr_cutoff'] as num).toDouble() * 0.5;
    }
    if (json['ica_seed'] is num) icaSeed = (json['ica_seed'] as num).toInt();
    if (json['asr_mode'] is String) {
      final m = json['asr_mode'] as String;
      asrMode = const ['correct', 'reject'].contains(m) ? m : 'off';
    }
    if (json['asr_repair_cutoff'] is num) {
      asrRepairCutoff = (json['asr_repair_cutoff'] as num).toDouble();
    } else if (json['asr_cutoff'] is num) {
      asrRepairCutoff = (json['asr_cutoff'] as num).toDouble() * 0.5;
    }
    if (json['muscle_method'] is String) {
      muscleMethod = _sanitizeMuscleMethod(json['muscle_method']);
    }
    if (json['bssca_n_remove'] is num) {
      bsscaNRemove = (json['bssca_n_remove'] as num).toInt();
    } else if (json['bsscca_n_remove'] is num) {
      bsscaNRemove = (json['bsscca_n_remove'] as num).toInt();
    }
    if (json['dfa'] is bool) {
      dfa = json['dfa'] as bool;
    } else if (json['dfa_fei'] is bool) {
      dfa = json['dfa_fei'] as bool;
    }
    if (json['dfa_window_seconds'] is num) {
      dfaWindowSeconds = (json['dfa_window_seconds'] as num).toDouble();
    } else if (json['dfa_fei_window_seconds'] is num) {
      dfaWindowSeconds = (json['dfa_fei_window_seconds'] as num).toDouble();
    }
    if (json['dfa_short_epoch'] is bool) {
      dfaShortEpoch = json['dfa_short_epoch'] as bool;
    } else if (json['dfa_fei_short_epoch'] is bool) {
      dfaShortEpoch = json['dfa_fei_short_epoch'] as bool;
    }
    if (json['reference_mode'] is String)
      referenceMode = json['reference_mode'] as String;
    if (json['reference_channels'] is List)
      referenceChannels = _stringList(json['reference_channels']);
    if (json['fir_taps'] is num) firTaps = (json['fir_taps'] as num).toInt();
    if (json['bad_variance_ratio'] is num)
      badVarianceRatio = (json['bad_variance_ratio'] as num).toDouble();
    if (json['spline_regularization'] is num)
      splineRegularization = (json['spline_regularization'] as num).toDouble();
    if (json['spline_stiffness'] is num)
      splineStiffness = (json['spline_stiffness'] as num).toInt();
    if (json['filter_type'] is String)
      filterType = json['filter_type'] as String;
    if (json['iir_order'] is num) iirOrder = (json['iir_order'] as num).toInt();
    if (json['notch_width_hz'] is num)
      notchWidthHz = (json['notch_width_hz'] as num).toDouble();
    if (json['notch_transition_hz'] is num)
      notchTransitionHz = (json['notch_transition_hz'] as num).toDouble();
    if (json['source_localization'] is bool)
      sourceLocalization = json['source_localization'] as bool;
    if (json['source_method'] is String)
      sourceMethod = json['source_method'] as String;
    if (json['source_model_path'] is String)
      sourceModelPath = json['source_model_path'] as String;
    if (json['source_snr'] is num)
      sourceSnr = (json['source_snr'] as num).toDouble();
    if (json['source_regions'] is List)
      sourceRegions = _stringList(json['source_regions']);
    if (json['stim_epochs'] is bool) stimEpochs = json['stim_epochs'] as bool;
    if (json['stim_markers'] is List)
      stimMarkers = _stringList(json['stim_markers']);
    if (json['stim_pattern'] is String)
      stimPattern = json['stim_pattern'] as String;
    if (json['stim_marker_groups'] is Map) {
      stimMarkerGroups = {
        for (final entry in (json['stim_marker_groups'] as Map).entries)
          if (entry.value is List)
            entry.key.toString(): _stringList(entry.value),
      };
    }
    if (json['stim_response_rules'] is Map) {
      stimResponseRules = Map<String, dynamic>.from(
        json['stim_response_rules'] as Map,
      );
    }
    if (json['stim_tmin'] is num)
      stimTmin = (json['stim_tmin'] as num).toDouble();
    if (json['stim_tmax'] is num)
      stimTmax = (json['stim_tmax'] as num).toDouble();
    if (json['stim_baseline'] is bool)
      stimBaseline = json['stim_baseline'] as bool;
    if (json['stim_baseline_start'] is num)
      stimBaselineStart = (json['stim_baseline_start'] as num).toDouble();
    if (json['stim_baseline_end'] is num)
      stimBaselineEnd = (json['stim_baseline_end'] as num).toDouble();
    if (json['stim_crop_marker'] is String)
      stimCropMarker = json['stim_crop_marker'] as String;
    if (json['stim_crop_minutes'] is num)
      stimCropMinutes = (json['stim_crop_minutes'] as num).toDouble();
    if (json['extract_physio_events'] is bool)
      extractPhysioEvents = json['extract_physio_events'] as bool;
    if (json['physio_detect_blinks'] is bool)
      physioDetectBlinks = json['physio_detect_blinks'] as bool;
    if (json['physio_detect_eye_movements'] is bool)
      physioDetectEyeMovements = json['physio_detect_eye_movements'] as bool;
    if (json['physio_detect_emg_surges'] is bool)
      physioDetectEmgSurges = json['physio_detect_emg_surges'] as bool;
    if (json['physio_detect_ecg'] is bool)
      physioDetectEcg = json['physio_detect_ecg'] as bool;
    if (json['physio_detect_artifact_bursts'] is bool)
      physioDetectArtifactBursts =
          json['physio_detect_artifact_bursts'] as bool;
    if (json['physio_blink_channel'] is String)
      physioBlinkChannel = json['physio_blink_channel'] as String;
    if (json['physio_eog_channel'] is String)
      physioEogChannel = json['physio_eog_channel'] as String;
    if (json['physio_emg_channel'] is String)
      physioEmgChannel = json['physio_emg_channel'] as String;
    if (json['physio_ecg_channel'] is String)
      physioEcgChannel = json['physio_ecg_channel'] as String;
    if (json['physio_eye_movement_z'] is num)
      physioEyeMovementZ = (json['physio_eye_movement_z'] as num).toDouble();
    if (json['physio_emg_z'] is num)
      physioEmgZ = (json['physio_emg_z'] as num).toDouble();
    if (json['physio_emg_min_duration_sec'] is num)
      physioEmgMinDurationSec =
          (json['physio_emg_min_duration_sec'] as num).toDouble();
    if (json['physio_artifact_z'] is num)
      physioArtifactZ = (json['physio_artifact_z'] as num).toDouble();
    if (json['channel_kind_overrides'] is Map) {
      channelKindOverrides = {
        for (final e in (json['channel_kind_overrides'] as Map).entries)
          if (e.value != null) '${e.key}': '${e.value}',
      };
    }
    if (json['batch_channel_mapping'] is Map) {
      batchChannelMapping = {
        for (final e in (json['batch_channel_mapping'] as Map).entries)
          '${e.key}': '${e.value ?? ''}',
      };
    }
    if (json['batch_channel_by_index'] is Map) {
      batchChannelByIndex = {
        for (final e in (json['batch_channel_by_index'] as Map).entries)
          if (int.tryParse('${e.key}') != null)
            int.parse('${e.key}'): '${e.value ?? ''}',
      };
    }
    if (json['batch_channel_policy'] is String) {
      final p = json['batch_channel_policy'] as String;
      if (p == 'all' || p == 'common_only') {
        batchChannelPolicy = p;
      }
    }
  }

  static String get defaultPipelinePath {
    final env = Platform.environment;
    final root = Platform.isWindows ? env['APPDATA'] : env['XDG_CONFIG_HOME'];
    return '${root ?? '${env['HOME'] ?? Directory.current.path}/.config'}/ccs-eeg-studio/preprocessing_pipeline.json';
  }

  Future<void> saveDefaultPipeline() async {
    try {
      final file = File(defaultPipelinePath);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(toPreprocessingJson()),
      );
    } catch (_) {}
  }

  Future<bool> loadDefaultPipeline() async {
    try {
      final file = File(defaultPipelinePath);
      if (file.existsSync()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        applyPreprocessingJson(json);
        return true;
      }
    } catch (_) {}
    return false;
  }
}

/// Restore legacy trial zero only from recorded timing, never from the filename.
double? recordedEpochZero(Map<String, dynamic> meta, [int depth = 0]) {
  if (depth > 16) return null;
  final direct = meta['epoch_tmin'];
  if (direct is num && direct.isFinite) return direct.toDouble();
  final protocol = meta['epoch_protocol'];
  if (protocol is Map &&
      protocol['tmin'] is num &&
      (protocol['tmin'] as num).isFinite) {
    return (protocol['tmin'] as num).toDouble();
  }
  for (final key in ['provenance', 'parent_provenance']) {
    if (meta[key] is Map) {
      final value = recordedEpochZero(
        Map<String, dynamic>.from(meta[key] as Map),
        depth + 1,
      );
      if (value != null) return value;
    }
  }
  return null;
}
