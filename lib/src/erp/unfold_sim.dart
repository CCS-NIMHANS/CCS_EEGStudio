// Source: UnfoldSim.jl (MIT), https://github.com/unfoldtoolbox/UnfoldSim.jl
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../models.dart';
import '../topostats/mne_constants.dart';

enum UnfoldBasisShape { hanning, gaussian, gamma }

enum UnfoldOnsetType { uniform, logNormal, exponential, fixed }

enum UnfoldNoiseType { pink, red, white, none }

enum UnfoldChannelSet { standard19, standard32 }

class UnfoldComponent {
  const UnfoldComponent({
    required this.name,
    required this.onsetMs,
    required this.widthMs,
    required this.amplitudeUv,
    this.basisShape = UnfoldBasisShape.hanning,
    this.targetChannel = 'Pz',
    this.spatialSigma = 0.065,
    this.conditionEffects = const {},
    this.covariateSlope = 0.0,
    this.covariateQuad = 0.0,
    this.groupEffects = const {},
    this.subjectRandomSd = 0.8,
    this.latencyJitterMs = 0.0,
  });

  final String name;
  final double onsetMs;
  final double widthMs;
  final double amplitudeUv;
  final UnfoldBasisShape basisShape;
  final String targetChannel;
  final double spatialSigma;
  final Map<String, double> conditionEffects;
  final double covariateSlope;
  final double covariateQuad;
  final Map<String, double> groupEffects;
  final double subjectRandomSd;
  final double latencyJitterMs;

  UnfoldComponent copyWith({
    String? name,
    double? onsetMs,
    double? widthMs,
    double? amplitudeUv,
    UnfoldBasisShape? basisShape,
    String? targetChannel,
    double? spatialSigma,
    Map<String, double>? conditionEffects,
    double? covariateSlope,
    double? covariateQuad,
    Map<String, double>? groupEffects,
    double? subjectRandomSd,
    double? latencyJitterMs,
  }) {
    return UnfoldComponent(
      name: name ?? this.name,
      onsetMs: onsetMs ?? this.onsetMs,
      widthMs: widthMs ?? this.widthMs,
      amplitudeUv: amplitudeUv ?? this.amplitudeUv,
      basisShape: basisShape ?? this.basisShape,
      targetChannel: targetChannel ?? this.targetChannel,
      spatialSigma: spatialSigma ?? this.spatialSigma,
      conditionEffects: conditionEffects ?? this.conditionEffects,
      covariateSlope: covariateSlope ?? this.covariateSlope,
      covariateQuad: covariateQuad ?? this.covariateQuad,
      groupEffects: groupEffects ?? this.groupEffects,
      subjectRandomSd: subjectRandomSd ?? this.subjectRandomSd,
      latencyJitterMs: latencyJitterMs ?? this.latencyJitterMs,
    );
  }

  /// Evaluates normalized basis kernel [0..1] at [relMs] after component onset.
  double evalBasis(double relMs) {
    if (relMs < 0 || widthMs <= 0) return 0.0;
    switch (basisShape) {
      case UnfoldBasisShape.hanning:
        if (relMs > widthMs) return 0.0;
        final x = relMs / widthMs;
        return 0.5 * (1.0 - math.cos(2.0 * math.pi * x));
      case UnfoldBasisShape.gaussian:
        if (relMs > widthMs * 1.5) return 0.0;
        final center = widthMs * 0.5;
        final sigma = widthMs / 5.0;
        final z = (relMs - center) / math.max(1e-6, sigma);
        return math.exp(-0.5 * z * z);
      case UnfoldBasisShape.gamma:
        // Skewed unimodal response peaking around 35% of widthMs
        if (relMs > widthMs * 1.8) return 0.0;
        final tau = math.max(1.0, widthMs * 0.22);
        final peak = 2.0 * tau;
        final norm = math.pow(peak / tau, 2) * math.exp(-2.0);
        final t = relMs;
        return ((t / tau) * (t / tau) * math.exp(-t / tau)) /
            math.max(1e-9, norm);
    }
  }
}

class UnfoldDesign {
  const UnfoldDesign({
    this.nSubjects = 1,
    this.groups = const ['Control'],
    this.conditions = const ['CondA', 'CondB'],
    this.nTrialsPerCondition = 40,
    this.hasContinuousCovariate = true,
    this.covariateName = 'ReactionTime',
    this.covariateMin = 250.0,
    this.covariateMax = 750.0,
    this.sampleRate = 250.0,
    this.channelSet = UnfoldChannelSet.standard19,
    this.seed = 42,
  });

  final int nSubjects;
  final List<String> groups;
  final List<String> conditions;
  final int nTrialsPerCondition;
  final bool hasContinuousCovariate;
  final String covariateName;
  final double covariateMin;
  final double covariateMax;
  final double sampleRate;
  final UnfoldChannelSet channelSet;
  final int seed;

  UnfoldDesign copyWith({
    int? nSubjects,
    List<String>? groups,
    List<String>? conditions,
    int? nTrialsPerCondition,
    bool? hasContinuousCovariate,
    String? covariateName,
    double? covariateMin,
    double? covariateMax,
    double? sampleRate,
    UnfoldChannelSet? channelSet,
    int? seed,
  }) {
    return UnfoldDesign(
      nSubjects: nSubjects ?? this.nSubjects,
      groups: groups ?? this.groups,
      conditions: conditions ?? this.conditions,
      nTrialsPerCondition: nTrialsPerCondition ?? this.nTrialsPerCondition,
      hasContinuousCovariate:
          hasContinuousCovariate ?? this.hasContinuousCovariate,
      covariateName: covariateName ?? this.covariateName,
      covariateMin: covariateMin ?? this.covariateMin,
      covariateMax: covariateMax ?? this.covariateMax,
      sampleRate: sampleRate ?? this.sampleRate,
      channelSet: channelSet ?? this.channelSet,
      seed: seed ?? this.seed,
    );
  }
}

class UnfoldOnset {
  const UnfoldOnset({
    this.type = UnfoldOnsetType.uniform,
    this.offsetMs = 300.0,
    this.spreadMs = 350.0,
  });

  final UnfoldOnsetType type;
  final double offsetMs;
  final double spreadMs;

  UnfoldOnset copyWith({
    UnfoldOnsetType? type,
    double? offsetMs,
    double? spreadMs,
  }) {
    return UnfoldOnset(
      type: type ?? this.type,
      offsetMs: offsetMs ?? this.offsetMs,
      spreadMs: spreadMs ?? this.spreadMs,
    );
  }

  double sampleIsiMs(math.Random rng, double Function() nextGauss) {
    final off = math.max(50.0, offsetMs);
    final spr = math.max(0.0, spreadMs);
    switch (type) {
      case UnfoldOnsetType.fixed:
        return off;
      case UnfoldOnsetType.uniform:
        return off + rng.nextDouble() * spr;
      case UnfoldOnsetType.logNormal:
        final med = math.max(40.0, spr > 0 ? spr : 200.0);
        return off + med * math.exp(0.45 * nextGauss());
      case UnfoldOnsetType.exponential:
        final mean = math.max(40.0, spr > 0 ? spr : 250.0);
        final u = (1.0 - rng.nextDouble()).clamp(1e-6, 1.0);
        return off - mean * math.log(u);
    }
  }
}

class UnfoldNoise {
  const UnfoldNoise({
    this.type = UnfoldNoiseType.pink,
    this.rmsUv = 4.5,
    this.spatialCorrelation = 0.25,
    this.lineNoiseHz = 0.0,
    this.lineNoiseUv = 1.0,
    this.alphaBurstUv = 1.2,
    this.blinkRatePerMin = 6.0,
    this.blinkAmplitudeUv = 45.0,
  });

  final UnfoldNoiseType type;
  final double rmsUv;
  final double spatialCorrelation;
  final double lineNoiseHz;
  final double lineNoiseUv;
  final double alphaBurstUv;
  final double blinkRatePerMin;
  final double blinkAmplitudeUv;

  UnfoldNoise copyWith({
    UnfoldNoiseType? type,
    double? rmsUv,
    double? spatialCorrelation,
    double? lineNoiseHz,
    double? lineNoiseUv,
    double? alphaBurstUv,
    double? blinkRatePerMin,
    double? blinkAmplitudeUv,
  }) {
    return UnfoldNoise(
      type: type ?? this.type,
      rmsUv: rmsUv ?? this.rmsUv,
      spatialCorrelation: spatialCorrelation ?? this.spatialCorrelation,
      lineNoiseHz: lineNoiseHz ?? this.lineNoiseHz,
      lineNoiseUv: lineNoiseUv ?? this.lineNoiseUv,
      alphaBurstUv: alphaBurstUv ?? this.alphaBurstUv,
      blinkRatePerMin: blinkRatePerMin ?? this.blinkRatePerMin,
      blinkAmplitudeUv: blinkAmplitudeUv ?? this.blinkAmplitudeUv,
    );
  }
}

class SimEventRow {
  const SimEventRow({
    required this.index,
    required this.onsetSeconds,
    required this.condition,
    required this.covariateValue,
    required this.covariateZ,
    required this.isiMs,
    required this.overlapping,
  });

  final int index;
  final double onsetSeconds;
  final String condition;
  final double covariateValue;
  final double covariateZ;
  final double isiMs;
  final bool overlapping;
}

class SubjectSimData {
  const SubjectSimData({
    required this.subjectId,
    required this.group,
    required this.sampleRate,
    required this.labels,
    required this.channels,
    required this.markers,
    required this.events,
    required this.timesMs,
    required this.groundTruthByCondition,
    required this.conventionalAverageByCondition,
    required this.overlapFraction,
    required this.meanIsiMs,
  });

  final String subjectId;
  final String group;
  final double sampleRate;
  final List<String> labels;
  final List<List<double>> channels;
  final List<EegMarker> markers;
  final List<SimEventRow> events;
  final List<double> timesMs;
  final Map<String, List<List<double>>> groundTruthByCondition;
  final Map<String, List<List<double>>> conventionalAverageByCondition;
  final double overlapFraction;
  final double meanIsiMs;

  int get nSamples => channels.isEmpty ? 0 : channels.first.length;
  double get durationSeconds => nSamples / sampleRate;

  EegRecording toEegRecording({String path = 'unfold_sim.ccseeg'}) {
    final preview = [
      for (final ch in channels)
        Float32List.fromList(ch.map((v) => v.toDouble()).toList()),
    ];
    return EegRecording(
      path: path,
      sampleRate: sampleRate,
      labels: labels,
      preview: preview.map((f) => f).toList(),
      sampleCount: nSamples,
      format: 'ccseeg-v1',
      markers: markers,
      provenance: {
        'simulator': 'UnfoldSim (CCS EEG Studio port)',
        'subject_id': subjectId,
        'group': group,
        'overlap_fraction': overlapFraction,
        'mean_isi_ms': meanIsiMs,
      },
    );
  }
}

class UnfoldSimPreset {
  const UnfoldSimPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.design,
    required this.components,
    required this.onset,
    required this.noise,
  });

  final String id;
  final String name;
  final String description;
  final UnfoldDesign design;
  final List<UnfoldComponent> components;
  final UnfoldOnset onset;
  final UnfoldNoise noise;
}

class UnfoldSimEngine {
  static const List<String> channels19 = [
    'Fp1',
    'Fp2',
    'F7',
    'F3',
    'Fz',
    'F4',
    'F8',
    'T7',
    'C3',
    'Cz',
    'C4',
    'T8',
    'P7',
    'P3',
    'Pz',
    'P4',
    'P8',
    'O1',
    'O2',
  ];

  static const List<String> channels32 = [
    'Fp1',
    'Fp2',
    'F7',
    'F3',
    'Fz',
    'F4',
    'F8',
    'FC5',
    'FC1',
    'FC2',
    'FC6',
    'T7',
    'C3',
    'Cz',
    'C4',
    'T8',
    'TP9',
    'CP5',
    'CP1',
    'CP2',
    'CP6',
    'TP10',
    'P7',
    'P3',
    'Pz',
    'P4',
    'P8',
    'PO9',
    'O1',
    'Oz',
    'O2',
    'PO10',
  ];

  static List<UnfoldSimPreset> presets() => [
    const UnfoldSimPreset(
      id: 'predef_eeg',
      name: 'Classic P100 / N170 / P300 (predef_eeg)',
      description:
          'Standard UnfoldSim.jl 3-component ERP complex with Face vs Car condition effects, ReactionTime covariate, overlapping uniform onsets, and 1/f pink noise.',
      design: UnfoldDesign(
        nSubjects: 1,
        groups: ['Control'],
        conditions: ['Car', 'Face'],
        nTrialsPerCondition: 50,
        hasContinuousCovariate: true,
        covariateName: 'ReactionTime',
        covariateMin: 250,
        covariateMax: 750,
        sampleRate: 250,
        channelSet: UnfoldChannelSet.standard19,
        seed: 42,
      ),
      components: [
        UnfoldComponent(
          name: 'P100',
          onsetMs: 60,
          widthMs: 80,
          amplitudeUv: 4.5,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'O2',
          spatialSigma: 0.055,
          conditionEffects: {'Car': 0.0, 'Face': 0.5},
          covariateSlope: 0.0,
        ),
        UnfoldComponent(
          name: 'N170',
          onsetMs: 130,
          widthMs: 80,
          amplitudeUv: -5.5,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'P8',
          spatialSigma: 0.055,
          conditionEffects: {'Car': 0.0, 'Face': -3.5},
          covariateSlope: -0.6,
        ),
        UnfoldComponent(
          name: 'P300',
          onsetMs: 250,
          widthMs: 240,
          amplitudeUv: 5.5,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'Pz',
          spatialSigma: 0.075,
          conditionEffects: {'Car': 0.0, 'Face': 2.5},
          covariateSlope: 1.4,
        ),
      ],
      onset: UnfoldOnset(
        type: UnfoldOnsetType.uniform,
        offsetMs: 280,
        spreadMs: 320,
      ),
      noise: UnfoldNoise(
        type: UnfoldNoiseType.pink,
        rmsUv: 4.0,
        spatialCorrelation: 0.25,
        alphaBurstUv: 1.2,
        blinkRatePerMin: 6,
      ),
    ),
    const UnfoldSimPreset(
      id: 'oddball_overlap',
      name: 'Oddball P300 + Heavy Overlap',
      description:
          'Frequent vs Rare vs Distractor paradigm with fast log-normal ISIs demonstrating how overlap distorts conventional epoched ERPs.',
      design: UnfoldDesign(
        nSubjects: 1,
        groups: ['Control'],
        conditions: ['Freq', 'Rare', 'Distr'],
        nTrialsPerCondition: 40,
        hasContinuousCovariate: false,
        sampleRate: 250,
        channelSet: UnfoldChannelSet.standard32,
        seed: 7,
      ),
      components: [
        UnfoldComponent(
          name: 'N100',
          onsetMs: 70,
          widthMs: 70,
          amplitudeUv: -3.2,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'Fz',
          spatialSigma: 0.06,
          conditionEffects: {'Freq': 0.0, 'Rare': -0.8, 'Distr': -1.2},
        ),
        UnfoldComponent(
          name: 'P300',
          onsetMs: 240,
          widthMs: 280,
          amplitudeUv: 1.2,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'Pz',
          spatialSigma: 0.08,
          conditionEffects: {'Freq': 0.0, 'Rare': 4.8, 'Distr': 7.5},
        ),
      ],
      onset: UnfoldOnset(
        type: UnfoldOnsetType.logNormal,
        offsetMs: 220,
        spreadMs: 220,
      ),
      noise: UnfoldNoise(
        type: UnfoldNoiseType.pink,
        rmsUv: 4.5,
        spatialCorrelation: 0.30,
        alphaBurstUv: 1.0,
        blinkRatePerMin: 8,
      ),
    ),
    const UnfoldSimPreset(
      id: 'two_group_lmm',
      name: '2-Group Clinical Study (Multi-Subject)',
      description:
          'Multi-subject hierarchical dataset (Control vs Meditator) with subject random intercepts and group × condition modulation for Group Statistics & LMM benchmarking.',
      design: UnfoldDesign(
        nSubjects: 12,
        groups: ['CON', 'EXP'],
        conditions: ['Freq', 'Rare'],
        nTrialsPerCondition: 40,
        hasContinuousCovariate: true,
        covariateName: 'Attention',
        covariateMin: 0,
        covariateMax: 100,
        sampleRate: 250,
        channelSet: UnfoldChannelSet.standard19,
        seed: 101,
      ),
      components: [
        UnfoldComponent(
          name: 'N170',
          onsetMs: 120,
          widthMs: 80,
          amplitudeUv: -4.0,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'P7',
          spatialSigma: 0.06,
          conditionEffects: {'Freq': 0.0, 'Rare': -1.5},
          groupEffects: {'CON': 0.0, 'EXP': -0.5},
          subjectRandomSd: 0.9,
        ),
        UnfoldComponent(
          name: 'P300',
          onsetMs: 250,
          widthMs: 260,
          amplitudeUv: 2.0,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'Pz',
          spatialSigma: 0.075,
          conditionEffects: {'Freq': 0.0, 'Rare': 5.0},
          groupEffects: {'CON': 0.0, 'EXP': 2.2},
          covariateSlope: 1.0,
          subjectRandomSd: 1.4,
        ),
      ],
      onset: UnfoldOnset(
        type: UnfoldOnsetType.uniform,
        offsetMs: 450,
        spreadMs: 350,
      ),
      noise: UnfoldNoise(
        type: UnfoldNoiseType.pink,
        rmsUv: 4.0,
        spatialCorrelation: 0.25,
        alphaBurstUv: 1.0,
        blinkRatePerMin: 5,
      ),
    ),
    const UnfoldSimPreset(
      id: 'nonlinear_covariate',
      name: 'Non-Linear Covariate Effect (Spline)',
      description:
          'Models a strong quadratic (inverted-U) continuous covariate effect alongside linear condition effects.',
      design: UnfoldDesign(
        nSubjects: 1,
        groups: ['Control'],
        conditions: ['LowLoad', 'HighLoad'],
        nTrialsPerCondition: 60,
        hasContinuousCovariate: true,
        covariateName: 'StimIntensity',
        covariateMin: 1,
        covariateMax: 10,
        sampleRate: 250,
        channelSet: UnfoldChannelSet.standard19,
        seed: 2026,
      ),
      components: [
        UnfoldComponent(
          name: 'P200',
          onsetMs: 140,
          widthMs: 110,
          amplitudeUv: 4.0,
          basisShape: UnfoldBasisShape.gaussian,
          targetChannel: 'Cz',
          spatialSigma: 0.07,
          conditionEffects: {'LowLoad': 0.0, 'HighLoad': 1.5},
          covariateSlope: 1.5,
          covariateQuad: -1.8,
        ),
        UnfoldComponent(
          name: 'P300',
          onsetMs: 280,
          widthMs: 250,
          amplitudeUv: 5.0,
          basisShape: UnfoldBasisShape.hanning,
          targetChannel: 'Pz',
          spatialSigma: 0.075,
          conditionEffects: {'LowLoad': 0.0, 'HighLoad': 2.8},
          covariateSlope: 2.2,
          covariateQuad: -1.2,
        ),
      ],
      onset: UnfoldOnset(
        type: UnfoldOnsetType.exponential,
        offsetMs: 350,
        spreadMs: 300,
      ),
      noise: UnfoldNoise(
        type: UnfoldNoiseType.pink,
        rmsUv: 3.5,
        spatialCorrelation: 0.2,
        alphaBurstUv: 0.8,
        blinkRatePerMin: 4,
      ),
    ),
  ];

  static List<String> channelLabelsFor(UnfoldChannelSet set) =>
      set == UnfoldChannelSet.standard32 ? channels32 : channels19;

  /// Computes smooth 2D scalp spatial weights across [labels] for a source
  /// centered at [targetChannel] with Gaussian falloff [sigma].
  static List<double> spatialTopography(
    List<String> labels,
    String targetChannel,
    double sigma,
  ) {
    final targetCoord = _lookupCoord(targetChannel) ?? const [0.0, 0.0];
    final sig = math.max(0.015, sigma);
    final weights = <double>[];
    var maxW = 0.0;
    for (final ch in labels) {
      final c = _lookupCoord(ch);
      if (c == null) {
        weights.add(0.2);
        continue;
      }
      final dx = c[0] - targetCoord[0];
      final dy = c[1] - targetCoord[1];
      final w = math.exp(-(dx * dx + dy * dy) / (2.0 * sig * sig));
      weights.add(w);
      if (w > maxW) maxW = w;
    }
    if (maxW > 1e-9) {
      for (var i = 0; i < weights.length; i++) {
        weights[i] /= maxW;
      }
    }
    return weights;
  }

  static List<double>? _lookupCoord(String ch) {
    final exact = kStandard1020Topo[ch];
    if (exact != null) return exact;
    final low = ch.trim().toLowerCase();
    for (final e in kStandard1020Topo.entries) {
      if (e.key.toLowerCase() == low) return e.value;
    }
    return null;
  }

  static List<SubjectSimData> simulate({
    required UnfoldDesign design,
    required List<UnfoldComponent> components,
    required UnfoldOnset onset,
    required UnfoldNoise noise,
  }) {
    final labels = channelLabelsFor(design.channelSet);
    final nSubj = design.nSubjects.clamp(1, 200);
    final groups = design.groups.isEmpty ? const ['Control'] : design.groups;
    final conditions = design.conditions.isEmpty
        ? const ['CondA']
        : design.conditions;
    final out = <SubjectSimData>[];

    for (var si = 0; si < nSubj; si++) {
      final grp = groups[si % groups.length];
      final subjId = 'SIM${(si + 1).toString().padLeft(3, '0')}';
      out.add(
        _simulateSubject(
          subjectId: subjId,
          group: grp,
          subjectSeed: design.seed + si * 7919,
          design: design,
          components: components,
          onset: onset,
          noise: noise,
          labels: labels,
          conditions: conditions,
        ),
      );
    }
    return out;
  }

  static SubjectSimData _simulateSubject({
    required String subjectId,
    required String group,
    required int subjectSeed,
    required UnfoldDesign design,
    required List<UnfoldComponent> components,
    required UnfoldOnset onset,
    required UnfoldNoise noise,
    required List<String> labels,
    required List<String> conditions,
  }) {
    final rng = math.Random(subjectSeed);
    double nextGauss() {
      final u1 = (1.0 - rng.nextDouble()).clamp(1e-12, 1.0);
      final u2 = rng.nextDouble();
      return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
    }

    final fs = design.sampleRate.clamp(64.0, 2000.0);
    final nCh = labels.length;

    // Build balanced trial sequence and shuffle
    final trialConds = <String>[];
    for (final c in conditions) {
      for (var i = 0; i < design.nTrialsPerCondition; i++) {
        trialConds.add(c);
      }
    }
    trialConds.shuffle(rng);
    final nTrials = trialConds.length;

    // Sample ISIs & covariate values
    final maxCompEndMs = components.isEmpty
        ? 500.0
        : components
              .map((c) => c.onsetMs + c.widthMs)
              .reduce(math.max);
    final onsetsSec = <double>[];
    final isisMs = <double>[];
    var tCursorSec = 0.6;
    var overlapCount = 0;
    for (var i = 0; i < nTrials; i++) {
      onsetsSec.add(tCursorSec);
      final isi = onset.sampleIsiMs(rng, nextGauss);
      isisMs.add(isi);
      if (i < nTrials - 1 && isi < maxCompEndMs) {
        overlapCount++;
      }
      tCursorSec += isi / 1000.0;
    }
    final totalSec = tCursorSec + 1.2;
    final nSamples = math.max(100, (totalSec * fs).ceil());

    // Covariates (centered & standardized)
    final covMin = math.min(design.covariateMin, design.covariateMax);
    final covMax = math.max(design.covariateMin, design.covariateMax);
    final rawCovs = [
      for (var i = 0; i < nTrials; i++)
        design.hasContinuousCovariate
            ? covMin + rng.nextDouble() * (covMax - covMin)
            : 0.0,
    ];
    final covMean = rawCovs.isEmpty
        ? 0.0
        : rawCovs.reduce((a, b) => a + b) / rawCovs.length;
    var covVar = 0.0;
    for (final v in rawCovs) {
      covVar += (v - covMean) * (v - covMean);
    }
    final covSd = rawCovs.length > 1
        ? math.sqrt(covVar / (rawCovs.length - 1))
        : 1.0;
    final zCovs = [
      for (final v in rawCovs)
        (design.hasContinuousCovariate && covSd > 1e-9)
            ? (v - covMean) / covSd
            : 0.0,
    ];

    // Subject-specific random intercept offsets per component
    final subjOffsets = [
      for (final comp in components)
        comp.subjectRandomSd > 0 ? nextGauss() * comp.subjectRandomSd : 0.0,
    ];
    final compTopos = [
      for (final comp in components)
        spatialTopography(labels, comp.targetChannel, comp.spatialSigma),
    ];

    // Signal buffer
    final signals = List.generate(nCh, (_) => List<double>.filled(nSamples, 0.0));
    final events = <SimEventRow>[];
    final markers = <EegMarker>[];

    for (var ti = 0; ti < nTrials; ti++) {
      final cond = trialConds[ti];
      final onsetSec = onsetsSec[ti];
      final z = zCovs[ti];
      final isi = isisMs[ti];
      final isOverlap = ti < nTrials - 1 && isi < maxCompEndMs;
      events.add(
        SimEventRow(
          index: ti,
          onsetSeconds: onsetSec,
          condition: cond,
          covariateValue: rawCovs[ti],
          covariateZ: z,
          isiMs: isi,
          overlapping: isOverlap,
        ),
      );
      markers.add(
        EegMarker(
          type: 'Stimulus',
          description: cond,
          startSeconds: onsetSec,
          durationSeconds: 0.0,
        ),
      );

      for (var ci = 0; ci < components.length; ci++) {
        final comp = components[ci];
        final jitterMs = comp.latencyJitterMs > 0
            ? nextGauss() * comp.latencyJitterMs
            : 0.0;
        final amp =
            comp.amplitudeUv +
            (comp.conditionEffects[cond] ?? 0.0) +
            (comp.groupEffects[group] ?? 0.0) +
            comp.covariateSlope * z +
            comp.covariateQuad * (z * z - 1.0) +
            subjOffsets[ci];
        final startMs = onsetSec * 1000.0 + comp.onsetMs + jitterMs;
        final durMs = comp.widthMs * 1.8;
        final s0 = math.max(0, (startMs * fs / 1000.0).floor());
        final s1 = math.min(
          nSamples - 1,
          ((startMs + durMs) * fs / 1000.0).ceil(),
        );
        final topo = compTopos[ci];
        for (var s = s0; s <= s1; s++) {
          final relMs = (s * 1000.0 / fs) - startMs;
          final k = comp.evalBasis(relMs);
          if (k == 0.0) continue;
          final val = amp * k;
          for (var ch = 0; ch < nCh; ch++) {
            signals[ch][s] += val * topo[ch];
          }
        }
      }
    }

    // Add realistic noise + spatial correlation + line noise + alpha + blinks
    if (noise.type != UnfoldNoiseType.none && noise.rmsUv > 0) {
      final alphaExp = switch (noise.type) {
        UnfoldNoiseType.pink => 0.5, // amplitude ~ f^-0.5 => power ~ 1/f
        UnfoldNoiseType.red => 1.0, // amplitude ~ f^-1 => power ~ 1/f^2
        UnfoldNoiseType.white => 0.0,
        UnfoldNoiseType.none => 0.0,
      };
      final sharedNoise = _coloredNoise(
        nSamples,
        fs,
        alphaExp,
        noise.rmsUv,
        rng,
        nextGauss,
      );
      final corr = noise.spatialCorrelation.clamp(0.0, 0.95);
      final sharedScale = math.sqrt(corr);
      final indepScale = math.sqrt(1.0 - corr);
      for (var ch = 0; ch < nCh; ch++) {
        final indep = _coloredNoise(
          nSamples,
          fs,
          alphaExp,
          noise.rmsUv,
          rng,
          nextGauss,
        );
        for (var s = 0; s < nSamples; s++) {
          signals[ch][s] +=
              sharedScale * sharedNoise[s] + indepScale * indep[s];
        }
      }
    }

    if (noise.lineNoiseHz > 0 && noise.lineNoiseUv > 0) {
      final w = 2.0 * math.pi * noise.lineNoiseHz / fs;
      for (var ch = 0; ch < nCh; ch++) {
        final phase = rng.nextDouble() * 2.0 * math.pi;
        for (var s = 0; s < nSamples; s++) {
          signals[ch][s] += noise.lineNoiseUv * math.sin(w * s + phase);
        }
      }
    }

    if (noise.alphaBurstUv > 0) {
      // Occipital-dominant ~10 Hz alpha modulation
      final postWeights = spatialTopography(labels, 'Oz', 0.09);
      final wAlpha = 2.0 * math.pi * 10.0 / fs;
      final phase = rng.nextDouble() * 2.0 * math.pi;
      for (var s = 0; s < nSamples; s++) {
        final env = 0.6 + 0.4 * math.sin(2.0 * math.pi * 0.25 * (s / fs));
        final osc = noise.alphaBurstUv * env * math.sin(wAlpha * s + phase);
        for (var ch = 0; ch < nCh; ch++) {
          signals[ch][s] += osc * postWeights[ch];
        }
      }
    }

    if (noise.blinkRatePerMin > 0 && noise.blinkAmplitudeUv > 0) {
      final frontalWeights = spatialTopography(labels, 'Fp1', 0.06);
      final frontalR = spatialTopography(labels, 'Fp2', 0.06);
      final blinkTopo = [
        for (var i = 0; i < nCh; i++) 0.5 * (frontalWeights[i] + frontalR[i]),
      ];
      final meanBlinkIsiSec = 60.0 / math.max(0.5, noise.blinkRatePerMin);
      var bSec = 1.0 + rng.nextDouble() * meanBlinkIsiSec;
      while (bSec < totalSec - 0.5) {
        final s0 = math.max(0, (bSec * fs).floor());
        final durSamples = (0.28 * fs).round();
        final s1 = math.min(nSamples - 1, s0 + durSamples);
        for (var s = s0; s <= s1; s++) {
          final frac = (s - s0) / math.max(1, durSamples);
          final shape = math.sin(math.pi * frac);
          final val = noise.blinkAmplitudeUv * shape * shape;
          for (var ch = 0; ch < nCh; ch++) {
            signals[ch][s] += val * blinkTopo[ch];
          }
        }
        bSec += meanBlinkIsiSec * (0.6 + 0.8 * rng.nextDouble());
      }
    }

    // Compute exact ground-truth ERP per condition (-200..800 ms) AND
    // conventional epoched ERP per condition (to visualize overlap distortion!).
    const epMinMs = -200.0;
    const epMaxMs = 800.0;
    final epN = ((epMaxMs - epMinMs) * fs / 1000.0).round() + 1;
    final timesMs = [
      for (var i = 0; i < epN; i++) epMinMs + i * (1000.0 / fs),
    ];

    final groundTruth = <String, List<List<double>>>{};
    final conventionalAvg = <String, List<List<double>>>{};
    for (final cond in conditions) {
      final gt = List.generate(nCh, (_) => List<double>.filled(epN, 0.0));
      for (var ci = 0; ci < components.length; ci++) {
        final comp = components[ci];
        final amp =
            comp.amplitudeUv +
            (comp.conditionEffects[cond] ?? 0.0) +
            (comp.groupEffects[group] ?? 0.0) +
            subjOffsets[ci];
        final topo = compTopos[ci];
        for (var ti = 0; ti < epN; ti++) {
          final k = comp.evalBasis(timesMs[ti] - comp.onsetMs);
          if (k == 0.0) continue;
          final val = amp * k;
          for (var ch = 0; ch < nCh; ch++) {
            gt[ch][ti] += val * topo[ch];
          }
        }
      }
      groundTruth[cond] = gt;

      // Epoch the noisy overlapped continuous EEG & baseline-correct [-200..0]
      final avg = List.generate(nCh, (_) => List<double>.filled(epN, 0.0));
      var count = 0;
      for (final ev in events) {
        if (ev.condition != cond) continue;
        final sStart = ((ev.onsetSeconds * 1000.0 + epMinMs) * fs / 1000.0)
            .round();
        if (sStart < 0 || sStart + epN > nSamples) continue;
        count++;
        for (var ch = 0; ch < nCh; ch++) {
          var baseSum = 0.0;
          var baseN = 0;
          for (var ti = 0; ti < epN; ti++) {
            if (timesMs[ti] <= 0.0) {
              baseSum += signals[ch][sStart + ti];
              baseN++;
            }
          }
          final base = baseN > 0 ? baseSum / baseN : 0.0;
          for (var ti = 0; ti < epN; ti++) {
            avg[ch][ti] += signals[ch][sStart + ti] - base;
          }
        }
      }
      if (count > 1) {
        final inv = 1.0 / count;
        for (var ch = 0; ch < nCh; ch++) {
          for (var ti = 0; ti < epN; ti++) {
            avg[ch][ti] *= inv;
          }
        }
      }
      conventionalAvg[cond] = avg;
    }

    final meanIsi = isisMs.isEmpty
        ? 0.0
        : isisMs.reduce((a, b) => a + b) / isisMs.length;
    final overlapFrac = nTrials > 1 ? overlapCount / (nTrials - 1) : 0.0;

    return SubjectSimData(
      subjectId: subjectId,
      group: group,
      sampleRate: fs,
      labels: labels,
      channels: signals,
      markers: markers,
      events: events,
      timesMs: timesMs,
      groundTruthByCondition: groundTruth,
      conventionalAverageByCondition: conventionalAvg,
      overlapFraction: overlapFrac,
      meanIsiMs: meanIsi,
    );
  }

  /// Generates 1/f^alpha colored noise via Radix-2 FFT spectral shaping.
  static List<double> _coloredNoise(
    int length,
    double fs,
    double alphaExp,
    double targetRms,
    math.Random rng,
    double Function() nextGauss,
  ) {
    if (alphaExp == 0.0) {
      return [for (var i = 0; i < length; i++) nextGauss() * targetRms];
    }
    var nfft = 1;
    while (nfft < length) {
      nfft <<= 1;
    }
    final re = List<double>.filled(nfft, 0.0);
    final im = List<double>.filled(nfft, 0.0);
    final half = nfft ~/ 2;
    for (var k = 1; k < half; k++) {
      final freq = k * fs / nfft;
      final scale = math.pow(math.max(freq, 0.25), -alphaExp).toDouble();
      final a = nextGauss() * scale;
      final b = nextGauss() * scale;
      re[k] = a;
      im[k] = b;
      re[nfft - k] = a;
      im[nfft - k] = -b;
    }
    re[half] = nextGauss() * math.pow(fs * 0.5, -alphaExp).toDouble();
    _fftInPlace(re, im, inverse: true);

    final out = re.sublist(0, length);
    var mean = 0.0;
    for (final v in out) {
      mean += v;
    }
    mean /= out.length;
    var ss = 0.0;
    for (var i = 0; i < out.length; i++) {
      out[i] -= mean;
      ss += out[i] * out[i];
    }
    final rms = math.sqrt(ss / math.max(1, out.length));
    if (rms > 1e-12) {
      final gain = targetRms / rms;
      for (var i = 0; i < out.length; i++) {
        out[i] *= gain;
      }
    }
    return out;
  }

  static void _fftInPlace(
    List<double> re,
    List<double> im, {
    bool inverse = false,
  }) {
    final n = re.length;
    var j = 0;
    for (var i = 1; i < n; i++) {
      var bit = n >> 1;
      while ((j & bit) != 0) {
        j ^= bit;
        bit >>= 1;
      }
      j ^= bit;
      if (i < j) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }
    for (var len = 2; len <= n; len <<= 1) {
      final ang = 2.0 * math.pi / len * (inverse ? 1.0 : -1.0);
      final wlenRe = math.cos(ang);
      final wlenIm = math.sin(ang);
      for (var i = 0; i < n; i += len) {
        var wRe = 1.0;
        var wIm = 0.0;
        final half = len >> 1;
        for (var k = 0; k < half; k++) {
          final uRe = re[i + k];
          final uIm = im[i + k];
          final vRe =
              re[i + k + half] * wRe - im[i + k + half] * wIm;
          final vIm =
              re[i + k + half] * wIm + im[i + k + half] * wRe;
          re[i + k] = uRe + vRe;
          im[i + k] = uIm + vIm;
          re[i + k + half] = uRe - vRe;
          im[i + k + half] = uIm - vIm;
          final nextWRe = wRe * wlenRe - wIm * wlenIm;
          wIm = wRe * wlenIm + wIm * wlenRe;
          wRe = nextWRe;
        }
      }
    }
    if (inverse) {
      final invN = 1.0 / n;
      for (var i = 0; i < n; i++) {
        re[i] *= invN;
        im[i] *= invN;
      }
    }
  }

  static String toCcseegJson(SubjectSimData s) => jsonEncode({
    'format': 'ccseeg-v1',
    'sample_rate': s.sampleRate,
    'labels': s.labels,
    'channels': s.channels,
    'markers': [for (final m in s.markers) m.toJson()],
    'provenance': {
      'simulator': 'UnfoldSim (CCS EEG Studio)',
      'subject_id': s.subjectId,
      'group': s.group,
      'overlap_fraction': s.overlapFraction,
      'mean_isi_ms': s.meanIsiMs,
    },
  });

  static String toBidsEventsTsv(
    SubjectSimData s, {
    String covariateName = 'covariate',
  }) {
    final buf = StringBuffer(
      'onset\tduration\ttrial_type\tisi_ms\toverlapping\t$covariateName\n',
    );
    for (final ev in s.events) {
      buf.writeln(
        '${ev.onsetSeconds.toStringAsFixed(4)}\t0.0\t${ev.condition}\t${ev.isiMs.toStringAsFixed(1)}\t${ev.overlapping ? 1 : 0}\t${ev.covariateValue.toStringAsFixed(3)}',
      );
    }
    return buf.toString();
  }

  static String toTrialCovariatesCsv(
    SubjectSimData s, {
    String covariateName = 'covariate',
  }) {
    final buf = StringBuffer(
      'trial_index,onset_s,condition,isi_ms,overlapping,$covariateName,${covariateName}_z\n',
    );
    for (final ev in s.events) {
      buf.writeln(
        '${ev.index},${ev.onsetSeconds.toStringAsFixed(4)},${ev.condition},${ev.isiMs.toStringAsFixed(1)},${ev.overlapping ? 1 : 0},${ev.covariateValue.toStringAsFixed(4)},${ev.covariateZ.toStringAsFixed(4)}',
      );
    }
    return buf.toString();
  }

  static String toParticipantsCsv(List<SubjectSimData> subjects) {
    final buf = StringBuffer('participant_id,group,mean_isi_ms,overlap_pct\n');
    for (final s in subjects) {
      buf.writeln(
        '${s.subjectId},${s.group},${s.meanIsiMs.toStringAsFixed(1)},${(s.overlapFraction * 100).toStringAsFixed(1)}',
      );
    }
    return buf.toString();
  }
}
